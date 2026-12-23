// Author: Zeno Ren
import Foundation

public struct ASRRoutingEvent: Codable, Equatable {
    public let model: String
    public let reason: String
    public var message: String {
        let name = AzureASRKind(rawValue: model)?.displayName ?? model
        switch reason {
        case "unsupported_transcript_mode": return "MAI 已改用逐字识别，口头语由语音优化整理"
        case "cooldown": return "主识别暂不可用，正在使用备用 \(name)"
        default: return "正在使用备用 \(name)（\(reason)）"
        }
    }
}

public struct ASRRoutingReport: Codable, Equatable {
    public let preferredModel: String
    public var attemptedModels: [String] = []
    public var usedModels: [String] = []
    public var events: [ASRRoutingEvent] = []
    public var summary: String {
        let models = usedModels.isEmpty ? attemptedModels : usedModels
        let names = models.map { AzureASRKind(rawValue: $0)?.displayName ?? $0 }.joined(separator: " + ")
        let suffix = events.map { $0.reason == "unsupported_transcript_mode" ? "已恢复逐字模式" : "备用：\($0.reason)" }
        return (["识别：" + names] + suffix).joined(separator: " · ")
    }
}

extension AzureASRKind {
    public var displayName: String {
        switch self {
        case .mai: return "MAI-Transcribe-2"
        case .speechFast: return "Speech Fast"
        case .openAI: return "Azure GPT 转写"
        }
    }
    public var backup: AzureASRKind? {
        switch self {
        case .mai: return .speechFast
        case .speechFast: return .mai
        case .openAI: return nil
        }
    }
}

/// Process-local, resource/credential-scoped health. No keys or health state are persisted.
final class AzureASRHealth {
    static let shared = AzureASRHealth()
    private struct Entry { var failures = 0; var until: Date? }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let now: () -> Date
    init(now: @escaping () -> Date = Date.init) { self.now = now }
    private func key(_ scope: String, _ kind: AzureASRKind) -> String { scope + ":" + kind.rawValue }
    func isCoolingDown(scope: String, kind: AzureASRKind) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let key = key(scope, kind)
        guard let until = entries[key]?.until else { return false }
        if until > now() { return true }
        entries.removeValue(forKey: key)
        return false
    }
    func failed(scope: String, kind: AzureASRKind) {
        lock.lock(); defer { lock.unlock() }
        let key = key(scope, kind)
        var value = entries[key] ?? Entry()
        value.failures += 1
        if value.failures >= 2 { value.until = now().addingTimeInterval(60) }
        entries[key] = value
    }
    func succeeded(scope: String, kind: AzureASRKind) {
        lock.lock(); defer { lock.unlock() }
        entries.removeValue(forKey: key(scope, kind))
    }
}

/// One instance per recording (including its concurrent chunks), or per history retry.
/// All routing/cancellation transitions are serialized; callbacks run outside that queue.
final class AzureASRFailoverSession: FileTranscribing {
    /// One in-flight request. An operation has two only while the backup races a slow primary.
    private final class Leg {
        let kind: AzureASRKind, style: String?
        var task: AIRequestCancelling?
        var timer: DispatchWorkItem?
        init(kind: AzureASRKind, style: String?) { self.kind = kind; self.style = style }
        func stop() { timer?.cancel(); timer = nil; let task = task; self.task = nil; task?.cancel() }
    }
    private final class Operation {
        let samples: [Float], sampleRate: Int, deadline: Date
        let completion: (Result<TranscriptionResult, Error>) -> Void
        var legs: [UUID: Leg] = [:]
        var hedgeTimer: DispatchWorkItem?
        var backupTried = false
        var emptyBackup: TranscriptionResult?
        var adjustedStyle = false
        init(samples: [Float], sampleRate: Int, deadline: Date, completion: @escaping (Result<TranscriptionResult, Error>) -> Void) {
            self.samples = samples; self.sampleRate = sampleRate; self.deadline = deadline; self.completion = completion
        }
        func stop() {
            hedgeTimer?.cancel(); hedgeTimer = nil
            // Forget the legs before cancelling: a cancelled transport may call back.
            let running = Array(legs.values); legs = [:]
            running.forEach { $0.stop() }
        }
    }
    private final class Handle: AIRequestCancelling {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        func cancel() { action() }
    }
    private let queue = DispatchQueue(label: "typcho.azure-asr-session")
    private let callbacks = DispatchQueue(label: "typcho.azure-asr-callbacks")
    private let preferred: AzureASRKind, enabled: Bool, scope: String, health: AzureASRHealth
    private let maiStyle: String
    private let primaryTimeout: TimeInterval?, totalTimeout: TimeInterval?, hedgeDelay: TimeInterval?
    private let factory: (AzureASRKind, String?) -> FileTranscribing
    private var selected: AzureASRKind
    private var forceVerbatim = false
    private var started = false
    private var terminalError: Error?
    private var operations: [UUID: Operation] = [:]
    private var finishDeadline: Date?
    private var finishTimer: DispatchWorkItem?
    private var routing: ASRRoutingReport
    var onRecovery: ((ASRRoutingEvent) -> Void)?
    var report: ASRRoutingReport { queue.sync { routing } }

    init(preferred: AzureASRKind, enabled: Bool, scope: String, health: AzureASRHealth = .shared,
         maiStyle: String = "verbatim", primaryTimeout: TimeInterval? = nil, totalTimeout: TimeInterval? = nil,
         hedgeDelay: TimeInterval? = nil, factory: @escaping (AzureASRKind, String?) -> FileTranscribing) {
        self.preferred = preferred; selected = preferred; self.enabled = enabled; self.scope = scope
        self.health = health; self.maiStyle = maiStyle; self.primaryTimeout = primaryTimeout; self.totalTimeout = totalTimeout
        self.hedgeDelay = hedgeDelay
        self.factory = factory; routing = ASRRoutingReport(preferredModel: preferred.rawValue)
    }

    /// Called at release / batch submission. All remaining chunks share this deadline.
    func setCompletionBudget(audioSeconds: Double) {
        queue.async {
            let deadline = Date().addingTimeInterval(self.totalTimeout ?? Self.budget(audioSeconds))
            if let existing = self.finishDeadline, existing <= deadline { return }
            self.finishDeadline = deadline
            self.finishTimer?.cancel()
            let timer = DispatchWorkItem { [weak self] in self?.failAll(URLError(.timedOut)) }
            self.finishTimer = timer
            self.queue.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow), execute: timer)
        }
    }

    @discardableResult
    func transcribe(samples: [Float], sampleRate: Int, completion: @escaping (Result<TranscriptionResult, Error>) -> Void) -> AIRequestCancelling? {
        let id = UUID()
        queue.async {
            if let error = self.terminalError { self.callbacks.async { completion(.failure(error)) }; return }
            guard sampleRate > 0, !samples.isEmpty, samples.allSatisfy(\.isFinite) else {
                self.callbacks.async { completion(.failure(AzureServiceError.invalidAudio("音频为空或格式无效"))) }; return
            }
            if !self.started {
                self.started = true
                if self.enabled, let backup = self.preferred.backup,
                   self.health.isCoolingDown(scope: self.scope, kind: self.preferred),
                   !self.health.isCoolingDown(scope: self.scope, kind: backup) {
                    self.selected = backup
                    self.emit(model: backup, reason: "cooldown")
                }
            }
            let seconds = Double(samples.count) / Double(sampleRate)
            let deadline = min(Date().addingTimeInterval(self.totalTimeout ?? Self.budget(seconds)), self.finishDeadline ?? .distantFuture)
            self.operations[id] = Operation(samples: samples, sampleRate: sampleRate, deadline: deadline, completion: completion)
            self.launch(id, kind: self.selected)
        }
        return Handle { [weak self] in self?.queue.async { self?.finish(id, result: .failure(URLError(.cancelled))) } }
    }

    private static func budget(_ seconds: Double) -> TimeInterval { min(600, max(60, 60 + seconds * 0.5)) }
    /// Reserve time for the backup rather than spending the entire budget on the primary.
    static func primaryTimeout(audioSeconds: Double) -> TimeInterval { min(120, max(12, 12 + audioSeconds * 0.3)) }
    /// A healthy request returns in 1–3 s. Past this point the backup starts alongside the
    /// primary, so one stalled connection costs a few seconds instead of the full timeout.
    static func hedgeDelay(audioSeconds: Double) -> TimeInterval { min(30, 3.5 + audioSeconds * 0.1) }

    private func launch(_ id: UUID, kind: AzureASRKind) {
        guard let op = operations[id] else { return }
        let remaining = min(op.deadline, finishDeadline ?? .distantFuture).timeIntervalSinceNow
        guard remaining > 0 else { failAll(URLError(.timedOut)); return }
        if !routing.attemptedModels.contains(kind.rawValue) { routing.attemptedModels.append(kind.rawValue) }
        let leg = Leg(kind: kind, style: kind == .mai && (forceVerbatim || kind != preferred) ? "verbatim" : nil)
        let attempt = UUID()
        op.legs[attempt] = leg
        if kind != preferred { op.backupTried = true }
        let seconds = Double(op.samples.count) / Double(op.sampleRate)
        let canRecover = enabled && kind == preferred && kind.backup != nil
        let limit = canRecover ? min(remaining, primaryTimeout ?? Self.primaryTimeout(audioSeconds: seconds)) : remaining
        let timer = DispatchWorkItem { [weak self] in
            self?.received(id, attempt: attempt, result: .failure(URLError(.timedOut)))
        }
        leg.timer = timer
        queue.asyncAfter(deadline: .now() + limit, execute: timer)
        if canRecover, let backup = kind.backup {
            op.hedgeTimer?.cancel()
            let hedge = DispatchWorkItem { [weak self] in self?.hedge(id, primary: attempt, backup: backup) }
            op.hedgeTimer = hedge
            queue.asyncAfter(deadline: .now() + (hedgeDelay ?? Self.hedgeDelay(audioSeconds: seconds)), execute: hedge)
        }
        leg.task = factory(kind, leg.style).transcribe(samples: op.samples, sampleRate: op.sampleRate) { result in
            self.queue.async { self.received(id, attempt: attempt, result: result) }
        }
    }

    private func hedge(_ id: UUID, primary: UUID, backup: AzureASRKind) {
        guard let op = operations[id], op.legs[primary] != nil, !op.backupTried,
              !health.isCoolingDown(scope: scope, kind: backup) else { return }
        launch(id, kind: backup)
    }

    private func received(_ id: UUID, attempt: UUID, result: Result<TranscriptionResult, Error>) {
        guard let op = operations[id], let leg = op.legs.removeValue(forKey: attempt) else { return }
        leg.stop() // Already forgotten above, so a cancelled transport cannot report twice.
        switch result {
        case .success(let value) where value.completeness == .complete:
            health.succeeded(scope: scope, kind: leg.kind)
            let empty = value.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let primaryPending = op.legs.values.contains { $0.kind == preferred }
            // The backup heard nothing, but the primary may still return the speech.
            if empty, primaryPending { op.emptyBackup = value; return }
            if !empty, !routing.usedModels.contains(leg.kind.rawValue) { routing.usedModels.append(leg.kind.rawValue) }
            if primaryPending { switchToBackup(leg.kind, reason: "主识别响应慢") }
            finish(id, result: .success(value))
        case .success:
            recover(id, leg: leg, error: AzureServiceError.incomplete)
        case .failure(let error): recover(id, leg: leg, error: error)
        }
    }

    private func switchToBackup(_ backup: AzureASRKind, reason: String) {
        health.failed(scope: scope, kind: preferred)
        guard selected == preferred else { return }
        selected = backup
        emit(model: backup, reason: reason)
    }

    private func recover(_ id: UUID, leg: Leg, error: Error) {
        guard let op = operations[id] else { return }
        if enabled, leg.kind == .mai, (leg.style ?? maiStyle) == "clean", !op.adjustedStyle,
           case .http(400, "unsupported_transcript_mode", _, _)? = error as? AzureServiceError {
            op.adjustedStyle = true; forceVerbatim = true
            if selected == .mai { emit(model: .mai, reason: "unsupported_transcript_mode") }
            launch(id, kind: selected); return
        }
        // A racing backup that fails must not end an operation the primary may still complete.
        if leg.kind != preferred, op.legs.values.contains(where: { $0.kind == preferred }) {
            if Self.failoverReason(error) != nil { health.failed(scope: scope, kind: leg.kind) }
            return
        }
        if enabled, let reason = Self.failoverReason(error), let backup = preferred.backup {
            if leg.kind == preferred {
                switchToBackup(backup, reason: reason)
                if !op.legs.isEmpty { return } // The backup is already running for this segment.
                if let value = op.emptyBackup { finish(id, result: .success(value)); return }
                if !op.backupTried { launch(id, kind: backup); return }
            } else {
                health.failed(scope: scope, kind: leg.kind)
            }
        }
        // A final failure ends this recording's route; streaming merge-forward must
        // not repeatedly upload the same failed content or return a partial success.
        failAll(error)
    }

    static func failoverReason(_ error: Error) -> String? {
        if let url = error as? URLError, url.code == .timedOut { return "主识别超时" }
        if let azure = error as? AzureServiceError {
            switch azure {
            case .http(let status, _, _, _) where [408, 500, 502, 503, 504].contains(status): return "HTTP \(status)"
            case .invalidResponse, .incomplete: return "识别结果不完整"
            default: break
            }
        }
        return nil
    }

    private func emit(model: AzureASRKind, reason: String) {
        let event = ASRRoutingEvent(model: model.rawValue, reason: reason)
        guard !routing.events.contains(event) else { return }
        routing.events.append(event)
        if let notify = onRecovery { callbacks.async { notify(event) } }
    }
    private func finish(_ id: UUID, result: Result<TranscriptionResult, Error>) {
        guard let op = operations.removeValue(forKey: id) else { return }
        op.stop()
        callbacks.async { op.completion(result) }
    }
    private func failAll(_ error: Error) {
        terminalError = error
        finishTimer?.cancel(); finishTimer = nil
        for id in Array(operations.keys) { finish(id, result: .failure(error)) }
    }
}

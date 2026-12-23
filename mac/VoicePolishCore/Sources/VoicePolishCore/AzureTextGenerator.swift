// Author: Zeno Ren
import Foundation

public final class AzureTextGenerator: TextGenerating {
    private let config: VoicePolishConfig
    private let transport: AzureHTTPClient
    public init(config: VoicePolishConfig = .shared, session: URLSession = .shared) {
        self.config = config; transport = AzureHTTPClient(session: session)
    }

    @discardableResult
    public func generate(task: TextGenerationTask, messages: [[String: String]], onPartial: ((String) -> Void)? = nil,
                         completion: @escaping (Result<TextGenerationResult, Error>) -> Void) -> AIRequestCancelling? {
        do {
            let profile = try AzureTextConfiguration(config: config, task: task)
            let streaming = task == .answer
            let inputSize = messages.reduce(0) { $0 + ($1["content"]?.count ?? 0) }
            let budget = task == .answer ? (profile.reasoning ? 8192 : 4096) : max(profile.reasoning ? 8192 : 2048, min(16384, inputSize * 2))
            var body: [String: Any] = ["model": profile.deployment, "messages": messages,
                                      "max_completion_tokens": budget, "stream": streaming]
            if !profile.reasoning { body["temperature"] = task == .answer ? 0.5 : 0.1 }
            if streaming { body["stream_options"] = ["include_usage": true] }
            var request = URLRequest(url: profile.url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(streaming ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
            let deadline = Date().addingTimeInterval(Self.timeout(task: task, textCount: messages.last?["content"]?.count ?? 0))
            let decoder = AzureChatStreamDecoder(onPartial: onPartial)
            let started = Date()
            func finish(_ result: Result<AzureHTTPResponse, Error>) {
                completion(result.flatMap { response in
                    Result {
                        let parsed = try streaming ? decoder.finish() : Self.parse(response.data)
                        return TextGenerationResult(text: parsed.text, usage: parsed.usage, attempts: response.attempts,
                            elapsedMilliseconds: Int(Date().timeIntervalSince(started) * 1000))
                    }
                })
            }
            let transport = self.transport
            let memoryKey = profile.url.absoluteString + "|" + profile.deployment
            // Tidying a transcript needs no hidden reasoning, and that reasoning is most of the wait.
            // Supported values differ per model, so step down on HTTP 400 and remember what worked.
            let efforts: [String?] = profile.reasoning && task != .answer
                ? AzureReasoningEffort.candidates(config: config, key: memoryKey) : [nil]
            let relay = AzureRelayCall()
            func attempt(_ index: Int) throws {
                var body = body
                if let effort = efforts[index] { body["reasoning_effort"] = effort }
                var request = request
                request.timeoutInterval = max(0.1, deadline.timeIntervalSinceNow)
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                relay.set(profile.auth.send(request, keyHeader: "api-key",
                    using: { transport.send($0, onData: streaming ? { decoder.append($0) } : nil, completion: $1) },
                    completion: { result in
                        if case .failure(AzureServiceError.http(400, _, _, _)) = result, index + 1 < efforts.count {
                            do { try attempt(index + 1) } catch { finish(.failure(error)) }
                            return
                        }
                        if case .success = result, efforts.first == "none", efforts.count > 1 { AzureReasoningEffort.remember(efforts[index], key: memoryKey) }
                        finish(result)
                    }), step: index)
            }
            try attempt(0)
            return relay
        } catch { completion(.failure(error)); return nil }
    }

    /// Past this point the user gets the unpolished text instead of waiting on a stalled request.
    static func timeout(task: TextGenerationTask, textCount: Int) -> TimeInterval {
        task == .answer ? 90 : min(60, 20 + Double(textCount) * 0.04)
    }

    static func parse(_ data: Data) throws -> TextGenerationResult {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (json["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any] else { throw AzureServiceError.invalidResponse }
        try checkFinishReason(choice["finish_reason"] as? String)
        if let refusal = message["refusal"] as? String, !refusal.isEmpty { throw AzureServiceError.contentFiltered }
        guard let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AzureServiceError.invalidResponse }
        return TextGenerationResult(text: content.trimmingCharacters(in: .whitespacesAndNewlines), usage: .parse(json["usage"]))
    }

    static func checkFinishReason(_ reason: String?) throws {
        if reason == "content_filter" { throw AzureServiceError.contentFiltered }
        guard reason == "stop" else { throw AzureServiceError.incomplete }
    }
}

/// Which `reasoning_effort` a deployment accepts, learned in-process. Nothing is persisted.
enum AzureReasoningEffort {
    static let configKey = "azure_openai_polish_reasoning_effort"
    private static let lock = NSLock()
    private static var accepted: [String: String?] = [:]

    /// The explicit setting wins ("default" leaves the choice to the service); otherwise fastest first.
    static func candidates(config: VoicePolishConfig, key: String) -> [String?] {
        if let value = config.string(forKey: configKey)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty {
            return value == "default" ? [nil] : [value, nil]
        }
        lock.lock(); defer { lock.unlock() }
        if let known = accepted[key] { return [known] }
        return ["none", "minimal", "low", nil]
    }
    static func remember(_ effort: String?, key: String) {
        lock.lock(); defer { lock.unlock() }
        accepted[key] = .some(effort)
    }
}

/// Cancels whichever step of a multi-step request is current.
private final class AzureRelayCall: AIRequestCancelling, @unchecked Sendable {
    private let lock = NSLock()
    private var inner: AIRequestCancelling?
    private var step = -1
    private var cancelled = false
    func set(_ call: AIRequestCancelling, step: Int) {
        lock.lock()
        // A fast failure can start the next step before the previous call is stored.
        if step > self.step { self.step = step; inner = call }
        let stop = cancelled
        lock.unlock()
        if stop { call.cancel() }
    }
    func cancel() {
        lock.lock(); cancelled = true; let call = inner; lock.unlock()
        call?.cancel()
    }
}

/// Incremental UTF-8/SSE decoder. A transport EOF without a successful terminal
/// event is an incomplete response, even if some text has already been displayed.
final class AzureChatStreamDecoder {
    private var bytes = Data()
    private var lines: [String] = []
    private var text = ""
    private var usage = TokenUsage()
    private var reason: String?
    private var done = false
    private var failure: Error?
    private let onPartial: ((String) -> Void)?
    private let requiresDoneMarker: Bool
    init(onPartial: ((String) -> Void)?, requiresDoneMarker: Bool = true) {
        self.onPartial = onPartial; self.requiresDoneMarker = requiresDoneMarker
    }

    func append(_ data: Data) {
        guard failure == nil else { return }
        bytes.append(data)
        while let newline = bytes.firstIndex(of: 10) {
            let lineData = bytes.prefix(upTo: newline)
            bytes.removeSubrange(...newline)
            guard let raw = String(data: lineData, encoding: .utf8) else { failure = AzureServiceError.invalidResponse; return }
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            if line.isEmpty { consumeEvent() }
            else if line.hasPrefix("data:") { lines.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)) }
        }
    }

    private func consumeEvent() {
        guard !lines.isEmpty else { return }
        let data = lines.joined(separator: "\n"); lines.removeAll()
        if data == "[DONE]" { done = true; return }
        guard !done, failure == nil else { return }
        do {
            guard let json = try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] else { throw AzureServiceError.invalidResponse }
            if json["error"] != nil { throw AzureServiceError.invalidResponse }
            if json["usage"] is [String: Any] { usage = .parse(json["usage"]) }
            guard let choice = (json["choices"] as? [[String: Any]])?.first else { return }
            if let finish = choice["finish_reason"] as? String {
                try AzureTextGenerator.checkFinishReason(finish)
                reason = finish
            }
            let delta = choice["delta"] as? [String: Any] ?? [:]
            if let refusal = delta["refusal"] as? String, !refusal.isEmpty { throw AzureServiceError.contentFiltered }
            if let piece = delta["content"] as? String, !piece.isEmpty {
                text += piece
                let snapshot = text
                DispatchQueue.main.async { self.onPartial?(snapshot) }
            }
        } catch { failure = error }
    }

    func finish() throws -> TextGenerationResult {
        if let failure { throw failure }
        guard done || !requiresDoneMarker, reason == "stop" else { throw AzureServiceError.incomplete }
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { throw AzureServiceError.invalidResponse }
        return TextGenerationResult(text: content, usage: usage)
    }
}

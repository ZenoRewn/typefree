import Foundation

/// 平台无关的语音处理流水线：录音样本 → 识别 → 润色 → 最终文本
/// macOS 的 AppDelegate 和 iOS 的 KeyboardViewController 都调用这个类
public final class VoicePolishPipeline {

    /// 流水线状态，用于 UI 更新回调
    public enum State {
        case transcribing(message: String)
        case polishing(message: String)
        case done(text: String)
        case error(message: String)
        case empty  // 没有识别到内容
    }

    /// 回调闭包
    public var onStateChange: ((State) -> Void)?
    public var debugLog: ((String) -> Void)?

    /// 润色失败但仍输出了未润色文字时触发，参数为人话原因（如额度用尽）。
    /// 用于提醒用户"本次没润色 + 为什么"，避免额度耗尽被静默跳过（文字照常输出，不丢）。
    public var onPolishFailed: ((_ reason: String) -> Void)?

    /// 本次按某种目标语言输出时触发（在 .done 之前）。command 非 nil = 语音口令触发；nil = 默认输出语言。
    public var onOutputLanguageApplied: ((_ language: OutputLanguage, _ command: OutputLanguageCommand?) -> Void)?

    /// 可注入的音频保存器：把样本存档并返回音频文件名（如 "<id>.m4a"），失败/不保存返回 nil。
    /// macOS 设置它以保留历史音频；iOS 留 nil（不保留）。是否真正保存由调用方（含"保留音频"开关）决定。
    public var audioSaver: ((_ samples: [Float], _ id: String) -> String?)?

    // 依赖的组件
    private let aiPolisher: AIPolisher
    private let cloudTranscriber: CloudASRTranscriber
    private let omniTranscriber: OmniTranscriber
    private let historyEnabled: Bool

    public init(
        aiPolisher: AIPolisher,
        cloudTranscriber: CloudASRTranscriber,
        omniTranscriber: OmniTranscriber? = nil,
        historyEnabled: Bool = true
    ) {
        self.aiPolisher = aiPolisher
        self.cloudTranscriber = cloudTranscriber
        self.omniTranscriber = omniTranscriber ?? OmniTranscriber()
        self.historyEnabled = historyEnabled
    }

    private let cancelLock = NSLock()
    private var cancelled = false
    private var isCancelled: Bool { cancelLock.lock(); defer { cancelLock.unlock() }; return cancelled }

    /// 用户放弃了这一次：迟到的识别/润色结果既不输出，也不写历史。每次录音各用一个流水线，无需复位。
    public func cancel() {
        cancelLock.lock(); cancelled = true; cancelLock.unlock()
    }

    // MARK: - 主入口

    /// 处理录音样本，完成后通过 onStateChange 回调
    public func process(samples: [Float], mode: ProcessingMode, processingStartedAt: Date? = nil,
                        languageOverride: OutputLanguage? = nil) {
        let pipelineStart = processingStartedAt ?? Date()

        guard !samples.isEmpty else {
            log("No audio samples!")
            onStateChange?(.empty)
            return
        }

        let entryID = UUID().uuidString  // 该条历史的稳定 ID，音频文件与日志共用
        log("Pipeline started: mode=\(mode.debugName), samples=\(samples.count) (\(String(format: "%.1f", Float(samples.count) / 16000.0))s)")
        onStateChange?(.transcribing(message: mode.transcriptionOverlayMessage))

        transcribe(samples: samples, using: mode, pipelineStart: pipelineStart, entryID: entryID, languageOverride: languageOverride)
    }

    /// 边录边发专用入口：识别已由外部（StreamingTranscriptionSession）完成，
    /// 这里只做后半段——润色 → 术语纠正 → 回灌 UI → 存音频/写日志，与 cloudOnly 路径完全一致。
    public func processTranscribedText(_ rawText: String, samples: [Float], mode: ProcessingMode, processingStartedAt: Date? = nil,
                                       languageOverride: OutputLanguage? = nil) {
        let pipelineStart = processingStartedAt ?? Date()
        let entryID = UUID().uuidString
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            log("Streaming produced empty text")
            onStateChange?(.empty)
            return
        }
        log("Streaming transcription done, chars=\(trimmed.count), entering polish")
        handleCloudOnlyText(rawText, mode: mode, pipelineStart: pipelineStart, samples: samples, entryID: entryID, languageOverride: languageOverride)
    }

    /// Azure adapters have already exhausted their bounded retry. Do not re-upload
    /// the entire recording after an authentication/rate-limit/tail failure.
    public func processTranscriptionFailure(_ error: Error, samples: [Float], processingStartedAt: Date) {
        log("Streaming ASR failed (version=\(cloudTranscriber.currentVersion().rawValue)): \(error.localizedDescription)")
        handleCloudFailure(error, samples: samples, version: cloudTranscriber.currentVersion(), triedVersions: [],
                           inPlaceRetried: true, mode: .cloudOnly, pipelineStart: processingStartedAt, entryID: UUID().uuidString)
    }

    // MARK: - 识别

    private func transcribe(samples: [Float], using mode: ProcessingMode, pipelineStart: Date, entryID: String, languageOverride: OutputLanguage?) {
        if mode.usesOmniDirectAudio {
            omniTranscriber.debugLog = { [weak self] msg in self?.log(msg) }
            let omniStart = Date()
            omniTranscriber.process(samples: samples) { [weak self] result in
                guard let self = self else { return }
                let elapsed = Date().timeIntervalSince(omniStart)
                switch result {
                case .success(let text):
                    self.log(String(format: "Omni produced text in %.0f ms (total since stop %.0f ms)", elapsed * 1000, Date().timeIntervalSince(pipelineStart) * 1000))
                    self.handleOmniText(text, pipelineStart: pipelineStart, samples: samples, entryID: entryID, languageOverride: languageOverride)
                case .failure(let error):
                    if case OmniTranscriber.OmniError.noAPIKey = error {
                        self.log("OmniTranscriber not configured, falling back to cloudOnly")
                        self.onStateChange?(.transcribing(message: ProcessingMode.cloudOnly.transcriptionOverlayMessage))
                        self.transcribe(samples: samples, using: .cloudOnly, pipelineStart: pipelineStart, entryID: entryID, languageOverride: languageOverride)
                        return
                    }
                    self.log("Omni failed in \(String(format: "%.1f", elapsed))s: \(error)")
                    self.onStateChange?(.error(message: "全模态识别失败"))
                }
            }
            return
        }

        // cloudOnly：从当前选择的版本开始，失败时按 极速版→标准版→2.0 兜底切换
        transcribeCloud(samples: samples,
                        version: cloudTranscriber.currentVersion(),
                        triedVersions: [],
                        inPlaceRetried: false,
                        mode: mode, pipelineStart: pipelineStart, entryID: entryID, languageOverride: languageOverride)
    }

    /// 用指定版本做云端识别，失败时按错误类型原地重试或切换到下一个版本。
    private func transcribeCloud(samples: [Float],
                                 version: CloudASRTranscriber.ASRVersion,
                                 triedVersions: Set<String>,
                                 inPlaceRetried: Bool,
                                 mode: ProcessingMode,
                                 pipelineStart: Date,
                                 entryID: String, languageOverride: OutputLanguage?) {
        let transcribeStart = Date()
        log("Cloud ASR started (version=\(version.rawValue))")
        cloudTranscriber.transcribeAuto(samples: samples, version: version) { [weak self] result in
            guard let self = self else { return }
            let transcribeTime = Date().timeIntervalSince(transcribeStart)
            switch result {
            case .success(let rawText):
                self.log(String(format: "Cloud ASR result (version=%@): chars=%d, took %.0f ms", version.rawValue, rawText.count, transcribeTime * 1000))
                self.handleCloudOnlyText(rawText, mode: mode, pipelineStart: pipelineStart, samples: samples, entryID: entryID, languageOverride: languageOverride)
            case .failure(let error):
                self.log("Cloud ASR failed in \(String(format: "%.1f", transcribeTime))s (version=\(version.rawValue)): \(error)")
                self.handleCloudFailure(error, samples: samples, version: version,
                                        triedVersions: triedVersions, inPlaceRetried: inPlaceRetried,
                                        mode: mode, pipelineStart: pipelineStart, entryID: entryID, languageOverride: languageOverride)
            }
        }
    }

    /// 识别失败处理：临时错误（服务器繁忙/超时）原地重试当前版本一次；否则如实报错。
    /// Azure 会话已完成有界主备恢复；这里仅报告最终失败，不再整段重传或改写首选模型。
    private func handleCloudFailure(_ error: Error,
                                    samples: [Float],
                                    version: CloudASRTranscriber.ASRVersion,
                                    triedVersions: Set<String>,
                                    inPlaceRetried: Bool,
                                    mode: ProcessingMode,
                                    pipelineStart: Date,
                                    entryID: String, languageOverride: OutputLanguage? = nil) {
        guard !isCancelled else { return }
        let asrError = error as? CloudASRTranscriber.TranscriptionError

        // 临时性错误（服务器繁忙/超时）：原地重试同一版本一次（不换版本）
        if let e = asrError, e.isRetriableInPlace, !inPlaceRetried {
            log("Transient failure, retrying same version once")
            transcribeCloud(samples: samples, version: version,
                            triedVersions: triedVersions, inPlaceRetried: true,
                            mode: mode, pipelineStart: pipelineStart, entryID: entryID, languageOverride: languageOverride)
            return
        }

        // 服务端判定无有效语音（静音 / 太短）：当作"无内容"，安静收起 + 记一条空历史，不报红框。
        if case .noSpeech? = asrError {
            log("No speech detected, treating as empty result")
            onStateChange?(.empty)
            return
        }

        // 其它失败：如实报错，不自动切换识别版本。
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        // 较长录音（≥20s）失败：把音频留进历史（标记可「重新转写」），避免用户白录，并在提示里说明。
        let audioSeconds = Double(samples.count) / 16000.0
        if audioSeconds >= 20 || version.provider == .azure || error is IncompleteTranscriptionError {
            preserveFailedAttempt(samples: samples, entryID: entryID, pipelineStart: pipelineStart) { saved in
                self.onStateChange?(.error(message: message + (saved ? "。录音已存到历史，可重新转写。" : "")))
            }
        } else {
            onStateChange?(.error(message: message))
        }
    }

    // MARK: - cloudOnly 后处理

    // MARK: - omni 后处理

    /// omni（音频直喂大模型）拿到的已经是成稿，但用户说的「用英文」等口令会被原样打出来。
    /// 这里对模型文本再跑一次同样的口令规则：命中就剥掉口令，再走同一条「按目标语言输出」的润色路径翻译。
    /// 只认口令，不套「默认输出语言」（omni 从来没接过这项设置，行为保持不变）。
    private func handleOmniText(_ text: String, pipelineStart: Date, samples: [Float], entryID: String, languageOverride: OutputLanguage?) {
        let command = Self.effectiveCommand(Self.detectOutputLanguageCommand(in: text), defaultLanguage: nil, languageOverride: languageOverride)
        guard let plan = Self.resolveOutputLanguage(rawText: text, command: command, defaultLanguage: nil, languageOverride: languageOverride) else {
            finishProcessing(with: text, pipelineStart: pipelineStart, samples: samples, entryID: entryID)
            return
        }
        log("Omni text carries output language command, stripping and translating")
        applyOutputLanguage(plan.target, command: command, text: plan.text, rawASR: text,
                            pipelineStart: pipelineStart, samples: samples, entryID: entryID)
    }

    /// 真正起作用的口令。说中文时的「翻译成中文」改变不了输出，照口令处理只会把这几个字删掉，所以当正文；
    /// 只有默认语言是别的语言时，它才是「这一句换回中文」。
    static func effectiveCommand(_ command: OutputLanguageCommand?, defaultLanguage: OutputLanguage?,
                                 languageOverride: OutputLanguage?) -> OutputLanguageCommand? {
        guard let command, command.bodyIsAlreadyInTarget else { return command }
        let switchesBack = languageOverride == nil && defaultLanguage != nil && defaultLanguage?.id != command.target.id
        return switchesBack ? command : nil
    }

    /// 决定本次输出语言：显式手势选择优先，其次是语音口令、全局默认；返回目标语言与去掉口令后的正文。
    static func resolveOutputLanguage(rawText: String, command: OutputLanguageCommand?, defaultLanguage: OutputLanguage?,
                                      languageOverride: OutputLanguage? = nil) -> (target: OutputLanguage, text: String)? {
        guard let target = languageOverride ?? command?.target ?? defaultLanguage else { return nil }
        return (target, command?.strippedText ?? rawText)
    }

    /// 按目标语言输出（cloudOnly 与 omni 共用）：润色开着就交给模型「把这段用 X 写出来」；关着就只剥口令照常输出。
    private func applyOutputLanguage(_ target: OutputLanguage, command: OutputLanguageCommand?, text: String, rawASR: String,
                                     pipelineStart: Date, samples: [Float], entryID: String) {
        if let command {
            log("Output language command: \(command.matchedPhrase) (\(command.position.rawValue)) → \(target.id)")
        } else {
            log("Default output language → \(target.id)")
        }
        guard aiPolisher.isPolishEnabled() else {
            // 用户关了润色：没有模型可翻译，去掉口令后照常输出
            log("Polish disabled, output language ignored")
            onPolishFailed?("翻译需要在模型页开启文本处理服务，已保留原文")
            finishProcessing(with: text, rawASR: rawASR, pipelineStart: pipelineStart, samples: samples, entryID: entryID)
            return
        }
        onStateChange?(.polishing(message: "→ \(target.tag)"))
        let polishStart = Date()
        var usage = TokenUsage()
        aiPolisher.polishCloudASROutput(text: text, outputLanguage: target, onUsage: { usage = $0 }) { [weak self] result in
            guard let self = self else { return }
            let polishTime = Date().timeIntervalSince(polishStart)
            switch result {
            case .success(let polished) where !polished.isEmpty:
                self.log("Output in \(target.id) done in \(String(format: "%.1f", polishTime))s, chars=\(polished.count)")
                self.onOutputLanguageApplied?(target, command)
                self.finishProcessing(with: polished, rawASR: rawASR, pipelineStart: pipelineStart, samples: samples, entryID: entryID, usage: usage)
            case .success:
                self.onPolishFailed?("翻译结果为空，已保留原文")
                self.finishProcessing(with: text, rawASR: rawASR, pipelineStart: pipelineStart, samples: samples, entryID: entryID)
            case .failure(let err):
                self.log("Output in \(target.id) failed in \(String(format: "%.1f", polishTime))s: \(err), fallback to original")
                let reason = (err as? LocalizedError)?.errorDescription ?? "\(err)"
                self.onPolishFailed?(reason)
                self.finishProcessing(with: text, rawASR: rawASR, pipelineStart: pipelineStart, samples: samples, entryID: entryID)
            }
        }
    }

    // MARK: - cloudOnly 后处理

    private func handleCloudOnlyText(_ rawText: String, mode: ProcessingMode, pipelineStart: Date, samples: [Float], entryID: String, languageOverride: OutputLanguage?) {
        // 目标语言：语音口令（句首/句尾「用英文」「翻译成日文」等）优先，其次是设置里的「默认输出语言」。
        // 口令由程序规则识别，不交给模型领会；模型只负责「把这段用 X 写出来」。
        let defaultLanguage = OutputLanguage.defaultLanguage()
        let command = Self.effectiveCommand(Self.detectOutputLanguageCommand(in: rawText), defaultLanguage: defaultLanguage, languageOverride: languageOverride)
        if let plan = Self.resolveOutputLanguage(rawText: rawText, command: command, defaultLanguage: defaultLanguage, languageOverride: languageOverride) {
            applyOutputLanguage(plan.target, command: command, text: plan.text, rawASR: rawText,
                                pipelineStart: pipelineStart, samples: samples, entryID: entryID)
            return
        }

        let charCount = aiPolisher.meaningfulCharacterCount(in: rawText)
        if charCount <= 10 {
            let output = stripTrailingPunctuationIfSingleSentence(rawText)
            log("Cloud-only short text (\(charCount) chars), direct output chars=\(output.count)")
            finishProcessing(with: output, rawASR: rawText, pipelineStart: pipelineStart, samples: samples, entryID: entryID)
            return
        }

        if !aiPolisher.isPolishEnabled() {
            let output = stripTrailingPunctuationIfSingleSentence(rawText)
            log("Polish disabled by user (provider=none), output chars=\(output.count)")
            finishProcessing(with: output, rawASR: rawText, pipelineStart: pipelineStart, samples: samples, entryID: entryID)
            return
        }

        log("Cloud-only long text (\(charCount) chars), polishing")
        onStateChange?(.polishing(message: mode.polishOverlayMessage))
        let polishStart = Date()
        var usage = TokenUsage()
        aiPolisher.polishCloudASROutput(text: rawText, onUsage: { usage = $0 }) { [weak self] result in
            guard let self = self else { return }
            let polishTime = Date().timeIntervalSince(polishStart)
            switch result {
            case .success(let polished):
                let finalText = polished.isEmpty ? rawText : polished
                self.log("Cloud ASR polish done in \(String(format: "%.1f", polishTime))s, output chars=\(finalText.count)")
                self.finishProcessing(with: finalText, rawASR: rawText, pipelineStart: pipelineStart, samples: samples, entryID: entryID, usage: usage)
            case .failure(let err):
                self.log("Cloud ASR polish failed in \(String(format: "%.1f", polishTime))s: \(err), fallback to raw")
                // 润色失败：文字照常输出（不丢用户的话），但提醒一次"没润色 + 原因"。
                // noAPIKey（用户选了不润色/没配 key）是正常状态，不提醒；其余（额度/欠费/网络/限流）都提醒。
                // 例外：没选「不优化」、只是没填润色 Key 且试用已结束的人，每天提醒一次，不然他不知道为什么文字没整理。
                if case AIPolisher.PolishError.noAPIKey = err {
                    if let hint = Self.dailyPolishUnconfiguredHint() { self.onPolishFailed?(hint) }
                } else {
                    let reason = (err as? LocalizedError)?.errorDescription ?? "\(err)"
                    self.onPolishFailed?(reason)
                }
                self.finishProcessing(with: rawText, rawASR: rawText, pipelineStart: pipelineStart, samples: samples, entryID: entryID)
            }
        }
    }

    /// 试用结束 / 不是会员、又没填润色 Key、也没主动选「不优化」：每天最多提醒一次「润色未配置」。
    static func dailyPolishUnconfiguredHint(now: Date = Date()) -> String? {
        let config = VoicePolishConfig.shared
        guard !AIPolisher.isPolishDisabled(provider: config.string(forKey: "polish_provider")) else { return nil }
        guard TrialManager.shared.trialExpired, !LicenseManager.shared.hasActiveMembership() else { return nil }
        let key = "polishUnconfiguredHintDay"
        let day = TrialManager.beijingDayKey(now: now)
        guard UserDefaults.standard.string(forKey: key) != day else { return nil }
        UserDefaults.standard.set(day, forKey: key)
        return "润色未配置，已输出原文 · 在「设置 → 模型」填润色 Key，或开通会员"
    }

    /// 口令总开关（output_language_command_enabled，默认开）+ 设置里的语言列表（触发词/开关可改）
    static func detectOutputLanguageCommand(in text: String) -> OutputLanguageCommand? {
        let config = VoicePolishConfig.shared
        guard config.bool(forKey: OutputLanguage.commandEnabledConfigKey, defaultValue: true) else { return nil }
        return OutputLanguageCommand.detect(in: text, languages: OutputLanguage.configured(config: config))
    }

    // MARK: - 完成处理

    private func finishProcessing(with finalText: String?, rawASR: String? = nil, pipelineStart: Date, samples: [Float], entryID: String, usage: TokenUsage = TokenUsage()) {
        guard !isCancelled else { log("Cancelled by user, result discarded"); return }
        guard let finalText = finalText, !finalText.isEmpty else {
            log(String(format: "Pipeline took %.0f ms, no output", Date().timeIntervalSince(pipelineStart) * 1000))
            onStateChange?(.empty)
            return
        }

        // 术语纠正 + 标点收尾
        let correctedText = aiPolisher.finalizeOutput(finalText)
        if correctedText != finalText {
            log("Term corrections applied: before chars=\(finalText.count), after chars=\(correctedText.count)")
        }

        let durationMs = Int(Date().timeIntervalSince(pipelineStart) * 1000)

        // 先把文本回灌给 UI（粘贴即时），再后台存音频 + 写日志，避免编码拖慢粘贴。
        log(String(format: "Pipeline completed in %.0f ms", Double(durationMs)))
        onStateChange?(.done(text: correctedText))

        guard historyEnabled else { return }
        let savedASR = rawASR ?? correctedText
        let saver = audioSaver
        let asrRouting = cloudTranscriber.asrRoutingReport
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let audioFile = saver?(samples, entryID)  // nil = 不保留音频（开关关 / iOS / 编码失败）
            self.aiPolisher.writePolishLog(
                asr: savedASR,
                output: correctedText,
                durationMs: durationMs,
                inputTokens: usage.input,
                outputTokens: usage.output,
                id: entryID,
                audioFile: audioFile,
                asrRouting: asrRouting
            )
        }
    }

    /// 较长录音识别失败时，把音频留进历史并标记为可重试，避免用户白录。
    /// 依赖 audioSaver（macOS 有、iOS 为 nil）；编码失败 / 关闭保留 则不留。
    private func preserveFailedAttempt(samples: [Float], entryID: String, pipelineStart: Date, completion: @escaping (Bool) -> Void = { _ in }) {
        guard historyEnabled, let saver = audioSaver else { completion(false); return }
        let durationMs = Int(Date().timeIntervalSince(pipelineStart) * 1000)
        let asrRouting = cloudTranscriber.asrRoutingReport
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { completion(false); return }
            guard let audioFile = saver(samples, entryID) else { completion(false); return }
            self.aiPolisher.writePolishLog(
                asr: "",
                output: "（这段录音识别失败，点击「重试」可重新识别）",
                durationMs: durationMs,
                id: entryID,
                audioFile: audioFile,
                asrRouting: asrRouting
            )
            self.log("Preserved failed recording to history (\(audioFile)) for retry")
            completion(true)
        }
    }

    // MARK: - 工具方法

    /// 短文本直出时去掉末尾断句标点，聊天场景更自然
    private func stripTrailingPunctuationIfSingleSentence(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = result.last, "。".contains(last) {
            result.removeLast()
        }
        return result
    }

    private func log(_ message: String) {
        debugLog?(message)
    }
}

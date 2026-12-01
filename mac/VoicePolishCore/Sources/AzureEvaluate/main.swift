// Author: Zeno Ren
import Foundation
import AVFoundation
import VoicePolishCore

private struct Corpus: Decodable {
    struct Item: Decodable { let id: String; let group: String; let reference: String; let terms: [String] }
    let author: String
    let cases: [Item]
}

private struct Measurement: Codable {
    let id: String
    let provider: String
    var status: String
    var audioSeconds: Double?
    var raw: String?
    var polished: String?
    var asrMilliseconds: Int?
    var totalMilliseconds: Int?
    var asrAttempts: Int?
    var textInputTokens: Int?
    var textOutputTokens: Int?
    var chineseCER: Double?
    var englishWER: Double?
    var missingRawTerms: [String]?
    var missingPolishedTerms: [String]?
    var error: String?
}

@main
enum AzureEvaluate {
    static func main() async {
        do { try await run() }
        catch { FileHandle.standardError.write(Data(("Evaluation failed: \(error.localizedDescription)\n").utf8)); exit(1) }
    }

    private static func run() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--failover-smoke", args.count >= 3 {
            guard args.contains("--run") else {
                print("Author: Zeno Ren · Dry run: five synthetic-audio checks (two inject a local HTTP 503, then call the real backup). Add --run --environment. No API calls made.")
                return
            }
            guard args.contains("--environment") else { throw failure("Failover smoke requires --environment; app settings are never modified") }
            try await failoverSmoke(audio: URL(fileURLWithPath: args[1]), output: URL(fileURLWithPath: args[2]))
            return
        }
        if args.first == "--text-smoke", args.count == 2 {
            try await textSmoke(output: URL(fileURLWithPath: args[1]))
            return
        }
        guard args.count >= 3 else {
            print("Author: Zeno Ren\nUsage: AzureEvaluate MANIFEST AUDIO_DIRECTORY NEW_OUTPUT_DIRECTORY [--run] [--providers=current,azure_openai,azure_mai,azure_speech]\nDefault is a dry run: no Keychain access, network requests, or output files.")
            return
        }
        let manifest = URL(fileURLWithPath: args[0])
        let audioDirectory = URL(fileURLWithPath: args[1], isDirectory: true)
        let outputDirectory = URL(fileURLWithPath: args[2], isDirectory: true)
        let corpus = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: manifest))
        guard Set(corpus.cases.map(\.id)).count == corpus.cases.count,
              corpus.cases.allSatisfy({ !$0.id.isEmpty && $0.id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else {
            throw failure("Manifest IDs must be unique ASCII letters, numbers or hyphens")
        }
        let requested = args.first { $0.hasPrefix("--providers=") }.map { String($0.dropFirst(12)) } ?? "azure_openai,azure_mai,azure_speech"
        let providers = requested.split(separator: ",").map(String.init)
        guard !providers.isEmpty, providers.allSatisfy({ $0 == "current" || AzureASRKind(rawValue: $0) != nil }) else { throw failure("Unknown provider") }
        let present = corpus.cases.filter { FileManager.default.fileExists(atPath: audioDirectory.appendingPathComponent($0.id + ".wav").path) }
        print("Author: Zeno Ren · \(present.count)/\(corpus.cases.count) recordings available · providers: \(providers.joined(separator: ", "))")
        guard args.contains("--run") else { print("Dry run complete. No API calls made. Record each case as ID.wav (16 kHz, mono), then add --run."); return }
        guard !present.isEmpty else { throw failure("No recordings available; no API calls made") }
        guard !FileManager.default.fileExists(atPath: outputDirectory.path) else { throw failure("Output directory already exists; choose a new run directory") }

        // Snapshot settings into a temporary config with memory-only secrets. Never
        // change the user's selected provider or persist credentials in the report.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("typefree-eval-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let original: VoicePolishConfig
        if args.contains("--environment") {
            original = VoicePolishConfig(configDir: scratch.appendingPathComponent("environment"), secrets: InMemorySecretStore())
            try AzureEnvironmentSetup.apply(ProcessInfo.processInfo.environment, to: original)
        } else { original = .shared }
        let config = VoicePolishConfig(configDir: scratch, secrets: InMemorySecretStore())
        var settings = original.loadConfig()
        settings["polish_provider"] = "azure_openai"
        for key in ["azure_openai_api_key", "azure_speech_api_key", "bigasr_api_key", "bigasr_access_token", "dashscope_api_key", "ark_api_key", "zhipu_api_key"] {
            settings.removeValue(forKey: key)
            if let secret = original.string(forKey: key) { config.saveSecret(secret, forKey: key) }
        }
        config.save(values: settings)
        let polisher = AIPolisher(config: config)
        guard polisher.isConfigured() else { throw failure("Configure Azure text endpoint, Key and deployment in the app first") }
        for provider in providers {
            let version = provider == "current" ? CloudASRTranscriber(config: original).currentVersion() : CloudASRTranscriber.ASRVersion(rawValue: provider)!
            guard CloudASRTranscriber(config: config).isConfigured(version: version) else { throw failure("Missing configuration for \(provider); no API calls made") }
        }
        // Decode every available recording before incurring any API cost.
        var recordings: [String: [Float]] = [:]
        for item in present { recordings[item.id] = try readAudio(audioDirectory.appendingPathComponent(item.id + ".wav")) }
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var measurements: [Measurement] = []
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let output = outputDirectory.appendingPathComponent("results.jsonl")
        FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let handle = try FileHandle(forWritingTo: output); defer { try? handle.close() }
        for item in corpus.cases {
            for provider in providers {
                var result = Measurement(id: item.id, provider: provider, status: "missing_audio")
                if let samples = recordings[item.id] {
                    let started = Date()
                    result.audioSeconds = Double(samples.count) / 16000
                    do {
                        let transcript: TranscriptionResult
                        if provider == "current" {
                            let legacy = CloudASRTranscriber(config: config)
                            let raw: String = try await withCheckedThrowingContinuation { continuation in
                                legacy.transcribeAuto(samples: samples, version: legacy.currentVersion()) { continuation.resume(with: $0) }
                            }
                            transcript = TranscriptionResult(text: raw)
                        } else {
                            transcript = try await withCheckedThrowingContinuation { continuation in
                                AzureFileTranscriber(kind: AzureASRKind(rawValue: provider)!, config: config).transcribe(samples: samples, sampleRate: 16000) { continuation.resume(with: $0) }
                            }
                            result.asrAttempts = transcript.attempts
                        }
                        result.asrMilliseconds = Int(Date().timeIntervalSince(started) * 1000)
                        result.raw = transcript.text
                        result.chineseCER = errorRate(tokens(item.reference, pattern: "[\\p{Han}]"), tokens(transcript.text, pattern: "[\\p{Han}]"))
                        result.englishWER = errorRate(tokens(item.reference, pattern: "[A-Za-z]+(?:['’-][A-Za-z]+)*"), tokens(transcript.text, pattern: "[A-Za-z]+(?:['’-][A-Za-z]+)*"))
                        result.missingRawTerms = item.terms.filter { !transcript.text.localizedCaseInsensitiveContains($0) }
                        var usage: TokenUsage?
                        let polished: String
                        if transcript.text.isEmpty { polished = "" }
                        else {
                            polished = try await withCheckedThrowingContinuation { continuation in
                                polisher.polishCloudASROutput(text: transcript.text, onUsage: { usage = $0 }) { continuation.resume(with: $0) }
                            }
                        }
                        result.polished = polished
                        result.textInputTokens = usage?.input; result.textOutputTokens = usage?.output
                        result.missingPolishedTerms = item.terms.filter { !polished.localizedCaseInsensitiveContains($0) }
                        result.status = "success"
                    } catch { result.status = "failed"; result.error = error.localizedDescription }
                    result.totalMilliseconds = Int(Date().timeIntervalSince(started) * 1000)
                }
                measurements.append(result)
                try handle.write(contentsOf: encoder.encode(result) + Data([10]))
                try handle.synchronize()
                print("\(item.id) · \(provider) · \(result.status)")
            }
        }
        let summary: [String: Any] = ["author": "Zeno Ren", "createdAt": ISO8601DateFormatter().string(from: Date()),
            "note": "File ASR plus text processing; excludes microphone, recording-time uploads and text delivery. Token fields may be absent; no currency estimate. Review numbers, negation and meaning manually.",
            "providers": providers.map { provider -> [String: Any] in
                let rows = measurements.filter { $0.provider == provider }
                let successful = rows.filter { $0.status == "success" }
                let times = successful.compactMap(\.totalMilliseconds).sorted()
                var item: [String: Any] = ["provider": provider, "success": successful.count,
                    "failed": rows.filter { $0.status == "failed" }.count, "missingAudio": rows.filter { $0.status == "missing_audio" }.count]
                if !times.isEmpty {
                    item["p50Milliseconds"] = times[Int(ceil(Double(times.count) * 0.5)) - 1]
                    item["p95Milliseconds"] = times[Int(ceil(Double(times.count) * 0.95)) - 1]
                }
                return item
            }]
        let summaryURL = outputDirectory.appendingPathComponent("summary.json")
        try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]).write(to: summaryURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: summaryURL.path)
        print("Results saved to \(outputDirectory.path). Missing recordings are not counted as passed.")
    }

    private static func readAudio(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1,
              file.length > 0, file.length < 12_000_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw failure("\(url.lastPathComponent): expected 16 kHz mono audio shorter than 12.5 minutes")
        }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { throw failure("Cannot decode \(url.lastPathComponent)") }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    /// Opt-in live checks of the same polish, translation and SSE answer methods
    /// the app uses. Environment keys stay in memory; only synthetic text is sent.
    private static func textSmoke(output: URL) async throws {
        guard !FileManager.default.fileExists(atPath: output.path) else { throw failure("Output already exists") }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("typefree-smoke-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let config = VoicePolishConfig(configDir: scratch, secrets: InMemorySecretStore())
        try AzureEnvironmentSetup.apply(ProcessInfo.processInfo.environment, to: config)
        let polisher = AIPolisher(config: config)
        var results: [[String: Any]] = []
        for task in ["polish", "translation", "answer"] {
            let started = Date()
            var usage: TokenUsage?
            var updates = 0
            do {
                let text: String = try await withCheckedThrowingContinuation { continuation in
                    if task == "answer" {
                        polisher.answer(question: "前面我说使用哪个服务？只回答服务名称。",
                            history: [(question: "我正在使用 Azure OpenAI。", answer: "了解。")],
                            onPartial: { _ in updates += 1 }, onUsage: { usage = $0 }) { continuation.resume(with: $0) }
                    } else {
                        polisher.polishCloudASROutput(text: "嗯，今天先测试 Azure OpenAI，不要删除历史记录，预算是五百美元。",
                            outputLanguage: task == "translation" ? OutputLanguage.builtin[0] : nil,
                            onUsage: { usage = $0 }) { continuation.resume(with: $0) }
                    }
                }
                var record: [String: Any] = ["task": task, "status": "success", "text": text,
                    "milliseconds": Int(Date().timeIntervalSince(started) * 1000), "streamUpdates": updates]
                if let usage { record["inputTokens"] = usage.input; record["outputTokens"] = usage.output }
                results.append(record)
            } catch {
                results.append(["task": task, "status": "failed", "error": error.localizedDescription])
            }
        }
        let report: [String: Any] = ["author": "Zeno Ren", "deployment": config.string(forKey: "azure_openai_deployment") ?? "", "results": results]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
        print(String(decoding: data, as: UTF8.self))
        if results.contains(where: { $0["status"] as? String != "success" }) { throw failure("Some live text checks failed; see the report") }
    }

    private final class InjectedUnavailable: FileTranscribing {
        func transcribe(samples: [Float], sampleRate: Int, completion: @escaping (Result<TranscriptionResult, Error>) -> Void) -> AIRequestCancelling? {
            completion(.failure(AzureServiceError.http(status: 503, code: "simulated_for_validation", requestID: nil, retryAfter: nil)))
            return nil
        }
    }

    /// Bounded, opt-in live validation using a user-provided synthetic WAV. Injected
    /// failures are explicitly recorded; they do not claim an actual Azure outage.
    private static func failoverSmoke(audio: URL, output: URL) async throws {
        guard !FileManager.default.fileExists(atPath: output.path) else { throw failure("Output already exists") }
        let samples = try readAudio(audio)
        guard !samples.isEmpty, samples.count <= 16000 * 30 else { throw failure("Use a synthetic WAV of at most 30 seconds") }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("typcho-failover-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let config = VoicePolishConfig(configDir: scratch, secrets: InMemorySecretStore())
        try AzureEnvironmentSetup.apply(ProcessInfo.processInfo.environment, to: config)
        var records: [[String: Any]] = []
        let scenarios: [(String, CloudASRTranscriber.ASRVersion, Bool, String)] = [
            ("mai-direct", .azureMAI, false, "verbatim"),
            ("speech-direct", .azureSpeech, false, "verbatim"),
            ("mai-clean-recovery", .azureMAI, false, "clean"),
            ("injected-mai-503-to-real-speech", .azureMAI, true, "verbatim"),
            ("injected-speech-503-to-real-mai", .azureSpeech, true, "verbatim")
        ]
        for (name, primary, injected, style) in scenarios {
            config.save(values: ["bigasr_version": primary.rawValue, "azure_speech_style": style, "azure_asr_failover_enabled": true])
            let factory: ((AzureASRKind) -> FileTranscribing)? = injected ? { kind in
                if kind == primary.azureKind { return InjectedUnavailable() }
                return AzureFileTranscriber(kind: kind, config: config, styleOverride: "verbatim", maxAttempts: 1)
            } : nil
            let transcriber = CloudASRTranscriber(config: config, azureFactory: factory)
            let started = Date()
            var record: [String: Any] = ["scenario": name, "primaryFailureInjected": injected]
            do {
                let text: String = try await withCheckedThrowingContinuation { continuation in
                    transcriber.transcribeAuto(samples: samples, sampleRate: 16000, version: primary) { continuation.resume(with: $0) }
                }
                guard !text.isEmpty else { throw failure("Empty transcription") }
                let expected = injected ? primary.azureKind!.backup!.rawValue : primary.rawValue
                guard transcriber.asrRoutingReport?.usedModels.contains(expected) == true else { throw failure("Unexpected effective model") }
                record["status"] = "success"; record["syntheticText"] = text
            } catch { record["status"] = "failed"; record["error"] = error.localizedDescription }
            record["milliseconds"] = Int(Date().timeIntervalSince(started) * 1000)
            if let report = transcriber.asrRoutingReport {
                record["routing"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(report))
            }
            records.append(record)
            print("\(name): \(record["status"]!)")
        }
        let data = try JSONSerialization.data(withJSONObject: ["author": "Zeno Ren", "results": records], options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
        if records.contains(where: { $0["status"] as? String != "success" }) { throw failure("Some failover checks failed; see report") }
    }
    private static func tokens(_ text: String, pattern: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern)
        let value = text.lowercased() as NSString
        return regex.matches(in: value as String, range: NSRange(location: 0, length: value.length)).map { value.substring(with: $0.range) }
    }
    private static func errorRate(_ reference: [String], _ hypothesis: [String]) -> Double? {
        guard !reference.isEmpty else { return nil }
        var row = Array(0...hypothesis.count)
        for (i, expected) in reference.enumerated() {
            var next = [i + 1]
            for (j, actual) in hypothesis.enumerated() { next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (expected == actual ? 0 : 1))) }
            row = next
        }
        return Double(row.last!) / Double(reference.count)
    }
    private static func failure(_ message: String) -> NSError { NSError(domain: "AzureEvaluate", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

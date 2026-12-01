// Author: Zeno Ren
import Foundation

public final class AzureFileTranscriber: FileTranscribing {
    private let kind: AzureASRKind
    struct Snapshot {
        let settings: (url: URL, auth: AzureAuth, deployment: String?)
        let style: String?
        let locale: String?
        init(kind: AzureASRKind, config: VoicePolishConfig) throws {
            settings = try AzureConfiguration.speech(config: config, kind: kind)
            style = config.string(forKey: "azure_speech_style")
            locale = config.string(forKey: "azure_speech_locale")
        }
    }
    private let configuration: () throws -> Snapshot
    private let transport: AzureHTTPClient
    private let vocabulary: () -> [String]
    private let styleOverride: String?
    private let maxAttempts: Int

    public init(kind: AzureASRKind, config: VoicePolishConfig = .shared, session: URLSession = .shared,
                vocabulary: @escaping () -> [String] = { PersonalVocabulary.currentWords() },
                styleOverride: String? = nil, maxAttempts: Int = 2) {
        self.kind = kind; configuration = { try Snapshot(kind: kind, config: config) }
        transport = AzureHTTPClient(session: session); self.vocabulary = vocabulary
        self.styleOverride = styleOverride; self.maxAttempts = maxAttempts
    }

    init(kind: AzureASRKind, snapshot: Result<Snapshot, Error>, session: URLSession,
         vocabulary: @escaping () -> [String], styleOverride: String?) {
        self.kind = kind; configuration = { try snapshot.get() }
        transport = AzureHTTPClient(session: session); self.vocabulary = vocabulary
        self.styleOverride = styleOverride; maxAttempts = 1
    }

    @discardableResult
    public func transcribe(samples: [Float], sampleRate: Int = 16000,
                           completion: @escaping (Result<TranscriptionResult, Error>) -> Void) -> AIRequestCancelling? {
        do {
            let snapshot = try configuration()
            let settings = snapshot.settings
            guard sampleRate > 0, !samples.isEmpty, samples.allSatisfy({ $0.isFinite }) else {
                throw AzureServiceError.invalidAudio("音频为空或格式无效")
            }
            let limit = kind == .openAI ? 25_000_000 : 500_000_000
            guard samples.count <= (limit - 44) / 2 else { throw AzureServiceError.invalidAudio("音频超过 Azure 文件大小限制，请分段录音") }
            guard let wav = WAVEncoder.makeWAVData(from: samples, sampleRate: sampleRate) else { throw AzureServiceError.invalidAudio("WAV 音频编码失败") }
            var form = AzureMultipart()
            let words = vocabulary().filter { !$0.isEmpty }.prefix(80)
            if kind == .openAI {
                form.field("model", settings.deployment!)
                form.field("response_format", "json")
                if !words.isEmpty { form.field("prompt", words.joined(separator: ", ")) }
                form.file("file", filename: "recording.wav", data: wav)
            } else {
                var definition: [String: Any] = [:]
                if kind == .mai {
                    let style = (styleOverride ?? snapshot.style) == "clean" ? "clean" : "verbatim"
                    definition["enhancedMode"] = ["enabled": true, "model": "MAI-Transcribe-2", "modelOptions": ["transcribeStyle": style]]
                }
                if let locale = snapshot.locale?.trimmingCharacters(in: .whitespacesAndNewlines), !locale.isEmpty {
                    guard !locale.contains(","), !locale.contains(";") else { throw AzureServiceError.configuration("Speech 语言提示只填写一个语言；中英混说建议留空自动识别") }
                    // Shared language hint, translated to the selected engine's locale convention.
                    let fastLocales = ["zh": "zh-CN", "en": "en-US", "ja": "ja-JP", "ko": "ko-KR", "fr": "fr-FR", "de": "de-DE", "es": "es-ES"]
                    let effectiveLocale = kind == .mai ? (locale.split(separator: "-").first.map(String.init) ?? locale) : (fastLocales[locale] ?? locale)
                    definition["locales"] = [effectiveLocale]
                }
                if !words.isEmpty { definition["phraseList"] = ["phrases": Array(words)] }
                let json = try JSONSerialization.data(withJSONObject: definition, options: .sortedKeys)
                form.field("definition", String(decoding: json, as: UTF8.self))
                form.file("audio", filename: "recording.wav", data: wav)
            }
            var request = URLRequest(url: settings.url)
            request.httpMethod = "POST"
            request.setValue("multipart/form-data; boundary=\(form.boundary)", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = min(600, max(60, Double(samples.count) / Double(sampleRate) * 0.5 + 60))
            request.httpBody = form.finish()
            let kind = self.kind
            let started = Date()
            func finish(_ result: Result<AzureHTTPResponse, Error>) {
                completion(result.flatMap { response in
                    Result {
                        guard let json = try JSONSerialization.jsonObject(with: response.data) as? [String: Any] else { throw AzureServiceError.invalidResponse }
                        let text: String
                        if kind == .openAI {
                            guard let value = json["text"] as? String else { throw AzureServiceError.invalidResponse }
                            text = value
                        } else {
                            guard let phrases = json["combinedPhrases"] as? [[String: Any]],
                                  phrases.allSatisfy({ $0["text"] is String }) else { throw AzureServiceError.invalidResponse }
                            text = TranscriptJoiner.join(phrases.compactMap { $0["text"] as? String })
                        }
                        return TranscriptionResult(text: text.trimmingCharacters(in: .whitespacesAndNewlines), requestID: response.requestID, usage: .parse(json["usage"]),
                            attempts: response.attempts, elapsedMilliseconds: Int(Date().timeIntervalSince(started) * 1000))
                    }
                })
            }
            let transport = self.transport, maxAttempts = self.maxAttempts
            return settings.auth.send(request, keyHeader: kind == .openAI ? "api-key" : "Ocp-Apim-Subscription-Key",
                                      using: { transport.send($0, maxAttempts: maxAttempts, completion: finish) },
                                      failure: { finish(.failure($0)) })
        } catch { completion(.failure(error)); return nil }
    }
}

private struct AzureMultipart {
    let boundary = "Typefree-" + UUID().uuidString
    private var data = Data()
    private mutating func append(_ text: String) { data.append(Data(text.utf8)) }
    mutating func field(_ name: String, _ value: String) {
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
    }
    mutating func file(_ name: String, filename: String, data bytes: Data) {
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: audio/wav\r\n\r\n")
        data.append(bytes); append("\r\n")
    }
    mutating func finish() -> Data { append("--\(boundary)--\r\n"); return data }
}

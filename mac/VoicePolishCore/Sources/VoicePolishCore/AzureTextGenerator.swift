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
            request.timeoutInterval = task == .answer ? 90 : 60
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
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
            return profile.auth.send(request, keyHeader: "api-key",
                                     using: { transport.send($0, onData: streaming ? { decoder.append($0) } : nil, completion: finish) },
                                     failure: { finish(.failure($0)) })
        } catch { completion(.failure(error)); return nil }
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
    init(onPartial: ((String) -> Void)?) { self.onPartial = onPartial }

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
        guard done, reason == "stop" else { throw AzureServiceError.incomplete }
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { throw AzureServiceError.invalidResponse }
        return TextGenerationResult(text: content, usage: usage)
    }
}

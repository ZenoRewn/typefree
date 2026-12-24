// Author: Zeno Ren
import Foundation

/// 可选的 Gemini 整理模型（2026-12-23 核对 Google 官方文档，两个都是 Stable）。
/// 3.x 不能完全关闭思考，这里各取文档允许的最低一档；配置里填了别的模型就用它自己的默认值。
public struct GeminiModel: Equatable {
    public static let provider = "gemini"
    public static let configKey = "gemini_polish_model"
    public static let presets = [
        GeminiModel(id: "gemini-3.8-flash", title: "Gemini 3.8 Flash · 质量优先", effort: "low"),
        GeminiModel(id: "gemini-3.5-flash-lite", title: "Gemini 3.5 Flash-Lite · 速度优先", effort: "minimal"),
    ]
    public let id: String
    public let title: String
    let effort: String?

    public static func current(_ config: VoicePolishConfig) -> GeminiModel {
        guard let id = config.string(forKey: configKey) else { return presets[0] }
        return presets.first { $0.id == id } ?? GeminiModel(id: id, title: "自定义：\(id)", effort: nil)
    }
}

/// 用用户自己的 Key 直连 Google 的 OpenAI 兼容接口。
final class GeminiTextGenerator: TextGenerating {
    static let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")!
    static func apiKey(_ config: VoicePolishConfig) -> String? {
        config.string(forKey: "gemini_api_key", envKey: "GEMINI_API_KEY")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private let config: VoicePolishConfig
    private let transport: AzureHTTPClient
    init(config: VoicePolishConfig, session: URLSession) {
        self.config = config; transport = AzureHTTPClient(session: session)
    }

    @discardableResult
    func generate(task: TextGenerationTask, messages: [[String: String]], onPartial: ((String) -> Void)?,
                  completion: @escaping (Result<TextGenerationResult, Error>) -> Void) -> AIRequestCancelling? {
        guard let key = Self.apiKey(config) else { completion(.failure(GeminiServiceError.missingKey)); return nil }
        let model = GeminiModel.current(config)
        let streaming = task == .answer
        var body: [String: Any] = ["model": model.id, "messages": messages, "stream": streaming]
        if !streaming, let effort = model.effort { body["reasoning_effort"] = effort }
        var request = URLRequest(url: Self.url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(streaming ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = AzureTextGenerator.timeout(task: task, textCount: messages.last?["content"]?.count ?? 0)
        do { request.httpBody = try JSONSerialization.data(withJSONObject: body) } catch { completion(.failure(error)); return nil }
        // Google 的文档没有写明流以 [DONE] 收尾，所以以 finish_reason 为准。
        let decoder = AzureChatStreamDecoder(onPartial: onPartial, requiresDoneMarker: false)
        let started = Date()
        return transport.send(request, onData: streaming ? { decoder.append($0) } : nil) { result in
            completion(result.flatMap { response in
                Result {
                    let parsed = try streaming ? decoder.finish() : AzureTextGenerator.parse(response.data)
                    return TextGenerationResult(text: parsed.text, usage: parsed.usage, attempts: response.attempts,
                                                elapsedMilliseconds: Int(Date().timeIntervalSince(started) * 1000))
                }
            }.mapError(GeminiServiceError.from))
        }
    }
}

enum GeminiServiceError: LocalizedError {
    case missingKey, http(Int), contentFiltered, incomplete, invalidResponse

    /// 传输层与 Azure 共用，报错换成 Gemini 的说法；断网、超时等系统错误原样返回。
    static func from(_ error: Error) -> Error {
        guard let error = error as? AzureServiceError else { return error }
        switch error {
        case .http(let status, _, _, _): return Self.http(status)
        case .contentFiltered: return Self.contentFiltered
        case .incomplete: return Self.incomplete
        default: return Self.invalidResponse
        }
    }

    var errorDescription: String? {
        switch self {
        case .missingKey: return "请在「模型 → 文字整理」填写 Gemini API Key"
        case .contentFiltered: return "Gemini 的内容过滤阻止了本次请求"
        case .incomplete: return "Gemini 的输出不完整，已放弃这次结果"
        case .invalidResponse: return "Gemini 返回了无法解析的结果"
        case .http(400), .http(401), .http(403): return "Gemini 拒绝了请求，请检查 API Key 是否正确、所在地区是否可用"
        case .http(404): return "Gemini 模型不存在或已下线，请换一个模型"
        case .http(429): return "Gemini 请求过多或额度已用完，请稍后重试"
        case .http(let status): return "Gemini 请求失败（HTTP \(status)）"
        }
    }
}

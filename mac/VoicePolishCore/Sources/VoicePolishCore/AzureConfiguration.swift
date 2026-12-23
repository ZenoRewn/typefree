// Author: Zeno Ren
import Foundation

public enum AzureASRKind: String, CaseIterable {
    case openAI = "azure_openai"
    case speechFast = "azure_speech"
    case mai = "azure_mai"
}

public enum AzureServiceError: LocalizedError {
    case configuration(String)
    case http(status: Int, code: String?, requestID: String?, retryAfter: TimeInterval?)
    /// The Entra token was issued by another tenant than the one owning the resource.
    case tenantMismatch
    case invalidResponse
    case contentFiltered
    case incomplete
    case invalidAudio(String)

    public var statusCode: Int? {
        if case .http(let status, _, _, _) = self { return status }; return nil
    }
    public var errorDescription: String? {
        switch self {
        case .configuration(let message), .invalidAudio(let message): return message
        case .tenantMismatch: return "登录的租户与 Azure 资源所在租户不同，请到「模型 → Azure 连接」选择资源所在的租户后重试"
        case .invalidResponse: return "Azure 返回了无法解析的结果"
        case .contentFiltered: return "Azure 内容过滤阻止了本次请求，未输出不完整文本"
        case .incomplete: return "Azure 输出未完成，请缩短输入或提高输出预算后重试"
        case .http(let status, let code, let requestID, _):
            let message: String
            switch status {
            case 400 where code == "unsupported_transcript_mode":
                message = "当前 Azure MAI 服务不支持所选转写风格，请在「模型 → MAI 转写风格」选择「逐字保留」后重试；口头语可由语音优化清理"
            case 400: message = "Azure 请求参数不被服务接受（HTTP 400），请检查所选模型、转写风格和语言提示"
            case 401: message = "Azure Key 或 Entra ID 令牌无效，或与资源 endpoint 不匹配（Entra ID 需使用自定义子域名 endpoint）"
            case 403: message = "Azure 拒绝访问，请检查 RBAC 角色（如 Cognitive Services User）、网络规则或服务是否开通"
            case 404: message = "Azure endpoint 或部署名称不存在"
            case 408: message = "Azure 处理超时"
            case 413: message = "音频超过 Azure 接口大小限制，请分段录音"
            case 429: message = "Azure 请求限流或配额不足，请稍后重试"
            default: message = "Azure 请求失败（HTTP \(status)）"
            }
            return message + (code.map { " · \($0)" } ?? "") + (requestID.map { " · Request ID: \($0)" } ?? "")
        }
    }
}

public enum AzureEndpoint {
    /// Accept resource roots and copied v1 endpoints, but never embed credentials or
    /// silently send them to an unexpected path/query. Both Azure domain forms work.
    public static func url(_ raw: String, path: String, apiVersion: String? = nil) throws -> URL {
        guard var parts = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
            throw AzureServiceError.configuration("请填写 HTTPS Azure 资源地址，不含 Key、查询参数或账号信息")
        }
        let supplied = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let target = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let prefix = target.hasPrefix("openai/") ? "openai/v1" : "speechtotext"
        guard supplied.isEmpty || supplied == prefix || supplied == target else {
            throw AzureServiceError.configuration("请填写 Azure 资源根地址，例如 https://资源名.openai.azure.com")
        }
        parts.path = "/" + target
        if let version = apiVersion { parts.queryItems = [URLQueryItem(name: "api-version", value: version)] }
        guard let url = parts.url else { throw AzureServiceError.configuration("Azure endpoint 格式无效") }
        return url
    }

    /// Opens the TLS connection while the user is still speaking, so the request after release
    /// can reuse it. Carries no credentials, audio or text; the response is ignored.
    static func prewarm(_ raw: String, session: URLSession) {
        guard var parts = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { return }
        parts.path = "/"; parts.query = nil; parts.fragment = nil
        guard let url = parts.url else { return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = "HEAD"
        session.dataTask(with: request).resume()
    }
}

struct AzureTextConfiguration {
    let url: URL
    let auth: AzureAuth
    let deployment: String
    let reasoning: Bool

    init(config: VoicePolishConfig, task: TextGenerationTask) throws {
        url = try AzureEndpoint.url(config.string(forKey: "azure_openai_endpoint") ?? "", path: "/openai/v1/chat/completions")
        auth = try AzureAuth.resolve(config, keyName: "azure_openai_api_key", label: "Azure OpenAI API Key", env: "AZURE_OPENAI_API_KEY")
        let askDeployment = config.string(forKey: "azure_openai_ask_deployment")
        deployment = task == .answer && askDeployment != nil ? askDeployment! :
            try AzureConfiguration.required(config, "azure_openai_deployment", "Azure 文本部署名称")
        let family = task == .answer ? config.string(forKey: "azure_openai_ask_model_family") : nil
        reasoning = (family ?? config.string(forKey: "azure_openai_model_family") ?? "standard") == "reasoning"
    }
}

enum AzureConfiguration {
    /// Injection point for tests; production reuses one cached CLI provider per login.
    static var tokenProvider: (AzureCLILogin) -> AzureTokenProviding = AzureCLITokenProvider.shared
    static var deviceCodeProvider: (VoicePolishConfig) -> AzureTokenProviding = { EntraDeviceCodeTokenProvider.shared(config: $0) }

    static func required(_ config: VoicePolishConfig, _ key: String, _ label: String, env: String? = nil) throws -> String {
        guard let value = config.string(forKey: key, envKey: env)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            throw AzureServiceError.configuration("请在模型设置中填写\(label)")
        }
        return value
    }

    static func speech(config: VoicePolishConfig, kind: AzureASRKind) throws -> (url: URL, auth: AzureAuth, deployment: String?) {
        if kind == .openAI {
            // The v1 audio route returns DeploymentNotFound for transcribe deployments; the
            // deployment-scoped route works with both keys and Entra tokens.
            let deployment = try required(config, "azure_openai_transcription_deployment", "Azure 语音转写部署名称")
            guard deployment.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) else {
                throw AzureServiceError.configuration("Azure 语音转写部署名称只能包含字母、数字、-、_、.")
            }
            return (try AzureEndpoint.url(config.string(forKey: "azure_openai_endpoint") ?? "", path: "/openai/deployments/\(deployment)/audio/transcriptions", apiVersion: "2025-03-01-preview"),
                    try AzureAuth.resolve(config, keyName: "azure_openai_api_key", label: "Azure OpenAI API Key", env: "AZURE_OPENAI_API_KEY"),
                    deployment)
        }
        let url = try AzureEndpoint.url(config.string(forKey: "azure_speech_endpoint") ?? "", path: "/speechtotext/transcriptions:transcribe", apiVersion: "2025-10-15")
        let auth = try AzureAuth.resolve(config, keyName: "azure_speech_api_key", label: "Azure Speech API Key", env: "AZURE_SPEECH_API_KEY")
        // Regional hosts answer Entra tokens with an opaque 400; say what to change instead.
        if case .bearer = auth, url.host?.hasSuffix(".api.cognitive.microsoft.com") == true {
            throw AzureServiceError.configuration("Entra ID 认证需要 Speech 资源的自定义子域名地址（https://资源名.cognitiveservices.azure.com），区域通用地址不支持")
        }
        return (url, auth, nil)
    }
}

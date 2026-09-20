// Author: Zeno Ren
import Foundation

/// Explicit opt-in bootstrap for a locally built app or the live evaluation CLI.
/// Keys go through SecretStoring; they are never embedded in a bundle or JSON file.
public enum AzureEnvironmentSetup {
    public static func apply(_ environment: [String: String], to config: VoicePolishConfig) throws {
        func optional(_ names: String...) -> String? {
            names.compactMap { environment[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        }
        func required(_ name: String) throws -> String {
            guard let value = optional(name) else { throw AzureServiceError.configuration("环境变量缺少 \(name)") }
            return value
        }
        let endpoint = try required("AZURE_OPENAI_ENDPOINT")
        _ = try AzureEndpoint.url(endpoint, path: "/openai/v1/chat/completions")
        let key = try required("AZURE_OPENAI_API_KEY")
        guard let deployment = optional("AZURE_OPENAI_DEPLOYMENT_NAME", "AZURE_OPENAI_DEPLOYMENT") else {
            throw AzureServiceError.configuration("环境变量缺少 AZURE_OPENAI_DEPLOYMENT_NAME")
        }
        guard let kind = AzureASRKind(rawValue: optional("TYPEFREE_AZURE_ASR") ?? "azure_speech") else {
            throw AzureServiceError.configuration("TYPEFREE_AZURE_ASR 必须是 azure_openai、azure_speech 或 azure_mai")
        }
        let family = optional("TYPEFREE_AZURE_MODEL_FAMILY") ?? "standard"
        guard ["standard", "reasoning"].contains(family) else { throw AzureServiceError.configuration("模型类型必须为 standard 或 reasoning") }
        var values: [String: Any] = ["azure_openai_endpoint": endpoint, "azure_openai_deployment": deployment,
                                     "azure_openai_model_family": family, "polish_provider": "azure_openai", "bigasr_version": kind.rawValue]
        if let transcription = optional("AZURE_OPENAI_TRANSCRIPTION_DEPLOYMENT") { values["azure_openai_transcription_deployment"] = transcription }
        if kind == .openAI, values["azure_openai_transcription_deployment"] == nil {
            throw AzureServiceError.configuration("GPT 转写需要 AZURE_OPENAI_TRANSCRIPTION_DEPLOYMENT 中的实际部署名称")
        }
        let speechKey = optional("AZURE_SPEECH_API_KEY", "AZURE_SPEECH_KEY")
        let region = optional("AZURE_SPEECH_REGION")
        if let region, !region.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            throw AzureServiceError.configuration("AZURE_SPEECH_REGION 格式无效")
        }
        let speechEndpoint = optional("AZURE_SPEECH_ENDPOINT") ?? region.map { "https://\($0).api.cognitive.microsoft.com" }
        if kind != .openAI, speechKey == nil || speechEndpoint == nil {
            throw AzureServiceError.configuration("请提供 AZURE_SPEECH_KEY 和 AZURE_SPEECH_ENDPOINT（或 REGION）")
        }
        if let speechEndpoint {
            _ = try AzureEndpoint.url(speechEndpoint, path: "/speechtotext/transcriptions:transcribe")
            values["azure_speech_endpoint"] = speechEndpoint
        }
        // Complete validation before changing any saved values or selected route.
        guard config.saveSecret(key, forKey: "azure_openai_api_key") else {
            throw AzureServiceError.configuration("Azure OpenAI Key 保存到钥匙串失败")
        }
        if let speechKey, !config.saveSecret(speechKey, forKey: "azure_speech_api_key") {
            throw AzureServiceError.configuration("Azure Speech Key 保存到钥匙串失败")
        }
        config.save(values: values)
        guard AIPolisher(config: config).isConfigured(), CloudASRTranscriber(config: config).isConfigured() else {
            throw AzureServiceError.configuration("Azure 配置写入后验证失败，请检查本机配置目录权限")
        }
    }
}

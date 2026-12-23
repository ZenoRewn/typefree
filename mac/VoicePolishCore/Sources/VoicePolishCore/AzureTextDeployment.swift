// Author: Zeno Ren
import Foundation

/// 当前 Azure 资源里能用来整理文字的 OpenAI 部署，供设置页直接选择，不必手抄部署名。
public struct AzureTextDeployment: Equatable {
    public let name: String
    public let model: String
    let version: String

    /// `azure_openai_model_family` 的取值。GPT-4 系列接受采样参数，之后的都是推理模型。
    public var family: String { model.hasPrefix("gpt-4") || model.hasPrefix("gpt-35") ? "standard" : "reasoning" }
    /// 微软文档（2026-12-23）列明这几个不接受 `reasoning_effort: none`。
    var alwaysReasons: Bool {
        ["gpt-6-astra", "gpt-6.1-sol", "gpt-6.2-", "gpt-6.3-"].contains(where: model.hasPrefix)
    }
    public var title: String {
        (name == model ? name : "\(name)（\(model)）") + (alwaysReasons ? " · 不能关闭推理，会慢一些" : "")
    }

    /// 只读取部署列表，不发文字，也不产生用量。会阻塞数秒，须在后台线程调用；读不到时返回 nil。
    public static func list(config: VoicePolishConfig) -> [AzureTextDeployment]? {
        guard let endpoint = config.string(forKey: "azure_openai_endpoint"), let az = AzureCLITokenProvider.locateCLI() else { return nil }
        let login = config.string(forKey: "azure_cli_subscription").map { ["--subscription", $0] } ?? []
        func run(_ arguments: [String]) -> Data? {
            try? AzureCLITokenProvider.execute(az, ["cognitiveservices", "account"] + arguments + login + ["--output", "json"], timeout: 40)
        }
        guard let accounts = run(["list"]), let resource = resource(in: accounts, endpoint: endpoint),
              let deployments = run(["deployment", "list", "--name", resource.name, "--resource-group", resource.group]) else { return nil }
        return parse(deployments)
    }

    static func resource(in data: Data, endpoint: String) -> (name: String, group: String)? {
        func host(_ raw: String) -> String? {
            URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased()
        }
        guard let wanted = host(endpoint),
              let accounts = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        for account in accounts {
            guard let name = account["name"] as? String, let group = account["resourceGroup"] as? String,
                  let properties = account["properties"] as? [String: Any] else { continue }
            let addresses = [properties["endpoint"] as? String].compactMap { $0 }
                + (properties["endpoints"] as? [String: Any] ?? [:]).values.compactMap { $0 as? String }
            if addresses.contains(where: { host($0) == wanted }) { return (name, group) }
        }
        return nil
    }

    static func parse(_ data: Data) -> [AzureTextDeployment] {
        guard let entries = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return entries.compactMap { entry -> AzureTextDeployment? in
            guard let name = entry["name"] as? String, let properties = entry["properties"] as? [String: Any],
                  properties["provisioningState"] as? String == "Succeeded",
                  (properties["capabilities"] as? [String: Any])?["chatCompletion"] as? String == "true",
                  let model = properties["model"] as? [String: Any], model["format"] as? String == "OpenAI",
                  let modelName = model["name"] as? String else { return nil }
            return AzureTextDeployment(name: name, model: modelName, version: model["version"] as? String ?? "")
        }.sorted {
            if $0.alwaysReasons != $1.alwaysReasons { return !$0.alwaysReasons }
            return $0.version != $1.version ? $0.version > $1.version : $0.name < $1.name
        }
    }
}

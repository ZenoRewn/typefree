// Author: Zeno Ren
import Foundation

public protocol AzureTokenProviding: AnyObject {
    func token(completion: @escaping (Result<String, Error>) -> Void)
}

/// How a request proves identity: a resource key, or a Microsoft Entra ID bearer token.
enum AzureAuth {
    case apiKey(String)
    case bearer(AzureTokenProviding, tenant: String?)

    static let scope = "https://cognitiveservices.azure.com/.default"

    /// Stable, non-secret identity of the credential, used to scope cached connection checks.
    var fingerprint: String {
        switch self {
        case .apiKey(let key): return key
        case .bearer(_, let tenant): return "entra:" + (tenant ?? "")
        }
    }

    static func resolve(_ config: VoicePolishConfig, keyName: String, label: String, env: String) throws -> AzureAuth {
        switch config.string(forKey: "azure_auth_mode") ?? "api_key" {
        case "azure_cli":
            let tenant = config.string(forKey: "azure_tenant_id")?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = tenant?.isEmpty == false ? tenant : nil
            return .bearer(AzureConfiguration.tokenProvider(normalized), tenant: normalized)
        case "entra_device":
            let tenant = config.string(forKey: "azure_tenant_id")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let client = config.string(forKey: "azure_client_id")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !tenant.isEmpty, !client.isEmpty else {
                throw AzureServiceError.configuration("请填写租户 ID 和 App Registration 的 Client ID")
            }
            return .bearer(AzureConfiguration.deviceCodeProvider(config), tenant: tenant + "/" + client)
        case "api_key":
            return .apiKey(try AzureConfiguration.required(config, keyName, label, env: env))
        default:
            throw AzureServiceError.configuration("Azure 认证方式无效")
        }
    }

    /// Attaches credentials, then sends. Cancelling before the token arrives sends nothing.
    func send(_ request: URLRequest, keyHeader: String, using send: @escaping (URLRequest) -> AIRequestCancelling,
              failure: @escaping (Error) -> Void) -> AIRequestCancelling {
        switch self {
        case .apiKey(let key):
            var request = request
            request.setValue(key, forHTTPHeaderField: keyHeader)
            return send(request)
        case .bearer(let provider, _):
            let call = AzureAuthorizedCall(failure: failure)
            provider.token { result in
                switch result {
                case .success(let token):
                    var request = request
                    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    call.start { send(request) }
                case .failure(let error): call.fail(error)
                }
            }
            return call
        }
    }
}

private final class AzureAuthorizedCall: AIRequestCancelling, @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var inner: AIRequestCancelling?
    private let failure: (Error) -> Void
    init(failure: @escaping (Error) -> Void) { self.failure = failure }

    func start(_ make: () -> AIRequestCancelling) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        inner = make()
    }
    func fail(_ error: Error) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        lock.unlock()
        failure(error)
    }
    func cancel() {
        lock.lock()
        if let inner { lock.unlock(); inner.cancel(); return }
        let first = !finished
        finished = true
        lock.unlock()
        if first { failure(URLError(.cancelled)) }
    }
}

/// Reuses the user's existing `az login` session. Tokens are cached in memory only
/// and refreshed five minutes before expiry; nothing is written to disk by this app.
public final class AzureCLITokenProvider: AzureTokenProviding, @unchecked Sendable {
    private static let lock = NSLock()
    private static var instances: [String: AzureCLITokenProvider] = [:]
    public static func shared(_ tenant: String?) -> AzureTokenProviding {
        lock.lock(); defer { lock.unlock() }
        let key = tenant ?? ""
        if let existing = instances[key] { return existing }
        let created = AzureCLITokenProvider(tenant: tenant)
        instances[key] = created
        return created
    }

    private let tenant: String?
    private let locate: () -> URL?
    private let run: (URL, [String]) throws -> Data
    private let now: () -> Date
    private let queue = DispatchQueue(label: "typefree.azure-cli-token")
    private var cached: (token: String, expires: Date)?

    init(tenant: String?, locate: @escaping () -> URL? = AzureCLITokenProvider.locateCLI,
         run: @escaping (URL, [String]) throws -> Data = AzureCLITokenProvider.execute, now: @escaping () -> Date = Date.init) {
        self.tenant = tenant; self.locate = locate; self.run = run; self.now = now
    }

    public func token(completion: @escaping (Result<String, Error>) -> Void) {
        // Serial queue: concurrent callers share one `az` invocation instead of racing.
        queue.async {
            if let cached = self.cached, cached.expires.timeIntervalSince(self.now()) > 300 {
                completion(.success(cached.token)); return
            }
            completion(Result {
                guard let az = self.locate() else {
                    throw AzureServiceError.configuration("未找到 Azure CLI，请先安装（brew install azure-cli）并执行 az login")
                }
                var args = ["account", "get-access-token", "--scope", AzureAuth.scope, "--output", "json"]
                if let tenant = self.tenant { args += ["--tenant", tenant] }
                let data: Data
                do { data = try self.run(az, args) } catch {
                    throw AzureServiceError.configuration("无法获取 Entra ID 令牌，请在终端执行 az login\(self.tenant.map { " --tenant \($0)" } ?? "") 后重试")
                }
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let token = json["accessToken"] as? String, !token.isEmpty,
                      let expires = (json["expires_on"] as? NSNumber)?.doubleValue ?? (json["expires_on"] as? String).flatMap(Double.init) else {
                    throw AzureServiceError.configuration("Azure CLI 返回的令牌格式无法识别，请升级 Azure CLI")
                }
                self.cached = (token, Date(timeIntervalSince1970: expires))
                return token
            })
        }
    }

    /// GUI apps don't inherit the shell PATH, so probe the usual install locations.
    public static func locateCLI() -> URL? {
        let fm = FileManager.default
        let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        return (path + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"])
            .map { URL(fileURLWithPath: $0).appendingPathComponent("az") }
            .first { fm.isExecutableFile(atPath: $0.path) }
    }

    static func execute(_ az: URL, _ args: [String]) throws -> Data {
        #if os(macOS)
        let process = Process()
        process.executableURL = az
        process.arguments = args
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return data
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }
}

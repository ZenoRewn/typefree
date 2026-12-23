// Author: Zeno Ren
import Foundation

public protocol AzureTokenProviding: AnyObject {
    func token(completion: @escaping (Result<String, Error>) -> Void)
    /// The resource refused this token because it belongs to another tenant: do not reuse it.
    func discard(_ token: String)
    /// The Azure subscription whose login produced this token, when the provider knows it.
    func subscription(of token: String) -> String?
}

public extension AzureTokenProviding {
    func discard(_ token: String) {}
    func subscription(of token: String) -> String? { nil }
}

/// Which `az` login to take a token from. Both nil means whatever `az` currently points at.
public struct AzureCLILogin: Hashable {
    public let tenant: String?
    public let subscription: String?
    public init(tenant: String? = nil, subscription: String? = nil) { self.tenant = tenant; self.subscription = subscription }
}

/// How a request proves identity: a resource key, or a Microsoft Entra ID bearer token.
enum AzureAuth {
    struct Bearer {
        let provider: AzureTokenProviding
        let identity: String
        /// Asked once when the first login fails or belongs to another tenant than the resource.
        var alternative: AzureTokenProviding?
        /// Receives the subscription of a login the resource accepted.
        var remember: ((String) -> Void)?
    }
    typealias Reply = (Result<AzureHTTPResponse, Error>) -> Void

    case apiKey(String)
    case bearer(Bearer)

    static let scope = "https://cognitiveservices.azure.com/.default"
    static let subscriptionKey = "azure_cli_subscription"

    /// Stable, non-secret identity of the credential, used to scope cached connection checks.
    var fingerprint: String {
        switch self {
        case .apiKey(let key): return key
        case .bearer(let bearer): return "entra:" + bearer.identity
        }
    }

    static func resolve(_ config: VoicePolishConfig, keyName: String, label: String, env: String) throws -> AzureAuth {
        func setting(_ key: String) -> String {
            config.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        switch config.string(forKey: "azure_auth_mode") ?? "api_key" {
        case "azure_cli":
            return .bearer(cliLogin(config, tenant: setting("azure_tenant_id"), subscription: setting(subscriptionKey)))
        case "entra_device":
            let tenant = setting("azure_tenant_id"), client = setting("azure_client_id")
            guard !tenant.isEmpty, !client.isEmpty else {
                throw AzureServiceError.configuration("请填写租户 ID 和 App Registration 的 Client ID")
            }
            return .bearer(Bearer(provider: AzureConfiguration.deviceCodeProvider(config), identity: tenant + "/" + client))
        case "api_key":
            return .apiKey(try AzureConfiguration.required(config, keyName, label, env: env))
        default:
            throw AzureServiceError.configuration("Azure 认证方式无效")
        }
    }

    /// `az` points at whichever tenant the user last worked in, while the resource stays where it is.
    /// The login the resource accepted is therefore remembered and used regardless of later switches.
    private static func cliLogin(_ config: VoicePolishConfig, tenant: String, subscription: String) -> Bearer {
        if !tenant.isEmpty {
            return Bearer(provider: AzureConfiguration.tokenProvider(AzureCLILogin(tenant: tenant)), identity: tenant)
        }
        let current = AzureConfiguration.tokenProvider(AzureCLILogin())
        let remember: (String) -> Void = { accepted in
            guard !accepted.isEmpty, accepted != config.string(forKey: subscriptionKey) else { return }
            config.save(value: accepted, forKey: subscriptionKey)
        }
        guard !subscription.isEmpty else { return Bearer(provider: current, identity: "", alternative: current, remember: remember) }
        return Bearer(provider: AzureConfiguration.tokenProvider(AzureCLILogin(subscription: subscription)),
                      identity: "subscription/" + subscription, alternative: current, remember: remember)
    }

    /// Attaches credentials, then sends. Cancelling before the token arrives sends nothing.
    func send(_ request: URLRequest, keyHeader: String, using send: @escaping (URLRequest, @escaping Reply) -> AIRequestCancelling,
              completion: @escaping Reply) -> AIRequestCancelling {
        switch self {
        case .apiKey(let key):
            var request = request
            request.setValue(key, forHTTPHeaderField: keyHeader)
            return send(request, completion)
        case .bearer(let bearer):
            let call = AzureAuthorizedCall(completion: completion)
            func attempt(_ provider: AzureTokenProviding, after previous: (token: String?, error: Error)?) {
                provider.token { result in
                    let token: String
                    switch result {
                    case .success(let value): token = value
                    case .failure(let error):
                        if previous == nil, let other = bearer.alternative, other !== provider { attempt(other, after: (nil, error)) }
                        else { call.finish(.failure(previous?.error ?? error)) }
                        return
                    }
                    // The same login again would only upload the recording a second time.
                    if let previous, previous.token == token { call.finish(.failure(previous.error)); return }
                    var request = request
                    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    call.start {
                        send(request) { result in
                            switch result {
                            case .success:
                                if let subscription = provider.subscription(of: token) { bearer.remember?(subscription) }
                            case .failure(let error):
                                guard case AzureServiceError.tenantMismatch = error else { break }
                                provider.discard(token)
                                if previous == nil, let other = bearer.alternative {
                                    call.detach()
                                    attempt(other, after: (token, error)); return
                                }
                            }
                            call.finish(result)
                        }
                    }
                }
            }
            attempt(bearer.provider, after: nil)
            return call
        }
    }
}

/// Completes once, whichever step (token, request, second login) is current when it ends or is cancelled.
private final class AzureAuthorizedCall: AIRequestCancelling, @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var cancelled = false
    private var inner: AIRequestCancelling?
    private let completion: AzureAuth.Reply
    init(completion: @escaping AzureAuth.Reply) { self.completion = completion }

    func start(_ make: () -> AIRequestCancelling) {
        lock.lock()
        guard !finished, !cancelled else { lock.unlock(); finish(.failure(URLError(.cancelled))); return }
        inner = make()
        lock.unlock()
    }
    func detach() { lock.lock(); inner = nil; lock.unlock() }
    func finish(_ result: Result<AzureHTTPResponse, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true; inner = nil
        lock.unlock()
        completion(result)
    }
    func cancel() {
        lock.lock()
        cancelled = true
        let current = inner
        lock.unlock()
        if let current { current.cancel() } else { finish(.failure(URLError(.cancelled))) }
    }
}

/// Reuses the user's existing `az login` session. Tokens are cached in memory only
/// and refreshed five minutes before expiry; nothing is written to disk by this app.
public final class AzureCLITokenProvider: AzureTokenProviding, @unchecked Sendable {
    private static let lock = NSLock()
    private static var instances: [AzureCLILogin: AzureCLITokenProvider] = [:]
    public static func shared(_ login: AzureCLILogin) -> AzureTokenProviding {
        lock.lock(); defer { lock.unlock() }
        if let existing = instances[login] { return existing }
        let created = AzureCLITokenProvider(login: login)
        instances[login] = created
        return created
    }

    private let login: AzureCLILogin
    private let locate: () -> URL?
    private let run: (URL, [String]) throws -> Data
    private let now: () -> Date
    private let queue = DispatchQueue(label: "typefree.azure-cli-token")
    /// Guards `cached` separately: `queue` can be busy for seconds while `az` runs.
    private let cacheLock = NSLock()
    private var cached: (token: String, expires: Date, subscription: String?)?

    init(login: AzureCLILogin, locate: @escaping () -> URL? = AzureCLITokenProvider.locateCLI,
         run: @escaping (URL, [String]) throws -> Data = AzureCLITokenProvider.execute, now: @escaping () -> Date = Date.init) {
        self.login = login; self.locate = locate; self.run = run; self.now = now
    }

    public func token(completion: @escaping (Result<String, Error>) -> Void) {
        // Serial queue: concurrent callers share one `az` invocation instead of racing.
        queue.async {
            if let cached = self.cacheLock.withLock({ self.cached }), cached.expires.timeIntervalSince(self.now()) > 300 {
                completion(.success(cached.token)); return
            }
            completion(Result {
                guard let az = self.locate() else {
                    throw AzureServiceError.configuration("未找到 Azure CLI，请先安装（brew install azure-cli）并执行 az login")
                }
                var args = ["account", "get-access-token", "--scope", AzureAuth.scope, "--output", "json"]
                // `az` accepts only one of the two. A subscription also selects the account that owns it.
                if let tenant = self.login.tenant { args += ["--tenant", tenant] }
                else if let subscription = self.login.subscription { args += ["--subscription", subscription] }
                let data: Data
                do { data = try self.run(az, args) } catch {
                    throw AzureServiceError.configuration("无法获取 Entra ID 令牌，请在终端执行 az login\(self.login.tenant.map { " --tenant \($0)" } ?? "") 后重试")
                }
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let token = json["accessToken"] as? String, !token.isEmpty,
                      let expires = (json["expires_on"] as? NSNumber)?.doubleValue ?? (json["expires_on"] as? String).flatMap(Double.init) else {
                    throw AzureServiceError.configuration("Azure CLI 返回的令牌格式无法识别，请升级 Azure CLI")
                }
                let subscription = json["subscription"] as? String
                self.cacheLock.withLock { self.cached = (token, Date(timeIntervalSince1970: expires), subscription) }
                return token
            })
        }
    }

    public func discard(_ token: String) {
        cacheLock.withLock { if cached?.token == token { cached = nil } }
    }

    public func subscription(of token: String) -> String? {
        cacheLock.withLock { cached?.token == token ? cached?.subscription : nil }
    }

    /// GUI apps don't inherit the shell PATH, so probe the usual install locations.
    public static func locateCLI() -> URL? {
        let fm = FileManager.default
        let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        return (path + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"])
            .map { URL(fileURLWithPath: $0).appendingPathComponent("az") }
            .first { fm.isExecutableFile(atPath: $0.path) }
    }

    static func execute(_ az: URL, _ args: [String]) throws -> Data { try execute(az, args, timeout: 20) }

    /// A hung `az` (dead proxy, stuck login helper) must fail, not block every later request.
    static func execute(_ az: URL, _ args: [String], timeout: TimeInterval) throws -> Data {
        #if os(macOS)
        let process = Process()
        process.executableURL = az
        process.arguments = args
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer { watchdog.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return data
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }
}

/// One signed-in account and tenant from `az account list`, offered as a login for Typcho's Azure resource.
public struct AzureCLIAccount: Equatable {
    public let subscription: String
    public let title: String
    public let isCurrent: Bool

    /// Reads the local `az` profile only; no token is requested. Blocking: call off the main thread.
    public static func list(selected: String?) -> [AzureCLIAccount] {
        guard let az = AzureCLITokenProvider.locateCLI(),
              let data = try? AzureCLITokenProvider.execute(az, ["account", "list", "--output", "json"]) else { return [] }
        return parse(data, selected: selected)
    }

    static func parse(_ data: Data, selected: String?) -> [AzureCLIAccount] {
        guard let entries = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        var order: [String] = []
        var groups: [String: (rank: Int, account: AzureCLIAccount)] = [:]
        var details: [String: String] = [:]
        for entry in entries {
            guard let id = entry["id"] as? String, let tenant = entry["tenantId"] as? String,
                  (entry["state"] as? String ?? "Enabled") == "Enabled" else { continue }
            let user = (entry["user"] as? [String: Any])?["name"] as? String ?? ""
            let name = [entry["tenantDisplayName"], entry["tenantDefaultDomain"]].lazy
                .compactMap { $0 as? String }.first { !$0.isEmpty } ?? tenant
            let current = entry["isDefault"] as? Bool ?? false
            let rank = id == selected ? 2 : current ? 1 : 0
            let key = user + "|" + tenant
            let known = groups[key]
            if known == nil { order.append(key) }
            details[key] = (entry["tenantDefaultDomain"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? String(tenant.prefix(8))
            let best = known.map { rank > $0.rank } ?? true
            groups[key] = (max(rank, known?.rank ?? 0), AzureCLIAccount(
                subscription: best ? id : known!.account.subscription,
                title: [name, user].filter { !$0.isEmpty }.joined(separator: " · "),
                isCurrent: current || known?.account.isCurrent == true))
        }
        // Many tenants keep the stock name ("Default Directory"), so tell namesakes apart.
        let uses = Dictionary(grouping: order) { groups[$0]!.account.title }.mapValues(\.count)
        return order.map { key -> AzureCLIAccount in
            let account = groups[key]!.account
            guard uses[account.title]! > 1 else { return account }
            return AzureCLIAccount(subscription: account.subscription, title: account.title + " · " + details[key]!, isCurrent: account.isCurrent)
        }.sorted {
            $0.isCurrent != $1.isCurrent ? $0.isCurrent : $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }
}

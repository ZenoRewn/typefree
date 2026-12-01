// Author: Zeno Ren
import Foundation

public struct EntraDeviceCode {
    public let userCode: String
    public let verificationURL: URL
    public let expiresIn: TimeInterval
}

/// Microsoft Entra ID sign-in for a public-client App Registration via the OAuth 2.0
/// device authorization grant. The refresh token lives only in the Keychain; access
/// tokens stay in memory and are refreshed five minutes before expiry.
public final class EntraDeviceCodeTokenProvider: AzureTokenProviding, @unchecked Sendable {
    static let refreshKey = "azure_entra_refresh_token"
    static let scope = AzureAuth.scope + " offline_access"

    private static let lock = NSLock()
    private static var instances: [String: EntraDeviceCodeTokenProvider] = [:]
    public static func shared(config: VoicePolishConfig) -> EntraDeviceCodeTokenProvider {
        lock.lock(); defer { lock.unlock() }
        let key = [config.configDirectoryURL.path, config.string(forKey: "azure_tenant_id") ?? "",
                   config.string(forKey: "azure_client_id") ?? ""].joined(separator: "|")
        if let existing = instances[key] { return existing }
        let created = EntraDeviceCodeTokenProvider(config: config)
        instances[key] = created
        return created
    }

    private let config: VoicePolishConfig
    private let session: URLSession
    private let now: () -> Date
    private let pollInterval: (TimeInterval) -> TimeInterval
    private let queue = DispatchQueue(label: "typefree.entra-device-code")
    private var cached: (token: String, expires: Date)?

    init(config: VoicePolishConfig, session: URLSession = .shared, now: @escaping () -> Date = Date.init,
         pollInterval: @escaping (TimeInterval) -> TimeInterval = { $0 }) {
        self.config = config; self.session = session; self.now = now; self.pollInterval = pollInterval
    }

    public var isSignedIn: Bool { config.string(forKey: Self.refreshKey)?.isEmpty == false }

    public func token(completion: @escaping (Result<String, Error>) -> Void) {
        queue.async {
            if let cached = self.cached, cached.expires.timeIntervalSince(self.now()) > 300 {
                completion(.success(cached.token)); return
            }
            guard let refresh = self.config.string(forKey: Self.refreshKey), !refresh.isEmpty else {
                completion(.failure(AzureServiceError.configuration("尚未登录 Microsoft Entra ID，请在「模型 → Azure 连接」点击登录"))); return
            }
            // Serial queue blocks until refreshed so concurrent callers share one refresh.
            let done = DispatchSemaphore(value: 0)
            self.post("token", ["grant_type": "refresh_token", "refresh_token": refresh, "scope": Self.scope]) { result in
                switch result {
                case .success(let json): completion(Result { try self.accept(json) })
                case .failure(OAuthError.server("invalid_grant")), .failure(OAuthError.server("interaction_required")):
                    _ = self.config.saveSecret("", forKey: Self.refreshKey)
                    completion(.failure(AzureServiceError.configuration("Entra ID 登录已失效，请重新登录")))
                case .failure(let error): completion(.failure(Self.describe(error)))
                }
                done.signal()
            }
            done.wait()
        }
    }

    /// Starts device-code sign-in. `onCode` shows the code to the user; completion fires once approved or failed.
    public func signIn(onCode: @escaping (EntraDeviceCode) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        post("devicecode", ["scope": Self.scope]) { result in
            switch result {
            case .failure(let error): completion(.failure(Self.describe(error)))
            case .success(let json):
                guard let device = json["device_code"] as? String, let user = json["user_code"] as? String,
                      let raw = json["verification_uri"] as? String, let url = URL(string: raw), url.scheme == "https" else {
                    completion(.failure(AzureServiceError.invalidResponse)); return
                }
                let lifetime = (json["expires_in"] as? NSNumber)?.doubleValue ?? 900
                onCode(EntraDeviceCode(userCode: user, verificationURL: url, expiresIn: lifetime))
                self.poll(device: device, interval: (json["interval"] as? NSNumber)?.doubleValue ?? 5,
                          deadline: self.now().addingTimeInterval(lifetime), completion: completion)
            }
        }
    }

    public func signOut() {
        queue.sync { cached = nil }
        _ = config.saveSecret("", forKey: Self.refreshKey)
    }

    private func poll(device: String, interval: TimeInterval, deadline: Date, completion: @escaping (Result<Void, Error>) -> Void) {
        guard now() < deadline else { completion(.failure(AzureServiceError.configuration("登录码已过期，请重新登录"))); return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + pollInterval(interval)) {
            self.post("token", ["grant_type": "urn:ietf:params:oauth:grant-type:device_code", "device_code": device]) { result in
                switch result {
                case .success(let json):
                    completion(Result { _ = try self.queue.sync { try self.accept(json) } })
                case .failure(OAuthError.server("authorization_pending")):
                    self.poll(device: device, interval: interval, deadline: deadline, completion: completion)
                case .failure(OAuthError.server("slow_down")):
                    self.poll(device: device, interval: interval + 5, deadline: deadline, completion: completion)
                case .failure(let error): completion(.failure(Self.describe(error)))
                }
            }
        }
    }

    /// Must run on `queue`.
    private func accept(_ json: [String: Any]) throws -> String {
        guard let token = json["access_token"] as? String, !token.isEmpty else { throw AzureServiceError.invalidResponse }
        let lifetime = (json["expires_in"] as? NSNumber)?.doubleValue ?? (json["expires_in"] as? String).flatMap(Double.init) ?? 3600
        if let refresh = json["refresh_token"] as? String, !refresh.isEmpty, !config.saveSecret(refresh, forKey: Self.refreshKey) {
            throw AzureServiceError.configuration("Entra ID 登录信息保存到钥匙串失败")
        }
        cached = (token, now().addingTimeInterval(lifetime))
        return token
    }

    private enum OAuthError: Error { case server(String) }

    private static func describe(_ error: Error) -> Error {
        guard case OAuthError.server(let code) = error else { return error }
        switch code {
        case "authorization_declined": return AzureServiceError.configuration("已在浏览器中拒绝登录")
        case "expired_token": return AzureServiceError.configuration("登录码已过期，请重新登录")
        case "invalid_client", "unauthorized_client":
            return AzureServiceError.configuration("App Registration 不可用：请确认 Client ID 正确，并在「身份验证」中开启「允许公共客户端流」")
        default: return AzureServiceError.configuration("Entra ID 登录失败（\(code)）")
        }
    }

    private func post(_ endpoint: String, _ fields: [String: String], completion: @escaping (Result<[String: Any], Error>) -> Void) {
        let tenant = config.string(forKey: "azure_tenant_id")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let client = config.string(forKey: "azure_client_id")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !tenant.isEmpty, !client.isEmpty,
              tenant.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) }),
              let url = URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/\(endpoint)") else {
            completion(.failure(AzureServiceError.configuration("请填写租户 ID 和 App Registration 的 Client ID"))); return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        request.httpBody = Data((fields.merging(["client_id": client]) { a, _ in a })
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").utf8)
        session.dataTask(with: request) { data, response, error in
            if let error { completion(.failure(error)); return }
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            if let code = json["error"] as? String { completion(.failure(OAuthError.server(code))); return }
            guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true else {
                completion(.failure(AzureServiceError.invalidResponse)); return
            }
            completion(.success(json))
        }.resume()
    }
}

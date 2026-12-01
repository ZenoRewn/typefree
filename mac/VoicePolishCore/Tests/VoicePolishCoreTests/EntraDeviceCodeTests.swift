// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class EntraDeviceCodeTests: XCTestCase {
    var directory: URL!
    var config: VoicePolishConfig!
    var session: URLSession!
    var now = Date(timeIntervalSince1970: 1_000)
    var forms: [[String: String]] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
        config.save(values: ["azure_auth_mode": "entra_device", "azure_tenant_id": "contoso", "azure_client_id": "app-123"])
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [AzureStubProtocol.self]
        session = URLSession(configuration: settings)
    }
    override func tearDownWithError() throws {
        session.invalidateAndCancel(); AzureStubProtocol.handler = nil
        try? FileManager.default.removeItem(at: directory)
    }
    private func form(_ r: URLRequest) -> [String: String] {
        var data = r.httpBody ?? Data()
        if data.isEmpty, let s = r.httpBodyStream {
            s.open(); var b = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&b, maxLength: b.count); if n <= 0 { break }; data.append(contentsOf: b.prefix(n)) }
            s.close()
        }
        var out: [String: String] = [:]
        for pair in String(decoding: data, as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? "" }
            out[kv[0]] = kv.count > 1 ? kv[1] : ""
        }
        return out
    }
    private func provider() -> EntraDeviceCodeTokenProvider {
        EntraDeviceCodeTokenProvider(config: config, session: session, now: { [unowned self] in self.now }, pollInterval: { _ in 0.01 })
    }
    private func token(_ p: EntraDeviceCodeTokenProvider) -> Result<String, Error> {
        let e = expectation(description: "t"); var r: Result<String, Error>!
        p.token { r = $0; e.fulfill() }; wait(for: [e], timeout: 4); return r
    }

    func testNotSignedInExplainsWithoutNetwork() {
        AzureStubProtocol.handler = { _ in XCTFail(); return .init() }
        guard case .failure(let error) = token(provider()) else { return XCTFail() }
        XCTAssertTrue(error.localizedDescription.contains("登录"))
    }

    func testDeviceCodeSignInPollsUntilApprovedAndStoresRefreshTokenInKeychainOnly() throws {
        var polls = 0
        AzureStubProtocol.handler = { r in
            let f = self.form(r); self.forms.append(f)
            XCTAssertEqual(f["client_id"], "app-123")
            if r.url!.path == "/contoso/oauth2/v2.0/devicecode" {
                XCTAssertEqual(f["scope"], "https://cognitiveservices.azure.com/.default offline_access")
                return .init(body: #"{"device_code":"dc","user_code":"ABCD-1234","verification_uri":"https://microsoft.com/devicelogin","expires_in":900,"interval":5}"#)
            }
            XCTAssertEqual(r.url!.path, "/contoso/oauth2/v2.0/token")
            XCTAssertEqual(f["device_code"], "dc")
            polls += 1
            if polls == 1 { return .init(status: 400, body: #"{"error":"authorization_pending"}"#) }
            return .init(body: #"{"access_token":"at1","refresh_token":"rt1","expires_in":3600}"#)
        }
        let p = provider()
        let shown = expectation(description: "code"), done = expectation(description: "done")
        p.signIn(onCode: { code in XCTAssertEqual(code.userCode, "ABCD-1234"); XCTAssertEqual(code.verificationURL.host, "microsoft.com"); shown.fulfill() }) {
            if case .failure(let e) = $0 { XCTFail("\(e)") }; done.fulfill()
        }
        wait(for: [shown, done], timeout: 4)
        XCTAssertEqual(polls, 2)
        XCTAssertEqual(config.string(forKey: "azure_entra_refresh_token"), "rt1")
        XCTAssertFalse(try String(contentsOf: config.configFileURL).contains("rt1"))
        AzureStubProtocol.handler = { _ in XCTFail("cached"); return .init() }
        XCTAssertEqual(try? token(p).get(), "at1")
    }

    func testExpiredAccessTokenRefreshesAndRotatesRefreshToken() {
        config.saveSecret("rt-old", forKey: "azure_entra_refresh_token")
        AzureStubProtocol.handler = { r in
            let f = self.form(r)
            XCTAssertEqual(f["grant_type"], "refresh_token"); XCTAssertEqual(f["refresh_token"], "rt-old")
            return .init(body: #"{"access_token":"at2","refresh_token":"rt-new","expires_in":3600}"#)
        }
        let p = provider()
        XCTAssertEqual(try? token(p).get(), "at2")
        XCTAssertEqual(config.string(forKey: "azure_entra_refresh_token"), "rt-new")
        now = now.addingTimeInterval(3400)
        AzureStubProtocol.handler = { _ in .init(body: #"{"access_token":"at3","expires_in":3600}"#) }
        XCTAssertEqual(try? token(p).get(), "at3")
        XCTAssertEqual(config.string(forKey: "azure_entra_refresh_token"), "rt-new")
    }

    func testRevokedRefreshTokenIsClearedAndAsksToSignInAgain() {
        config.saveSecret("rt-old", forKey: "azure_entra_refresh_token")
        AzureStubProtocol.handler = { _ in .init(status: 400, body: #"{"error":"invalid_grant"}"#) }
        guard case .failure(let error) = token(provider()) else { return XCTFail() }
        XCTAssertTrue(error.localizedDescription.contains("重新登录"))
        XCTAssertNil(config.string(forKey: "azure_entra_refresh_token"))
    }

    func testDeclinedOrExpiredDeviceCodeFails() {
        AzureStubProtocol.handler = { r in
            r.url!.path.hasSuffix("devicecode")
                ? .init(body: #"{"device_code":"dc","user_code":"X","verification_uri":"https://microsoft.com/devicelogin","expires_in":900,"interval":5}"#)
                : .init(status: 400, body: #"{"error":"authorization_declined"}"#)
        }
        let done = expectation(description: "d")
        provider().signIn(onCode: { _ in }) { if case .success = $0 { XCTFail() }; done.fulfill() }
        wait(for: [done], timeout: 4)
        XCTAssertNil(config.string(forKey: "azure_entra_refresh_token"))
    }

    func testMissingClientOrTenantAndSignOut() {
        config.save(value: "", forKey: "azure_client_id")
        XCTAssertThrowsError(try AzureAuth.resolve(config, keyName: "azure_openai_api_key", label: "k", env: "X"))
        config.save(values: ["azure_client_id": "app-123", "azure_tenant_id": ""])
        XCTAssertThrowsError(try AzureAuth.resolve(config, keyName: "azure_openai_api_key", label: "k", env: "X"))
        config.saveSecret("rt", forKey: "azure_entra_refresh_token")
        provider().signOut()
        XCTAssertNil(config.string(forKey: "azure_entra_refresh_token"))
    }
}

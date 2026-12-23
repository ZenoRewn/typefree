// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

/// The user works in several tenants and switches `az` between them. Typcho's Azure resource
/// stays in one tenant, so dictation must not depend on what `az` currently points at.
final class AzureCLILoginTests: XCTestCase {
    private static let mismatch = #"{"error":{"code":"Tenant provided in token does not match resource token","message":"Token tenant 11111111-2222-3333-4444-555555555555 does not match resource tenant."}}"#
    private static let ok = #"{"choices":[{"message":{"content":"ok"},"finish_reason":"stop"}]}"#

    private var directory: URL!
    private var config: VoicePolishConfig!
    private var session: URLSession!
    private var providers: [AzureCLILogin: FakeAzureTokenProvider] = [:]
    private var sent: [String] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
        config.save(values: ["azure_auth_mode": "azure_cli",
                             "azure_openai_endpoint": "https://example.openai.azure.com/", "azure_openai_deployment": "polisher",
                             "azure_speech_endpoint": "https://example.cognitiveservices.azure.com"])
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [AzureStubProtocol.self]
        session = URLSession(configuration: settings)
        AzureConfiguration.tokenProvider = { [unowned self] login in
            self.providers[login] ?? FakeAzureTokenProvider(.failure(AzureServiceError.configuration("unexpected login \(login)")))
        }
        // The resource only accepts the token "home".
        AzureStubProtocol.handler = { [unowned self] request in
            let token = request.value(forHTTPHeaderField: "Authorization") ?? ""
            self.sent.append(token)
            return token == "Bearer home" ? .init(body: Self.ok) : .init(status: 400, body: Self.mismatch)
        }
    }

    override func tearDownWithError() throws {
        AzureConfiguration.tokenProvider = AzureCLITokenProvider.shared
        session.invalidateAndCancel()
        AzureStubProtocol.handler = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func polish() -> Result<TextGenerationResult, Error> {
        let done = expectation(description: "polish")
        var value: Result<TextGenerationResult, Error>!
        AzureTextGenerator(config: config, session: session)
            .generate(task: .polish, messages: [["role": "user", "content": "hi"]]) { value = $0; done.fulfill() }
        wait(for: [done], timeout: 4)
        return value
    }

    func testFirstAcceptedLoginIsRemembered() {
        providers[AzureCLILogin()] = FakeAzureTokenProvider(.success("home"), subscription: "sub-home")
        XCTAssertEqual(try? polish().get().text, "ok")
        XCTAssertEqual(config.string(forKey: "azure_cli_subscription"), "sub-home")
    }

    func testRememberedLoginKeepsWorkingAfterAzSwitchesTenant() {
        config.save(value: "sub-home", forKey: "azure_cli_subscription")
        providers[AzureCLILogin(subscription: "sub-home")] = FakeAzureTokenProvider(.success("home"), subscription: "sub-home")
        let current = FakeAzureTokenProvider(.success("elsewhere"), subscription: "sub-other")
        providers[AzureCLILogin()] = current
        XCTAssertEqual(try? polish().get().text, "ok")
        XCTAssertEqual(current.calls, 0)
        XCTAssertEqual(sent, ["Bearer home"])
    }

    func testSwitchingAzBackRecoversWithoutRestartingTheApp() {
        let current = FakeAzureTokenProvider(.success("elsewhere"), subscription: "sub-home")
        current.afterDiscard = .success("home")
        providers[AzureCLILogin()] = current
        XCTAssertEqual(try? polish().get().text, "ok")
        XCTAssertEqual(sent, ["Bearer elsewhere", "Bearer home"])
    }

    func testOutdatedRememberedLoginFallsBackToCurrentLoginAndIsReplaced() {
        config.save(value: "sub-old", forKey: "azure_cli_subscription")
        providers[AzureCLILogin(subscription: "sub-old")] = FakeAzureTokenProvider(.success("elsewhere"), subscription: "sub-old")
        providers[AzureCLILogin()] = FakeAzureTokenProvider(.success("home"), subscription: "sub-home")
        XCTAssertEqual(try? polish().get().text, "ok")
        XCTAssertEqual(config.string(forKey: "azure_cli_subscription"), "sub-home")
    }

    func testSignedOutRememberedLoginFallsBackToCurrentLogin() {
        config.save(value: "sub-old", forKey: "azure_cli_subscription")
        providers[AzureCLILogin(subscription: "sub-old")] = FakeAzureTokenProvider(.failure(AzureServiceError.configuration("signed out")))
        providers[AzureCLILogin()] = FakeAzureTokenProvider(.success("home"), subscription: "sub-home")
        XCTAssertEqual(try? polish().get().text, "ok")
        XCTAssertEqual(sent, ["Bearer home"])
    }

    func testMismatchIsExplainedOnceWithoutTenantIDsAndKeepsTheRememberedLogin() {
        config.save(value: "sub-old", forKey: "azure_cli_subscription")
        providers[AzureCLILogin(subscription: "sub-old")] = FakeAzureTokenProvider(.success("elsewhere"), subscription: "sub-old")
        providers[AzureCLILogin()] = FakeAzureTokenProvider(.success("third"), subscription: "sub-third")
        guard case .failure(let error) = polish() else { return XCTFail("must fail") }
        XCTAssertTrue(error.localizedDescription.contains("租户"), error.localizedDescription)
        XCTAssertFalse(error.localizedDescription.contains("11111111"))
        XCTAssertEqual(sent.count, 2, "one alternative login, never a sweep over all tenants")
        XCTAssertEqual(config.string(forKey: "azure_cli_subscription"), "sub-old")
        XCTAssertNil(AzureASRFailoverSession.failoverReason(error), "the backup model uses the same login")
    }

    func testExplicitTenantIsNeitherReplacedNorRemembered() {
        config.save(value: "contoso", forKey: "azure_tenant_id")
        providers[AzureCLILogin(tenant: "contoso")] = FakeAzureTokenProvider(.success("home"), subscription: "sub-home")
        XCTAssertEqual(try? polish().get().text, "ok")
        XCTAssertNil(config.string(forKey: "azure_cli_subscription"))
    }

    func testSpeechRequestsRecoverTheSameWay() {
        AzureStubProtocol.handler = { request in
            request.value(forHTTPHeaderField: "Authorization") == "Bearer home"
                ? .init(body: #"{"combinedPhrases":[{"text":"ok"}]}"#) : .init(status: 400, body: Self.mismatch)
        }
        let current = FakeAzureTokenProvider(.success("elsewhere"), subscription: "sub-home")
        current.afterDiscard = .success("home")
        providers[AzureCLILogin()] = current
        let done = expectation(description: "asr")
        AzureFileTranscriber(kind: .mai, config: config, session: session).transcribe(samples: [0.1]) {
            XCTAssertEqual(try? $0.get().text, "ok"); done.fulfill()
        }
        wait(for: [done], timeout: 4)
        XCTAssertEqual(config.string(forKey: "azure_cli_subscription"), "sub-home")
    }

    func testProviderAsksForTheRememberedSubscriptionAndDropsRejectedTokens() throws {
        var runs: [[String]] = []
        let provider = AzureCLITokenProvider(login: AzureCLILogin(subscription: "sub-home"), locate: { URL(fileURLWithPath: "/usr/bin/az") },
            run: { _, args in runs.append(args); return Data(#"{"accessToken":"t\#(runs.count)","expires_on":4600,"subscription":"sub-home"}"#.utf8) },
            now: { Date(timeIntervalSince1970: 1_000) })
        func token() throws -> String {
            let done = expectation(description: "token")
            var value: Result<String, Error>!
            provider.token { value = $0; done.fulfill() }
            wait(for: [done], timeout: 4)
            return try value.get()
        }
        XCTAssertEqual(try token(), "t1")
        XCTAssertEqual(Array(runs[0].suffix(2)), ["--subscription", "sub-home"])
        XCTAssertEqual(provider.subscription(of: "t1"), "sub-home")
        XCTAssertNil(provider.subscription(of: "other"))
        provider.discard("other")
        XCTAssertEqual(try token(), "t1")
        provider.discard("t1")
        XCTAssertEqual(try token(), "t2")
    }

    func testAccountListOffersOneEntryPerUserAndTenant() {
        let json = #"""
        [{"id":"s1","tenantId":"t1","tenantDisplayName":"Contoso","name":"Dev","state":"Enabled","isDefault":false,"user":{"name":"a@x"}},
         {"id":"s2","tenantId":"t1","tenantDisplayName":"Contoso","name":"Prod","state":"Enabled","isDefault":false,"user":{"name":"a@x"}},
         {"id":"s3","tenantId":"t2","tenantDefaultDomain":"fabrikam.com","name":"Main","state":"Enabled","isDefault":true,"user":{"name":"a@x"}},
         {"id":"s4","tenantId":"t3","name":"Old","state":"Disabled","isDefault":false,"user":{"name":"a@x"}},
         {"id":"s5","tenantId":"t1","tenantDisplayName":"Contoso","name":"Dev","state":"Enabled","isDefault":false,"user":{"name":"b@x"}}]
        """#
        let accounts = AzureCLIAccount.parse(Data(json.utf8), selected: "s2")
        XCTAssertEqual(accounts.map(\.subscription), ["s3", "s2", "s5"])
        XCTAssertEqual(accounts.map(\.title), ["fabrikam.com · a@x", "Contoso · a@x", "Contoso · b@x"])
        XCTAssertEqual(accounts.map(\.isCurrent), [true, false, false])
    }

    func testAccountsWithTheSameTenantNameStayDistinguishable() {
        let json = #"""
        [{"id":"s1","tenantId":"aaaaaaaa-1","tenantDisplayName":"Default Directory","tenantDefaultDomain":"one.com","state":"Enabled","user":{"name":"a@x"}},
         {"id":"s2","tenantId":"bbbbbbbb-2","tenantDisplayName":"Default Directory","state":"Enabled","user":{"name":"a@x"}}]
        """#
        XCTAssertEqual(AzureCLIAccount.parse(Data(json.utf8), selected: nil).map(\.title),
                       ["Default Directory · a@x · bbbbbbbb", "Default Directory · a@x · one.com"])
    }

    func testChoosingAnotherLoginVoidsEarlierAndRunningProbes() {
        let store = ConnectionCheckStore()
        store.complete(store.begin(scope: "asr", fingerprint: "f"), currentFingerprint: "f", succeeded: true)
        let running = store.begin(scope: "polish", fingerprint: "f")
        store.reset()
        XCTAssertNil(store.record(for: "asr", fingerprint: "f"))
        XCTAssertFalse(store.complete(running, currentFingerprint: "f", succeeded: true))
    }
}

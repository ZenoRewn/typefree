// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class AzureEnvironmentSetupTests: XCTestCase {
    private var directory: URL!
    private var config: VoicePolishConfig!
    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
    }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }
    private var environment: [String: String] {
        ["AZURE_OPENAI_ENDPOINT": "https://example.cognitiveservices.azure.com",
         "AZURE_OPENAI_API_KEY": "text-secret", "AZURE_OPENAI_DEPLOYMENT_NAME": "my-mini",
         "AZURE_SPEECH_KEY": "speech-secret", "AZURE_SPEECH_REGION": "eastus",
         "TYPEFREE_AZURE_MODEL_FAMILY": "reasoning"]
    }
    func testExplicitImportUsesSecretStoreAndPreservesUnrelatedConfiguration() throws {
        config.save(value: "oneWeek", forKey: "history_retention")
        try AzureEnvironmentSetup.apply(environment, to: config)
        XCTAssertEqual(config.string(forKey: "polish_provider"), "azure_openai")
        XCTAssertEqual(config.string(forKey: "bigasr_version"), "azure_speech")
        XCTAssertEqual(config.string(forKey: "azure_openai_deployment"), "my-mini")
        XCTAssertEqual(config.string(forKey: "azure_speech_endpoint"), "https://eastus.api.cognitive.microsoft.com")
        XCTAssertEqual(config.string(forKey: "history_retention"), "oneWeek")
        XCTAssertEqual(config.string(forKey: "azure_openai_api_key"), "text-secret")
        let json = try String(contentsOf: config.configFileURL)
        XCTAssertFalse(json.contains("text-secret")); XCTAssertFalse(json.contains("speech-secret"))
    }
    func testMissingEnvironmentDoesNotChangeExistingSelectionOrKey() {
        config.save(value: "qwen", forKey: "polish_provider")
        config.saveSecret("existing", forKey: "azure_openai_api_key")
        var env = environment; env.removeValue(forKey: "AZURE_OPENAI_API_KEY")
        XCTAssertThrowsError(try AzureEnvironmentSetup.apply(env, to: config))
        XCTAssertEqual(config.string(forKey: "polish_provider"), "qwen")
        XCTAssertEqual(config.string(forKey: "azure_openai_api_key"), "existing")
    }
    func testGPTASRRequiresActualTranscriptionDeployment() {
        var env = environment; env["TYPEFREE_AZURE_ASR"] = "azure_openai"
        XCTAssertThrowsError(try AzureEnvironmentSetup.apply(env, to: config))
        env["AZURE_OPENAI_TRANSCRIPTION_DEPLOYMENT"] = "my-transcriber"
        XCTAssertNoThrow(try AzureEnvironmentSetup.apply(env, to: config))
        XCTAssertEqual(config.string(forKey: "bigasr_version"), "azure_openai")
    }
    func testEntraModeNeedsNoKeysAndRejectsRegionalSpeechEndpoint() throws {
        var env = environment
        env["TYPEFREE_AZURE_AUTH"] = "azure_cli"; env["AZURE_TENANT_ID"] = "contoso"
        env.removeValue(forKey: "AZURE_OPENAI_API_KEY"); env.removeValue(forKey: "AZURE_SPEECH_KEY")
        XCTAssertThrowsError(try AzureEnvironmentSetup.apply(env, to: config))
        XCTAssertNil(config.string(forKey: "azure_auth_mode"))
        env.removeValue(forKey: "AZURE_SPEECH_REGION")
        env["AZURE_SPEECH_ENDPOINT"] = "https://my-speech.cognitiveservices.azure.com"
        try AzureEnvironmentSetup.apply(env, to: config)
        XCTAssertEqual(config.string(forKey: "azure_auth_mode"), "azure_cli")
        XCTAssertEqual(config.string(forKey: "azure_tenant_id"), "contoso")
        XCTAssertNil(config.string(forKey: "azure_openai_api_key"))
    }
}

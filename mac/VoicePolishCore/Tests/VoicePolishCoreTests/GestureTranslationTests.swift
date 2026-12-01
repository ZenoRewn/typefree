// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class GestureTranslationTests: XCTestCase {
    func testExplicitGestureLanguageWinsWithoutChangingGlobalPreference() {
        let en = OutputLanguage.builtin.first { $0.id == "en" }!
        let ja = OutputLanguage.builtin.first { $0.id == "ja" }!
        let command = OutputLanguageCommand.detect(in: "明天上午开会，用日文")
        let plan = VoicePolishPipeline.resolveOutputLanguage(rawText: "明天上午开会，用日文", command: command,
                                                             defaultLanguage: ja, languageOverride: en)
        XCTAssertEqual(plan?.target.id, "en")
        XCTAssertEqual(plan?.text, "明天上午开会")
        XCTAssertNil(VoicePolishPipeline.resolveOutputLanguage(rawText: "原文", command: nil, defaultLanguage: nil))
    }

    func testShortTranscriptionUsesTranslationInsteadOfShortTextBypass() throws {
        try runTranslation(response: "Tomorrow", enabled: true) { text, warnings, calls in
            XCTAssertEqual(text, "Tomorrow")
            XCTAssertTrue(warnings.isEmpty)
            XCTAssertEqual(calls, 1)
        }
    }

    func testBatchRecognitionCarriesExplicitLanguageToTranslation() throws {
        try runTranslation(response: "Tomorrow", enabled: true, batch: true) { text, warnings, calls in
            XCTAssertEqual(text, "Tomorrow")
            XCTAssertTrue(warnings.isEmpty)
            XCTAssertEqual(calls, 2)
        }
    }

    func testTranslationServiceFailurePreservesSourceAndWarns() throws {
        try runTranslation(response: "", enabled: true, status: 403) { text, warnings, calls in
            XCTAssertEqual(text, "明天")
            XCTAssertEqual(warnings.count, 1)
            XCTAssertEqual(calls, 1)
        }
    }

    func testEmptyTranslationPreservesSourceAndWarns() throws {
        try runTranslation(response: "", enabled: true) { text, warnings, calls in
            XCTAssertEqual(text, "明天")
            XCTAssertEqual(warnings.count, 1)
            XCTAssertEqual(calls, 1)
        }
    }

    func testDisabledTextServicePreservesSourceAndWarnsWithoutNetworkCall() throws {
        try runTranslation(response: "unused", enabled: false) { text, warnings, calls in
            XCTAssertEqual(text, "明天")
            XCTAssertEqual(warnings.count, 1)
            XCTAssertEqual(calls, 0)
        }
    }

    private func runTranslation(response: String, enabled: Bool, batch: Bool = false, status: Int = 200,
                                verify: (String?, [String], Int) -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = VoicePolishConfig(configDir: folder, secrets: InMemorySecretStore())
        config.save(values: ["polish_provider": enabled ? "azure_openai" : "none",
                             "azure_openai_endpoint": "https://example.openai.azure.com",
                             "azure_openai_api_key": "fixture-key", "azure_openai_deployment": "fixture-text",
                             "bigasr_version": "azure_openai", "azure_openai_transcription_deployment": "fixture-asr"])
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [AzureStubProtocol.self]
        let session = URLSession(configuration: settings)
        defer { session.invalidateAndCancel(); AzureStubProtocol.handler = nil }
        var calls = 0
        AzureStubProtocol.handler = { request in
            calls += 1
            if request.url?.path.hasSuffix("/audio/transcriptions") == true {
                return .init(body: #"{"text":"明天"}"#)
            }
            return .init(status: status, body: "{\"choices\":[{\"message\":{\"content\":\"\(response)\"},\"finish_reason\":\"stop\"}]}")
        }
        let pipeline = VoicePolishPipeline(aiPolisher: AIPolisher(config: config, session: session),
                                           cloudTranscriber: CloudASRTranscriber(config: config, session: session),
                                           historyEnabled: false)
        let done = expectation(description: "translated short input")
        var output: String?
        var warnings: [String] = []
        pipeline.onPolishFailed = { warnings.append($0) }
        pipeline.onStateChange = {
            if case .done(let text) = $0 { output = text; done.fulfill() }
        }
        let language = OutputLanguage.builtin.first { $0.id == "en" }
        if batch {
            pipeline.process(samples: [Float](repeating: 0.1, count: 16_000), mode: .cloudOnly, languageOverride: language)
        } else {
            pipeline.processTranscribedText("明天", samples: [], mode: .cloudOnly, languageOverride: language)
        }
        wait(for: [done], timeout: 3)
        verify(output, warnings, calls)
    }
}

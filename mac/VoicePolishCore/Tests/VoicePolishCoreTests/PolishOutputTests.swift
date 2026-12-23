// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class PolishOutputTests: XCTestCase {
    func testTruncatedNonAzurePolishIsAFailureSoRawTextIsKept() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
        config.save(values: ["polish_provider": "zhipu", "zhipu_api_key": "test"])
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [AzureStubProtocol.self]
        AzureStubProtocol.handler = { _ in
            .init(body: #"{"choices":[{"message":{"content":"只有前半段"},"finish_reason":"length"}]}"#)
        }
        defer { AzureStubProtocol.handler = nil }
        let done = expectation(description: "truncated")
        let polisher = AIPolisher(config: config, session: URLSession(configuration: settings))
        polisher.polishCloudASROutput(text: "很长的口述") { result in
            guard case .failure(let error) = result else { XCTFail("截断结果不能当作完整成稿"); return done.fulfill() }
            XCTAssertTrue(error.localizedDescription.contains("截断"))
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
    }

    func testLongDictationGetsEnoughOutputBudget() {
        XCTAssertEqual(AIPolisher.maxOutputTokens(textCount: 100), 2000)
        XCTAssertEqual(AIPolisher.maxOutputTokens(textCount: 1500), 3000)
        XCTAssertEqual(AIPolisher.maxOutputTokens(textCount: 100_000), 4096)
    }

    func testPolishPromptKeepsOnlyTheFinalVersionOfSelfCorrections() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
        config.save(values: ["polish_provider": "azure_openai"])
        final class Capture: TextGenerating {
            var system = ""
            func generate(task: TextGenerationTask, messages: [[String: String]], onPartial: ((String) -> Void)?,
                          completion: @escaping (Result<TextGenerationResult, Error>) -> Void) -> AIRequestCancelling? {
                system = messages.first?["content"] ?? ""
                completion(.success(TextGenerationResult(text: "ok"))); return nil
            }
        }
        let capture = Capture()
        AIPolisher(config: config, azureGenerator: capture).polishCloudASROutput(text: "周二，不对，周三") { _ in }
        XCTAssertTrue(capture.system.contains("改口"))
        XCTAssertTrue(capture.system.contains("只保留最后"))
    }

    func testHistoryTimestampIsGregorianRegardlessOfUserLocale() {
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        XCTAssertEqual(AIPolisher.historyTimestamp(date, timeZone: TimeZone(secondsFromGMT: 0)!), "2026-09-21 14:13:20")
    }
}

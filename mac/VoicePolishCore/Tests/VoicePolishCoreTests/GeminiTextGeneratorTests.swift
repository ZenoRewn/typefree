// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class GeminiTextGeneratorTests: XCTestCase {
    private var directory: URL!
    private var config: VoicePolishConfig!
    private var session: URLSession!
    private let reply = #"{"choices":[{"message":{"content":"整理好了"},"finish_reason":"stop"}],"usage":{"prompt_tokens":9,"completion_tokens":4}}"#

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
        config.save(values: ["polish_provider": "gemini", "gemini_api_key": "gemini-secret"])
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [AzureStubProtocol.self]
        session = URLSession(configuration: settings)
    }
    override func tearDownWithError() throws {
        session.invalidateAndCancel(); AzureStubProtocol.handler = nil
        try? FileManager.default.removeItem(at: directory)
    }
    private func json(_ request: URLRequest) throws -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(contentsOf: buffer.prefix(count)) }
        }
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
    private func polish(check: @escaping (Result<String, Error>, TokenUsage) -> Void) {
        let done = expectation(description: "gemini")
        var usage = TokenUsage()
        AIPolisher(config: config, session: session).polishCloudASROutput(text: "嗯，页面有点慢", onUsage: { usage = $0 }) { check($0, usage); done.fulfill() }
        wait(for: [done], timeout: 4)
    }

    func testPolishGoesStraightToGoogleWithTheUsersKey() {
        AzureStubProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer gemini-secret")
            let body = try self.json(request)
            XCTAssertEqual(body["model"] as? String, "gemini-3.8-flash")
            XCTAssertEqual(body["reasoning_effort"] as? String, "low", "这个模型不支持 minimal，也不能关闭思考")
            XCTAssertEqual(body["stream"] as? Bool, false)
            return .init(body: self.reply)
        }
        polish { result, usage in
            XCTAssertEqual(try? result.get(), "整理好了")
            XCTAssertEqual(usage, TokenUsage(input: 9, output: 4))
        }
    }

    func testEffortFollowsTheChosenModel() {
        var efforts: [String?] = []
        AzureStubProtocol.handler = { efforts.append(try self.json($0)["reasoning_effort"] as? String); return .init(body: self.reply) }
        for model in ["gemini-3.5-flash-lite", "some-future-model"] {
            config.save(value: model, forKey: GeminiModel.configKey)
            polish { result, _ in XCTAssertNotNil(try? result.get()) }
        }
        XCTAssertEqual(efforts, ["minimal", nil])
    }

    func testMissingKeyIsReportedAndNothingIsSentAnywhere() {
        config.saveSecret("", forKey: "gemini_api_key")
        AzureStubProtocol.handler = { _ in XCTFail("没有 Key 时不能把文字发出去"); return .init(body: self.reply) }
        XCTAssertFalse(AIPolisher(config: config).isConfigured())
        polish { result, _ in
            guard case .failure(let error) = result else { return XCTFail("应当失败") }
            XCTAssertTrue(error.localizedDescription.contains("Gemini API Key"))
        }
    }

    /// 2026-12-23 用假 Key 实测：Google 返回 HTTP 400，正文是数组。
    func testRejectedKeyIsExplainedWithoutMentioningAzure() {
        AzureStubProtocol.handler = { _ in
            .init(status: 400, body: #"[{"error":{"code":400,"message":"Please pass a valid API key","status":"INVALID_ARGUMENT"}}]"#)
        }
        polish { result, _ in
            guard case .failure(let error) = result else { return XCTFail("应当失败") }
            XCTAssertTrue(error.localizedDescription.contains("API Key"))
            XCTAssertFalse(error.localizedDescription.contains("Azure"))
        }
    }

    func testOtherFailuresNeverMentionAzure() {
        for (status, body) in [(404, "{}"), (429, "{}"), (500, "{}"), (200, "{}"),
                               (200, #"{"choices":[{"message":{"content":"半句"},"finish_reason":"length"}]}"#),
                               (200, #"{"choices":[{"message":{"content":""},"finish_reason":"content_filter"}]}"#)] {
            AzureStubProtocol.handler = { _ in .init(status: status, headers: ["Retry-After": "0"], body: body) }
            polish { result, _ in
                guard case .failure(let error) = result else { return XCTFail("\(status) 应当失败") }
                XCTAssertTrue(error.localizedDescription.contains("Gemini"), error.localizedDescription)
                XCTAssertFalse(error.localizedDescription.contains("Azure"), error.localizedDescription)
            }
        }
    }

    func testAnswerStreamsAndFinishesWithoutADoneMarker() {
        AzureStubProtocol.handler = { request in
            let body = try self.json(request)
            XCTAssertEqual(body["stream"] as? Bool, true)
            XCTAssertNil(body["reasoning_effort"], "问答用模型默认的思考强度")
            return .init(body: "data: {\"choices\":[{\"delta\":{\"content\":\"你\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"好\"},\"finish_reason\":\"stop\"}]}\n\n")
        }
        let done = expectation(description: "answer")
        AIPolisher(config: config, session: session).answer(question: "你是谁") { result in
            XCTAssertEqual(try? result.get(), "你好"); done.fulfill()
        }
        wait(for: [done], timeout: 4)
    }

    func testKeyStaysOutOfTheConfigFileAndSelectionIsReported() throws {
        let saved = try String(contentsOf: config.configFileURL, encoding: .utf8)
        XCTAssertFalse(saved.contains("gemini-secret"))
        let selection = AIPolisher.currentPolishSelection(config: config)
        XCTAssertEqual(selection.provider, "gemini"); XCTAssertEqual(selection.model, "gemini-3.8-flash")
        XCTAssertTrue(AIPolisher(config: config).isConfigured())
        XCTAssertFalse(AIPolisher(config: config).supportsWebSearch)
    }
}

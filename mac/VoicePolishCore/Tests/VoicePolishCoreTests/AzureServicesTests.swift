// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class AzureStubProtocol: URLProtocol {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var chunks: [Data] = []
        var error: Error?
        init(status: Int = 200, headers: [String: String] = [:], body: String = "", error: Error? = nil) {
            self.status = status; self.headers = headers; self.chunks = [Data(body.utf8)]; self.error = error
        }
    }
    static var handler: ((URLRequest) throws -> Reply)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let reply = try Self.handler!(request)
            if let error = reply.error { client?.urlProtocol(self, didFailWithError: error); return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.status,
                httpVersion: "HTTP/1.1", headerFields: reply.headers)!, cacheStoragePolicy: .notAllowed)
            reply.chunks.forEach { client?.urlProtocol(self, didLoad: $0) }
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class AzureServicesTests: XCTestCase {
    var directory: URL!
    var config: VoicePolishConfig!
    var session: URLSession!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
        config.save(values: ["azure_openai_endpoint": "https://example.openai.azure.com/",
                             "azure_openai_api_key": "test-secret", "azure_openai_deployment": "my-polisher",
                             "azure_openai_transcription_deployment": "my-transcriber",
                             "azure_speech_endpoint": "https://example.cognitiveservices.azure.com",
                             "azure_speech_api_key": "speech-secret"])
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [AzureStubProtocol.self]
        session = URLSession(configuration: settings)
    }
    override func tearDownWithError() throws {
        session.invalidateAndCancel()
        AzureStubProtocol.handler = nil
        try? FileManager.default.removeItem(at: directory)
    }
    private func body(_ r: URLRequest) -> Data {
        if let data = r.httpBody { return data }
        guard let stream = r.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var result = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }; result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }
    private func generate(task: TextGenerationTask = .polish, partial: ((String) -> Void)? = nil,
                          check: @escaping (Result<TextGenerationResult, Error>) -> Void) {
        let done = expectation(description: "Azure text")
        AzureTextGenerator(config: config, session: session).generate(task: task,
            messages: [["role": "user", "content": "保留 Azure OpenAI，不要翻译。"]], onPartial: partial) { result in
                check(result); done.fulfill()
            }
        wait(for: [done], timeout: 4)
    }
    private let response = #"{"choices":[{"message":{"content":"Azure OpenAI"},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":3}}"#

    func testTextUsesDeploymentAPIKeyAndNoForeignProviderParameters() {
        AzureStubProtocol.handler = { r in
            XCTAssertEqual(r.url?.absoluteString, "https://example.openai.azure.com/openai/v1/chat/completions")
            XCTAssertEqual(r.value(forHTTPHeaderField: "api-key"), "test-secret")
            XCTAssertNil(r.value(forHTTPHeaderField: "Authorization"))
            let json = try JSONSerialization.jsonObject(with: self.body(r)) as! [String: Any]
            XCTAssertEqual(json["model"] as? String, "my-polisher")
            for key in ["enable_thinking", "thinking", "result_format", "enable_search"] { XCTAssertNil(json[key]) }
            return .init(body: self.response)
        }
        generate { result in
            XCTAssertEqual(try? result.get().text, "Azure OpenAI")
            XCTAssertEqual(try? result.get().usage, TokenUsage(input: 12, output: 3))
        }
    }

    func testReasoningProfileOmitsSamplingAndUsesCompletionBudget() {
        config.save(value: "reasoning", forKey: "azure_openai_model_family")
        AzureStubProtocol.handler = { r in
            let json = try JSONSerialization.jsonObject(with: self.body(r)) as! [String: Any]
            XCTAssertNil(json["temperature"]); XCTAssertNil(json["top_p"]); XCTAssertNil(json["max_tokens"])
            XCTAssertNotNil(json["max_completion_tokens"])
            return .init(body: self.response)
        }
        generate { result in XCTAssertEqual(try? result.get().text, "Azure OpenAI") }
    }

    func testAskDeploymentCanBeIndependentAndStreamParsesSplitUTF8() {
        config.save(value: "my-ask", forKey: "azure_openai_ask_deployment")
        AzureStubProtocol.handler = { r in
            let json = try JSONSerialization.jsonObject(with: self.body(r)) as! [String: Any]
            XCTAssertEqual(json["model"] as? String, "my-ask")
            let stream = "data: {\"choices\":[{\"delta\":{\"content\":\"中文\"},\"finish_reason\":null}]}\r\n\r\n" +
                "data: {\"choices\":[{\"delta\":{\"content\":\" English\"},\"finish_reason\":\"stop\"}]}\n\n" +
                "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":9,\"completion_tokens\":4}}\n\n" +
                "data: [DONE]\n\n"
            var reply = AzureStubProtocol.Reply()
            reply.chunks = Data(stream.utf8).map { Data([$0]) }
            return reply
        }
        generate(task: .answer, partial: { _ in }) { result in
            XCTAssertEqual(try? result.get().text, "中文 English")
            XCTAssertEqual(try? result.get().usage, TokenUsage(input: 9, output: 4))
        }
    }

    func testFilteredAndTruncatedResponsesAreFailures() {
        for reason in ["content_filter", "length"] {
            AzureStubProtocol.handler = { _ in .init(body: "{\"choices\":[{\"message\":{\"content\":\"partial\"},\"finish_reason\":\"\(reason)\"}]}") }
            generate { if case .success = $0 { XCTFail("Must not publish incomplete text") } }
        }
    }

    func testTruncatedSSEIsNotSuccess() {
        AzureStubProtocol.handler = { _ in .init(body: "data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n") }
        generate(task: .answer) { if case .success = $0 { XCTFail("Missing terminal event") } }
    }

    func testRateLimitRetriesSameRequestButAuthErrorsDoNot() {
        var requests = 0
        AzureStubProtocol.handler = { r in
            requests += 1
            XCTAssertEqual(r.url?.host, "example.openai.azure.com")
            return requests == 1 ? .init(status: 429, headers: ["Retry-After": "0"], body: #"{"error":{"code":"rate_limit_exceeded"}}"#) : .init(body: self.response)
        }
        generate { result in XCTAssertEqual(try? result.get().text, "Azure OpenAI") }
        XCTAssertEqual(requests, 2)
    }

    func testCloudFacadeUsesAzureAndMissingKeysDoNotUseLegacyRoute() {
        config.save(values: ["bigasr_version": "azure_mai", "bigasr_api_key": "legacy-key"])
        let transcriber = CloudASRTranscriber(config: config, session: session)
        XCTAssertEqual(transcriber.currentVersion().rawValue, "azure_mai")
        XCTAssertTrue(transcriber.isConfigured())
        AzureStubProtocol.handler = { r in
            XCTAssertEqual(r.url?.host, "example.cognitiveservices.azure.com")
            return .init(body: #"{"combinedPhrases":[{"text":"中文 English"}]}"#)
        }
        let success = expectation(description: "Azure facade")
        transcriber.transcribe(samples: [0.1], sampleRate: 16000) {
            XCTAssertEqual(try? $0.get(), "中文 English"); success.fulfill()
        }
        wait(for: [success], timeout: 4)
        config.saveSecret("", forKey: "azure_speech_api_key")
        XCTAssertFalse(transcriber.isConfigured())
        AzureStubProtocol.handler = { _ in XCTFail("Azure selection must not fall back"); return .init() }
        let failure = expectation(description: "missing key")
        transcriber.transcribe(samples: [0.1]) {
            if case .success = $0 { XCTFail() }; failure.fulfill()
        }
        wait(for: [failure], timeout: 4)
    }

    func testPolisherFacadeUsesAzureForTranslationAndRetainsPrompt() {
        config.save(value: "azure_openai", forKey: "polish_provider")
        AzureStubProtocol.handler = { r in
            XCTAssertEqual(r.url?.host, "example.openai.azure.com")
            let json = try JSONSerialization.jsonObject(with: self.body(r)) as! [String: Any]
            let messages = json["messages"] as? [[String: String]]
            XCTAssertTrue(messages?.first?["content"]?.contains("不要添加用户没说过的内容") == true)
            XCTAssertTrue(messages?.first?["content"]?.contains("目标语言") == true)
            return .init(body: self.response)
        }
        let finished = expectation(description: "Azure polish")
        AIPolisher(config: config, session: session).polishCloudASROutput(text: "使用 Azure OpenAI 不要改变原意", outputLanguage: OutputLanguage.builtin[0]) {
            XCTAssertEqual(try? $0.get(), "Azure OpenAI"); finished.fulfill()
        }
        wait(for: [finished], timeout: 4)
    }

    func testAuthenticationErrorsAreNotRetried() {
        var requests = 0
        for status in [401, 403, 404] {
            requests = 0
            AzureStubProtocol.handler = { _ in requests += 1; return .init(status: status, body: #"{"error":{"code":"denied"}}"#) }
            generate { result in
                guard case .failure(let error) = result, let azure = error as? AzureServiceError else { return XCTFail() }
                XCTAssertEqual(azure.statusCode, status)
            }
            XCTAssertEqual(requests, 1)
        }
    }

    func testMissingAzureConfigFailsWithoutSendingAnything() {
        config.saveSecret("", forKey: "azure_openai_api_key")
        AzureStubProtocol.handler = { _ in XCTFail("No fallback request permitted"); return .init() }
        generate { if case .success = $0 { XCTFail() } }
    }

    func testNetworkAndTimeoutErrorsRemainFailuresWithoutRetry() {
        for code in [URLError.Code.notConnectedToInternet, .timedOut] {
            var calls = 0
            AzureStubProtocol.handler = { _ in calls += 1; return .init(error: URLError(code)) }
            generate { if case .success = $0 { XCTFail() } }
            XCTAssertEqual(calls, 1)
        }
    }

    func testLongRetryAfterIsRespectedWithoutImmediateRetry() {
        var calls = 0
        AzureStubProtocol.handler = { _ in
            calls += 1
            return .init(status: 429, headers: ["Retry-After": "120"], body: #"{"error":{"code":"TooManyRequests"}}"#)
        }
        generate { result in
            guard case .failure(let error) = result,
                  case .http(429, _, _, 120)? = error as? AzureServiceError else { return XCTFail() }
        }
        XCTAssertEqual(calls, 1)
    }

    func testCancellationStopsScheduledRetryAndCompletesOnce() {
        let firstRequest = expectation(description: "first request")
        var calls = 0
        AzureStubProtocol.handler = { _ in
            calls += 1; firstRequest.fulfill()
            return .init(status: 429, headers: ["Retry-After": "0.2"], body: "{}")
        }
        let done = expectation(description: "cancelled")
        done.assertForOverFulfill = true
        let handle = AzureTextGenerator(config: config, session: session).generate(task: .polish,
            messages: [["role": "user", "content": "test"]], onPartial: nil) { result in
            guard case .failure(let error) = result else { return XCTFail() }
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
            done.fulfill()
        }
        wait(for: [firstRequest], timeout: 2)
        handle?.cancel()
        wait(for: [done], timeout: 2)
        let settled = expectation(description: "retry window elapsed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(calls, 1)
    }

    func testAzureKeyMigrationPreservesExistingKeyAndRemovesPlaintext() throws {
        try Data(#"{"azure_openai_api_key":"old-key","azure_speech_api_key":"speech-old","existing_setting":true}"#.utf8).write(to: config.configFileURL)
        config.reconcileSecrets()
        let stored = try String(contentsOf: config.configFileURL)
        XCTAssertFalse(stored.contains("old-key")); XCTAssertFalse(stored.contains("speech-old"))
        XCTAssertTrue(stored.contains("existing_setting"))
        XCTAssertEqual(config.string(forKey: "azure_openai_api_key"), "test-secret")
    }

    func testAzurePipelineSurfacesFailureWithoutClaimingUnsavedAudio() {
        config.save(value: "azure_openai", forKey: "bigasr_version")
        let pipeline = VoicePolishPipeline(aiPolisher: AIPolisher(config: config, session: session),
            cloudTranscriber: CloudASRTranscriber(config: config, session: session))
        let finished = expectation(description: "pipeline failure")
        pipeline.onStateChange = { state in
            guard case .error(let message) = state else { return XCTFail("Must not deliver partial text") }
            XCTAssertTrue(message.contains("部署")); XCTAssertFalse(message.contains("已存"))
            finished.fulfill()
        }
        pipeline.processTranscriptionFailure(AzureServiceError.http(status: 404, code: "DeploymentNotFound", requestID: nil, retryAfter: nil),
                                             samples: [0.1], processingStartedAt: Date())
        wait(for: [finished], timeout: 2)
    }

    func testSpeechStyleAndVocabularyAreSentWithoutForcingMixedLanguage() {
        config.save(value: "clean", forKey: "azure_speech_style")
        AzureStubProtocol.handler = { r in
            let wire = String(decoding: self.body(r), as: UTF8.self)
            XCTAssertTrue(wire.contains("clean")); XCTAssertTrue(wire.contains("phraseList"))
            XCTAssertTrue(wire.contains("OpenAI")); XCTAssertFalse(wire.contains("locales"))
            return .init(body: #"{"combinedPhrases":[]}"#)
        }
        let finished = expectation(description: "silence")
        AzureFileTranscriber(kind: .mai, config: config, session: session, vocabulary: { ["OpenAI"] }).transcribe(samples: [0], sampleRate: 16000) {
            XCTAssertEqual(try? $0.get().text, ""); finished.fulfill()
        }
        wait(for: [finished], timeout: 2)
    }

    func testEndpointNormalizationAndValidation() throws {
        XCTAssertEqual(try AzureEndpoint.url("https://example.openai.azure.com/openai/v1/", path: "/openai/v1/chat/completions").path, "/openai/v1/chat/completions")
        for input in ["http://example.com", "https://user:secret@example.com", "https://example.com?key=secret", "https://example.com/wrong"] {
            XCTAssertThrowsError(try AzureEndpoint.url(input, path: "/openai/v1/chat/completions"))
        }
    }

    func testAzureKeysNeverAppearInConfigJSON() throws {
        let data = try String(contentsOf: config.configFileURL)
        XCTAssertFalse(data.contains("test-secret")); XCTAssertFalse(data.contains("speech-secret"))
        XCTAssertEqual(config.string(forKey: "azure_openai_api_key"), "test-secret")
    }

    func testFileTranscriptionUsesMultipartAndSpeechModesStayDistinct() {
        for kind in [AzureASRKind.openAI, .speechFast, .mai] {
            AzureStubProtocol.handler = { r in
                let data = self.body(r)
                let wire = String(decoding: data, as: UTF8.self)
                XCTAssertTrue(wire.contains("RIFF"))
                XCTAssertTrue(r.value(forHTTPHeaderField: "Content-Type")?.contains("multipart/form-data; boundary=") == true)
                if kind == .openAI {
                    XCTAssertEqual(r.url?.path, "/openai/v1/audio/transcriptions")
                    XCTAssertTrue(wire.contains("my-transcriber")); XCTAssertTrue(wire.contains("name=\"file\""))
                    XCTAssertEqual(r.value(forHTTPHeaderField: "api-key"), "test-secret")
                    return .init(body: #"{"text":"使用 Azure OpenAI"}"#)
                }
                XCTAssertEqual(r.url?.query, "api-version=2025-10-15")
                XCTAssertEqual(r.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key"), "speech-secret")
                XCTAssertTrue(wire.contains("name=\"audio\"")); XCTAssertTrue(wire.contains("name=\"definition\""))
                XCTAssertEqual(wire.contains("MAI-Transcribe-2"), kind == .mai)
                if kind == .mai { XCTAssertTrue(wire.contains("verbatim")); XCTAssertFalse(wire.contains("locales")) }
                return .init(body: #"{"combinedPhrases":[{"channel":0,"text":"使用 Azure OpenAI"}]}"#)
            }
            let done = expectation(description: "ASR")
            AzureFileTranscriber(kind: kind, config: config, session: session).transcribe(samples: [0.1, 0.2], sampleRate: 16000) { result in
                XCTAssertEqual(try? result.get().text, "使用 Azure OpenAI")
                XCTAssertEqual(try? result.get().completeness, .complete)
                done.fulfill()
            }
            wait(for: [done], timeout: 4)
        }
    }
}

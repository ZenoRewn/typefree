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

    // MARK: - 润色延迟与断线

    private func efforts(task: TextGenerationTask = .polish, deployment: String, rejecting: Set<String> = [],
                         check: @escaping (Result<TextGenerationResult, Error>) -> Void = { _ in }) -> [String?] {
        config.save(value: "reasoning", forKey: "azure_openai_model_family")
        config.save(value: deployment, forKey: "azure_openai_deployment")
        var seen: [String?] = []
        AzureStubProtocol.handler = { r in
            let json = try JSONSerialization.jsonObject(with: self.body(r)) as! [String: Any]
            let effort = json["reasoning_effort"] as? String
            seen.append(effort)
            if let effort, rejecting.contains(effort) {
                return .init(status: 400, body: #"{"error":{"code":"unsupported_value"}}"#)
            }
            return .init(body: self.response)
        }
        generate(task: task, check: check)
        return seen
    }

    func testReasoningPolishRequestsNoReasoningForSpeed() {
        XCTAssertEqual(efforts(deployment: "effort-none"), ["none"])
        XCTAssertEqual(efforts(task: .translation, deployment: "effort-none"), ["none"])
    }

    func testStandardModelNeverReceivesReasoningEffort() {
        AzureStubProtocol.handler = { r in
            let json = try JSONSerialization.jsonObject(with: self.body(r)) as! [String: Any]
            XCTAssertNil(json["reasoning_effort"])
            return .init(body: self.response)
        }
        generate { XCTAssertEqual(try? $0.get().text, "Azure OpenAI") }
    }

    func testRejectedReasoningEffortStepsDownAndIsRemembered() {
        let first = efforts(deployment: "effort-stepdown", rejecting: ["none", "minimal"]) {
            XCTAssertEqual(try? $0.get().text, "Azure OpenAI")
        }
        XCTAssertEqual(first, ["none", "minimal", "low"])
        XCTAssertEqual(efforts(deployment: "effort-stepdown", rejecting: ["none", "minimal"]), ["low"], "协商结果应记住")
        XCTAssertEqual(efforts(deployment: "effort-omit", rejecting: ["none", "minimal", "low"]), ["none", "minimal", "low", nil])
    }

    func testReasoningEffortCanBeOverriddenOrLeftToService() {
        config.save(value: "medium", forKey: "azure_openai_polish_reasoning_effort")
        XCTAssertEqual(efforts(deployment: "effort-medium"), ["medium"])
        config.save(value: "default", forKey: "azure_openai_polish_reasoning_effort")
        XCTAssertEqual(efforts(deployment: "effort-default"), [nil])
    }

    func testUnrelatedBadRequestStillFails() {
        config.save(value: "reasoning", forKey: "azure_openai_model_family")
        config.save(value: "effort-broken", forKey: "azure_openai_deployment")
        AzureStubProtocol.handler = { _ in .init(status: 400, body: #"{"error":{"code":"bad"}}"#) }
        generate { result in
            guard case .failure(let error) = result else { return XCTFail() }
            XCTAssertEqual((error as? AzureServiceError)?.statusCode, 400)
        }
    }

    func testLostConnectionIsResentOnceAndThenSurfaced() {
        var calls = 0
        AzureStubProtocol.handler = { _ in
            calls += 1
            return calls == 1 ? .init(error: URLError(.networkConnectionLost)) : .init(body: self.response)
        }
        generate { XCTAssertEqual(try? $0.get().text, "Azure OpenAI") }
        XCTAssertEqual(calls, 2)

        calls = 0
        AzureStubProtocol.handler = { _ in calls += 1; return .init(error: URLError(.networkConnectionLost)) }
        generate { result in
            guard case .failure(let error) = result else { return XCTFail() }
            XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
        }
        XCTAssertEqual(calls, 2)
    }

    func testPolishTimeoutScalesWithTextInsteadOfAlwaysWaitingAMinute() {
        XCTAssertEqual(AzureTextGenerator.timeout(task: .polish, textCount: 50), 22, accuracy: 0.01)
        XCTAssertEqual(AzureTextGenerator.timeout(task: .polish, textCount: 5000), 60)
        XCTAssertEqual(AzureTextGenerator.timeout(task: .answer, textCount: 50), 90)
    }

    func testPrewarmOpensConnectionWithoutCredentialsOrContent() {
        let warmed = expectation(description: "prewarm")
        AzureStubProtocol.handler = { r in
            XCTAssertEqual(r.httpMethod, "HEAD")
            XCTAssertEqual(r.url?.absoluteString, "https://example.openai.azure.com/")
            XCTAssertNil(r.value(forHTTPHeaderField: "api-key")); XCTAssertNil(r.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(self.body(r).isEmpty)
            warmed.fulfill()
            return .init(status: 404)
        }
        AzureEndpoint.prewarm("https://example.openai.azure.com/openai/v1", session: session)
        wait(for: [warmed], timeout: 2)
        AzureStubProtocol.handler = { _ in XCTFail("无效地址不应发请求"); return .init() }
        AzureEndpoint.prewarm("http://insecure.example.com", session: session)
        AzureEndpoint.prewarm("", session: session)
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

    func testMAIWrappedPlainTextErrorExplainsUnsupportedStyleWithoutLeakingBody() {
        // Actual Speech gateway response: text before and after an embedded JSON error.
        var calls = 0
        AzureStubProtocol.handler = { _ in
            calls += 1
            return .init(status: 400, headers: ["apim-request-id": "mai-request"], body: """
                MAI service returned an error: BadRequest - {"error":{"code":"unsupported_transcript_mode","message":"Unsupported transcript mode: 'clean'. private-transcript"}}
                Please check this guide https://example.test/?key=private-secret
                """)
        }
        let done = expectation(description: "MAI error")
        AzureFileTranscriber(kind: .mai, config: config, session: session).transcribe(samples: [0.1]) { result in
            guard case .failure(let error) = result else { done.fulfill(); return XCTFail("Must surface failure") }
            guard case .http(400, "unsupported_transcript_mode", "mai-request", nil)? = error as? AzureServiceError else {
                done.fulfill(); return XCTFail("Must retain the service code and request ID")
            }
            XCTAssertTrue(error.localizedDescription.contains("逐字保留"))
            XCTAssertFalse(error.localizedDescription.contains("private-transcript"))
            XCTAssertFalse(error.localizedDescription.contains("private-secret"))
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(calls, 1, "A deterministic 400 must not re-upload audio")
    }

    func testStructuredUnsupportedStyleErrorAlsoExplainsHowToRecover() {
        AzureStubProtocol.handler = { _ in
            .init(status: 400, body: #"{"error":{"code":"unsupported_transcript_mode","message":"unsupported"}}"#)
        }
        generate { result in
            guard case .failure(let error) = result else { return XCTFail() }
            XCTAssertTrue(error.localizedDescription.contains("逐字保留"))
            XCTAssertTrue(error.localizedDescription.contains("模型"))
        }
    }

    func testUnstructuredBadRequestDoesNotExposeResponseBody() {
        AzureStubProtocol.handler = { _ in .init(status: 400, body: "private-transcript private-secret") }
        generate { result in
            guard case .failure(let error) = result else { return XCTFail() }
            XCTAssertTrue(error.localizedDescription.contains("HTTP 400"))
            XCTAssertFalse(error.localizedDescription.contains("private-"))
        }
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
                    XCTAssertEqual(r.url?.path, "/openai/deployments/my-transcriber/audio/transcriptions"); XCTAssertEqual(r.url?.query, "api-version=2025-03-01-preview")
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

    func testCloudFacadeFailsOverWithoutRetryMultiplicationAndKeepsPreference() {
        config.save(values: ["bigasr_version": "azure_mai", "azure_asr_failover_enabled": true])
        var modes: [Bool] = []
        AzureStubProtocol.handler = { r in
            let wire = String(decoding: self.body(r), as: UTF8.self)
            let mai = wire.contains("MAI-Transcribe-2")
            modes.append(mai)
            return mai ? .init(status: 503, body: "{}") : .init(body: #"{"combinedPhrases":[{"text":"backup result"}]}"#)
        }
        let transcriber = CloudASRTranscriber(config: config, session: session)
        let done = expectation(description: "facade fallback")
        transcriber.transcribeAuto(samples: [0.1], sampleRate: 16000, version: .azureMAI) {
            XCTAssertEqual(try? $0.get(), "backup result"); done.fulfill()
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(modes, [true, false])
        XCTAssertEqual(config.string(forKey: "bigasr_version"), "azure_mai")
        XCTAssertEqual(transcriber.asrRoutingReport?.events.count, 1)
    }

    func testExplicitConnectionTestDoesNotMaskPrimaryFailureWithBackup() {
        var calls = 0
        AzureStubProtocol.handler = { _ in calls += 1; return .init(status: 503, body: "{}") }
        let transcriber = CloudASRTranscriber(config: config, session: session, automaticAzureRecovery: false)
        let done = expectation(description: "primary failed")
        transcriber.transcribe(samples: [0.1], version: .azureMAI) {
            if case .success = $0 { XCTFail() }; done.fulfill()
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(calls, 1)
    }

    func testFailoverKeepsRecordingResourceSnapshotWhenSettingsChangeInFlight() {
        config.save(values: ["azure_asr_failover_enabled": true, "azure_speech_locale": "zh"])
        AzureStubProtocol.handler = { r in
            let wire = String(decoding: self.body(r), as: UTF8.self)
            XCTAssertEqual(r.url?.host, "example.cognitiveservices.azure.com")
            XCTAssertEqual(r.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key"), "speech-secret")
            if wire.contains("MAI-Transcribe-2") {
                self.config.save(values: ["azure_speech_endpoint": "https://changed.cognitiveservices.azure.com",
                                         "azure_speech_api_key": "changed-secret", "azure_speech_locale": "en"])
                return .init(status: 503, body: "{}")
            }
            XCTAssertTrue(wire.contains(#""locales":["zh-CN"]"#))
            return .init(body: #"{"combinedPhrases":[{"text":"backup result"}]}"#)
        }
        let transcriber = CloudASRTranscriber(config: config, session: session)
        let done = expectation(description: "snapshot preserved")
        transcriber.transcribe(samples: [0.1], version: .azureMAI) { XCTAssertEqual(try? $0.get(), "backup result"); done.fulfill() }
        wait(for: [done], timeout: 2)
    }

    func testRecoveryStyleOverrideAndLocaleMappingDoNotMutateConfiguration() {
        config.save(values: ["azure_speech_style": "clean", "azure_speech_locale": "zh-CN"])
        for kind in [AzureASRKind.mai, .speechFast] {
            AzureStubProtocol.handler = { r in
                let wire = String(decoding: self.body(r), as: UTF8.self)
                XCTAssertTrue(wire.contains(kind == .mai ? #""locales":["zh"]"# : #""locales":["zh-CN"]"#))
                if kind == .mai { XCTAssertTrue(wire.contains("verbatim")); XCTAssertFalse(wire.contains("clean")) }
                else { XCTAssertFalse(wire.contains("enhancedMode")) }
                return .init(body: #"{"combinedPhrases":[]}"#)
            }
            let done = expectation(description: "locale mapping")
            AzureFileTranscriber(kind: kind, config: config, session: session, styleOverride: "verbatim").transcribe(samples: [0.1]) { _ in done.fulfill() }
            wait(for: [done], timeout: 2)
        }
        XCTAssertEqual(config.string(forKey: "azure_speech_style"), "clean")
        XCTAssertEqual(config.string(forKey: "azure_speech_locale"), "zh-CN")
    }
}

final class FakeAzureTokenProvider: AzureTokenProviding {
    var result: Result<String, Error>
    var subscription: String?
    /// What `az` hands out once the cached token was dropped.
    var afterDiscard: Result<String, Error>?
    private(set) var calls = 0
    init(_ result: Result<String, Error>, subscription: String? = nil) { self.result = result; self.subscription = subscription }
    func token(completion: @escaping (Result<String, Error>) -> Void) {
        calls += 1
        let result = self.result
        DispatchQueue.global().async { completion(result) }
    }
    func discard(_ token: String) { if let next = afterDiscard { result = next } }
    func subscription(of token: String) -> String? { subscription }
}

final class AzureEntraAuthTests: XCTestCase {
    func testHangingCLIIsStoppedInsteadOfBlockingEveryRecording() {
        let started = Date()
        XCTAssertThrowsError(try AzureCLITokenProvider.execute(URL(fileURLWithPath: "/bin/sleep"), ["5"], timeout: 0.2))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testCLIOutputIsReturnedWhenItFinishesInTime() throws {
        let data = try AzureCLITokenProvider.execute(URL(fileURLWithPath: "/bin/echo"), ["ok"], timeout: 5)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "ok\n")
    }

    var directory: URL!
    var config: VoicePolishConfig!
    var session: URLSession!
    var provider: FakeAzureTokenProvider!
    var tenants: [String?] = []
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        config = VoicePolishConfig(configDir: directory, secrets: InMemorySecretStore())
        config.save(values: ["azure_auth_mode": "azure_cli", "azure_tenant_id": "contoso-tenant",
                             "azure_openai_endpoint": "https://example.openai.azure.com/", "azure_openai_deployment": "my-polisher",
                             "azure_openai_transcription_deployment": "my-transcriber",
                             "azure_speech_endpoint": "https://example.cognitiveservices.azure.com"])
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [AzureStubProtocol.self]
        session = URLSession(configuration: settings)
        provider = FakeAzureTokenProvider(.success("entra-token"))
        AzureConfiguration.tokenProvider = { [unowned self] login in self.tenants.append(login.tenant); return self.provider }
    }
    override func tearDownWithError() throws {
        AzureConfiguration.tokenProvider = AzureCLITokenProvider.shared
        session.invalidateAndCancel()
        AzureStubProtocol.handler = nil
        try? FileManager.default.removeItem(at: directory)
    }

    func testTextUsesBearerTokenWithoutAPIKey() {
        AzureStubProtocol.handler = { r in
            XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer entra-token")
            XCTAssertNil(r.value(forHTTPHeaderField: "api-key"))
            return .init(body: #"{"choices":[{"message":{"content":"ok"},"finish_reason":"stop"}]}"#)
        }
        let done = expectation(description: "text")
        AzureTextGenerator(config: config, session: session).generate(task: .polish, messages: [["role": "user", "content": "hi"]], onPartial: nil) { result in
            XCTAssertEqual(try? result.get().text, "ok"); done.fulfill()
        }
        wait(for: [done], timeout: 4)
        XCTAssertEqual(tenants.first, "contoso-tenant")
    }

    func testAllSpeechKindsUseBearerToken() {
        for kind in AzureASRKind.allCases {
            AzureStubProtocol.handler = { r in
                XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer entra-token")
                XCTAssertNil(r.value(forHTTPHeaderField: "api-key"))
                XCTAssertNil(r.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key"))
                return .init(body: kind == .openAI ? #"{"text":"ok"}"# : #"{"combinedPhrases":[{"text":"ok"}]}"#)
            }
            let done = expectation(description: "asr")
            AzureFileTranscriber(kind: kind, config: config, session: session).transcribe(samples: [0.1], sampleRate: 16000) { result in
                XCTAssertEqual(try? result.get().text, "ok"); done.fulfill()
            }
            wait(for: [done], timeout: 4)
        }
    }

    func testTokenFailureSurfacesWithoutSendingRequest() {
        provider.result = .failure(AzureServiceError.configuration("请执行 az login"))
        AzureStubProtocol.handler = { _ in XCTFail("must not send"); return .init() }
        let done = expectation(description: "fail")
        AzureTextGenerator(config: config, session: session).generate(task: .polish, messages: [["role": "user", "content": "hi"]], onPartial: nil) { result in
            guard case .failure(let error) = result else { return XCTFail() }
            XCTAssertEqual(error.localizedDescription, "请执行 az login"); done.fulfill()
        }
        wait(for: [done], timeout: 4)
    }

    func testCancelBeforeTokenArrivesCompletesOnceAndNeverSends() {
        let gate = DispatchSemaphore(value: 0)
        final class Slow: AzureTokenProviding {
            let gate: DispatchSemaphore
            init(_ gate: DispatchSemaphore) { self.gate = gate }
            func token(completion: @escaping (Result<String, Error>) -> Void) {
                DispatchQueue.global().async { self.gate.wait(); completion(.success("late")) }
            }
        }
        AzureConfiguration.tokenProvider = { (_: AzureCLILogin) in Slow(gate) }
        AzureStubProtocol.handler = { _ in XCTFail("must not send"); return .init() }
        let done = expectation(description: "cancel")
        var count = 0
        let call = AzureTextGenerator(config: config, session: session).generate(task: .polish, messages: [["role": "user", "content": "hi"]], onPartial: nil) { result in
            count += 1
            if case .failure(let error as URLError) = result { XCTAssertEqual(error.code, .cancelled) } else { XCTFail() }
            done.fulfill()
        }
        call?.cancel()
        gate.signal()
        wait(for: [done], timeout: 4)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(count, 1)
    }

    func testRegionalSpeechEndpointIsRejectedUpFrontWithEntra() {
        config.save(value: "https://southeastasia.api.cognitive.microsoft.com", forKey: "azure_speech_endpoint")
        XCTAssertThrowsError(try AzureConfiguration.speech(config: config, kind: .mai)) {
            XCTAssertTrue($0.localizedDescription.contains("自定义子域名"))
        }
        config.save(value: "api_key", forKey: "azure_auth_mode"); config.saveSecret("k", forKey: "azure_speech_api_key")
        XCTAssertNoThrow(try AzureConfiguration.speech(config: config, kind: .mai))
    }

    func testAPIKeyModeStillRequiresKey() {
        config.save(value: "api_key", forKey: "azure_auth_mode")
        XCTAssertThrowsError(try AzureTextConfiguration(config: config, task: .polish))
    }
}

final class AzureCLITokenProviderTests: XCTestCase {
    func token(_ provider: AzureCLITokenProvider) -> Result<String, Error> {
        let done = expectation(description: "token")
        var value: Result<String, Error>!
        provider.token { value = $0; done.fulfill() }
        wait(for: [done], timeout: 4)
        return value
    }

    func testRunsAzWithScopeAndTenantAndCachesUntilNearExpiry() {
        var now = Date(timeIntervalSince1970: 1_000)
        var runs: [[String]] = []
        let provider = AzureCLITokenProvider(login: AzureCLILogin(tenant: "contoso"), locate: { URL(fileURLWithPath: "/opt/homebrew/bin/az") },
            run: { _, args in runs.append(args); return Data(#"{"accessToken":"t\#(runs.count)","expires_on":4600}"#.utf8) },
            now: { now })
        XCTAssertEqual(try? token(provider).get(), "t1")
        XCTAssertEqual(runs.first, ["account", "get-access-token", "--scope", "https://cognitiveservices.azure.com/.default",
                                    "--output", "json", "--tenant", "contoso"])
        now = Date(timeIntervalSince1970: 4_000)
        XCTAssertEqual(try? token(provider).get(), "t1")
        now = Date(timeIntervalSince1970: 4_400)
        XCTAssertEqual(try? token(provider).get(), "t2")
    }

    func testMissingCLIAndLoginFailureExplainRecovery() {
        let missing = AzureCLITokenProvider(login: AzureCLILogin(), locate: { nil }, run: { _, _ in XCTFail(); return Data() }, now: Date.init)
        XCTAssertTrue(token(missing).failureMessage.contains("Azure CLI"))
        let loggedOut = AzureCLITokenProvider(login: AzureCLILogin(), locate: { URL(fileURLWithPath: "/usr/bin/az") },
            run: { _, _ in throw CocoaError(.executableLoad) }, now: Date.init)
        XCTAssertTrue(token(loggedOut).failureMessage.contains("az login"))
        let garbage = AzureCLITokenProvider(login: AzureCLILogin(), locate: { URL(fileURLWithPath: "/usr/bin/az") },
            run: { _, _ in Data("not json".utf8) }, now: Date.init)
        if case .success = token(garbage) { XCTFail() }
    }
}

private extension Result where Failure == Error {
    var failureMessage: String { if case .failure(let e) = self { return e.localizedDescription }; return "" }
}

// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class AzureASRFailoverTests: XCTestCase {
    final class Request: AIRequestCancelling {
        var cancelled = false
        func cancel() { cancelled = true }
    }
    final class Transcriber: FileTranscribing {
        let run: ([Float], @escaping (Result<TranscriptionResult, Error>) -> Void) -> AIRequestCancelling?
        init(_ run: @escaping ([Float], @escaping (Result<TranscriptionResult, Error>) -> Void) -> AIRequestCancelling?) { self.run = run }
        func transcribe(samples: [Float], sampleRate: Int, completion: @escaping (Result<TranscriptionResult, Error>) -> Void) -> AIRequestCancelling? { run(samples, completion) }
    }
    private func http(_ status: Int, _ code: String? = nil) -> Error {
        AzureServiceError.http(status: status, code: code, requestID: "request", retryAfter: status == 429 ? 120 : nil)
    }
    private func result(_ session: AzureASRFailoverSession, samples: [Float] = [0.1],
                        check: @escaping (Result<TranscriptionResult, Error>) -> Void) {
        let done = expectation(description: "transcription")
        done.assertForOverFulfill = true
        session.transcribe(samples: samples, sampleRate: 16000) { value in check(value); done.fulfill() }
        wait(for: [done], timeout: 2)
    }
    private func session(preferred: AzureASRKind = .mai, enabled: Bool = true, style: String = "verbatim",
                         health: AzureASRHealth = AzureASRHealth(), primaryTimeout: TimeInterval? = nil,
                         totalTimeout: TimeInterval? = nil, hedgeDelay: TimeInterval? = nil,
                         handler: @escaping (AzureASRKind, String?, [Float], @escaping (Result<TranscriptionResult, Error>) -> Void) -> AIRequestCancelling?) -> AzureASRFailoverSession {
        AzureASRFailoverSession(preferred: preferred, enabled: enabled, scope: "test-resource", health: health,
                               maiStyle: style, primaryTimeout: primaryTimeout, totalTimeout: totalTimeout,
                               hedgeDelay: hedgeDelay) { kind, style in
            Transcriber { samples, done in handler(kind, style, samples, done) }
        }
    }

    func testMAIFailureUsesSpeechAndStaysOnBackupForRemainingSegments() {
        var kinds: [AzureASRKind] = []
        let s = session { kind, _, samples, done in
            kinds.append(kind)
            done(kind == .mai ? .failure(self.http(503)) : .success(.init(text: "part \(samples[0])")))
            return nil
        }
        result(s) { XCTAssertEqual(try? $0.get().text, "part 0.1") }
        result(s, samples: [0.2]) { XCTAssertEqual(try? $0.get().text, "part 0.2") }
        XCTAssertEqual(kinds, [.mai, .speechFast, .speechFast])
        XCTAssertEqual(s.report.usedModels, [AzureASRKind.speechFast.rawValue])
        XCTAssertEqual(s.report.events.count, 1)
    }

    func testSpeechCanFailOverToMAIUsingVerbatim() {
        var kinds: [AzureASRKind] = []
        let s = session(preferred: .speechFast, style: "clean") { kind, style, _, done in
            kinds.append(kind)
            if kind == .mai { XCTAssertEqual(style, "verbatim") }
            done(kind == .speechFast ? .failure(self.http(502)) : .success(.init(text: "backup")))
            return nil
        }
        result(s) { XCTAssertEqual(try? $0.get().text, "backup") }
        XCTAssertEqual(kinds, [.speechFast, .mai])
    }

    func testUnsupportedCleanRecoversWithVerbatimWithoutSwitchingModel() {
        var styles: [String?] = []
        let s = session(style: "clean") { kind, style, _, done in
            XCTAssertEqual(kind, .mai); styles.append(style)
            done(style == "verbatim" ? .success(.init(text: "recovered")) : .failure(self.http(400, "unsupported_transcript_mode")))
            return nil
        }
        result(s) { XCTAssertEqual(try? $0.get().text, "recovered") }
        result(s) { XCTAssertEqual(try? $0.get().text, "recovered") }
        XCTAssertEqual(styles, [nil, "verbatim", "verbatim"])
        XCTAssertEqual(s.report.events.count, 1)
    }

    func testCommonFailuresNeverSwitchOrRetry() {
        let errors: [Error] = [http(400), http(401), http(403), http(404), http(413), http(429),
            URLError(.notConnectedToInternet), URLError(.cannotFindHost), URLError(.cancelled),
            AzureServiceError.contentFiltered, AzureServiceError.invalidAudio("invalid"), AzureServiceError.configuration("missing")]
        for error in errors {
            var calls = 0
            let s = session { _, _, _, done in calls += 1; done(.failure(error)); return nil }
            result(s) { if case .success = $0 { XCTFail("Must fail") } }
            XCTAssertEqual(calls, 1)
            XCTAssertTrue(s.report.events.isEmpty)
        }
    }

    func testEmptySuccessDoesNotTriggerBackup() {
        var calls = 0
        let s = session { _, _, _, done in calls += 1; done(.success(.init(text: ""))); return nil }
        result(s) { XCTAssertEqual(try? $0.get().text, "") }
        XCTAssertEqual(calls, 1)
    }

    func testDisabledRecoveryKeepsSelectedProvider() {
        var calls = 0
        let s = session(enabled: false) { kind, _, _, done in
            XCTAssertEqual(kind, .mai); calls += 1; done(.failure(self.http(503))); return nil
        }
        result(s) { if case .success = $0 { XCTFail() } }
        XCTAssertEqual(calls, 1)
    }

    func testBothFailWithoutLoopAndLaterSegmentsDoNotReupload() {
        var kinds: [AzureASRKind] = []
        let s = session { kind, _, _, done in kinds.append(kind); done(.failure(self.http(503))); return nil }
        result(s) { if case .success = $0 { XCTFail() } }
        result(s) { if case .success = $0 { XCTFail() } }
        XCTAssertEqual(kinds, [.mai, .speechFast])
    }

    func testTimeoutCancelsPrimaryAndIgnoresItsLateSuccess() {
        let request = Request()
        var primaryDone: ((Result<TranscriptionResult, Error>) -> Void)?
        let s = session(primaryTimeout: 0.03, totalTimeout: 0.5) { kind, _, _, done in
            if kind == .mai { primaryDone = done; return request }
            done(.success(.init(text: "backup"))); return nil
        }
        result(s) { XCTAssertEqual(try? $0.get().text, "backup") }
        XCTAssertTrue(request.cancelled)
        primaryDone?(.success(.init(text: "late primary")))
        result(s) { XCTAssertEqual(try? $0.get().text, "backup") }
        XCTAssertEqual(s.report.usedModels, [AzureASRKind.speechFast.rawValue])
    }

    func testCancellationStopsRequestAndNeverStartsBackup() {
        let started = expectation(description: "started"), done = expectation(description: "cancelled")
        done.assertForOverFulfill = true
        let request = Request()
        var calls = 0
        let s = session { _, _, _, _ in calls += 1; started.fulfill(); return request }
        let handle = s.transcribe(samples: [0.1], sampleRate: 16000) { value in
            guard case .failure(let error) = value else { done.fulfill(); return XCTFail() }
            XCTAssertEqual((error as? URLError)?.code, .cancelled); done.fulfill()
        }
        wait(for: [started], timeout: 2); handle?.cancel()
        wait(for: [done], timeout: 2)
        XCTAssertTrue(request.cancelled); XCTAssertEqual(calls, 1)
    }

    func testTotalBudgetStopsHungBackup() {
        var requests: [Request] = []
        let s = session(primaryTimeout: 0.02, totalTimeout: 0.06) { _, _, _, _ in
            let r = Request(); requests.append(r); return r
        }
        result(s) { if case .success = $0 { XCTFail() } }
        XCTAssertEqual(requests.count, 2); XCTAssertTrue(requests.allSatisfy(\.cancelled))
    }

    func testCooldownIsScopedExpiresAndDoesNotRewritePreference() {
        var now = Date(timeIntervalSince1970: 100)
        let health = AzureASRHealth(now: { now })
        for _ in 0..<2 {
            let s = session(health: health) { kind, _, _, done in
                done(kind == .mai ? .failure(self.http(503)) : .success(.init(text: "backup"))); return nil
            }
            result(s) { _ in }
        }
        var kinds: [AzureASRKind] = []
        let run: (AzureASRKind, String?, [Float], @escaping (Result<TranscriptionResult, Error>) -> Void) -> AIRequestCancelling? = { kind, _, _, done in
            kinds.append(kind); done(.success(.init(text: "ok"))); return nil
        }
        let cooled = session(health: health, handler: run)
        result(cooled) { _ in }
        XCTAssertEqual(kinds, [.speechFast]); XCTAssertEqual(cooled.report.preferredModel, AzureASRKind.mai.rawValue)
        XCTAssertFalse(health.isCoolingDown(scope: "other-resource", kind: .mai))
        now = now.addingTimeInterval(61)
        result(session(health: health, handler: run)) { _ in }
        XCTAssertEqual(kinds, [.speechFast, .mai])
    }

    func testRoutingMetadataRoundTripsAndOldHistoryStillDecodes() throws {
        let old = #"{"time":"2026-09-22","app":"Test","asr":"hello","output":"hello","duration_ms":1,"input_tokens":0,"output_tokens":0}"#
        XCTAssertNil(try JSONDecoder().decode(AIPolisher.PolishLog.self, from: Data(old.utf8)).asrRouting)
        let s = session { _, _, _, done in done(.success(.init(text: "hello"))); return nil }
        result(s) { _ in }
        let log = AIPolisher.PolishLog(time: "today", app: "Test", asr: "hello", output: "hello", duration_ms: 1,
                                      input_tokens: 0, output_tokens: 0, asrRouting: s.report)
        let roundtrip = try JSONDecoder().decode(AIPolisher.PolishLog.self, from: JSONEncoder().encode(log))
        XCTAssertEqual(roundtrip.asrRouting, s.report)
    }

    func testSuccessfulChunkIsNotUploadedAgainWhenAnotherChunkFailsOver() {
        var calls: [(AzureASRKind, Float)] = []
        let s = session { kind, _, samples, done in
            calls.append((kind, samples[0]))
            if samples[0] == 0.2 && kind == .mai { done(.failure(self.http(503))) }
            else { done(.success(.init(text: samples[0] == 0.1 ? "first" : "second"))) }
            return nil
        }
        let done = expectation(description: "ordered chunks")
        ChunkedASRCoordinator.run(samples: [0.1, 0.2], ranges: [0..<1, 1..<2], maxConcurrent: 1,
            transcribeChunk: { _, samples, completion in
                s.transcribe(samples: samples, sampleRate: 16000) { completion($0.map(\.text)) }
            }, completion: { result in XCTAssertEqual(try? result.get(), "first second"); done.fulfill() })
        wait(for: [done], timeout: 2)
        XCTAssertEqual(calls.filter { $0.1 == 0.1 }.count, 1)
        XCTAssertEqual(calls.filter { $0.1 == 0.2 }.map(\.0), [.mai, .speechFast])
        XCTAssertEqual(s.report.usedModels, [AzureASRKind.mai.rawValue, AzureASRKind.speechFast.rawValue])
    }

    func testConcurrentPrimaryFailuresEmitOneSwitchAndCompleteEachChunkOnce() {
        let started = expectation(description: "two primary chunks"); started.expectedFulfillmentCount = 2
        let done = expectation(description: "two completed chunks"); done.expectedFulfillmentCount = 2
        done.assertForOverFulfill = true
        let lock = NSLock()
        var pending: [(Result<TranscriptionResult, Error>) -> Void] = []
        var backupCalls = 0
        let s = session { kind, _, _, completion in
            if kind == .mai {
                lock.lock(); pending.append(completion); lock.unlock(); started.fulfill()
            } else { backupCalls += 1; completion(.success(.init(text: "backup"))) }
            return nil
        }
        for _ in 0..<2 {
            s.transcribe(samples: [0.1], sampleRate: 16000) { value in
                XCTAssertEqual(try? value.get().text, "backup"); done.fulfill()
            }
        }
        wait(for: [started], timeout: 2)
        lock.lock(); let completions = pending; lock.unlock()
        completions.forEach { $0(.failure(http(503))) }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(backupCalls, 2); XCTAssertEqual(s.report.events.count, 1)
    }

    func testRecordingCompletionDeadlineIncludesQueuedFutureChunks() {
        let s = session(totalTimeout: 0.04) { _, _, _, _ in nil }
        s.setCompletionBudget(audioSeconds: 1)
        result(s) { if case .success = $0 { XCTFail() } }
        result(s) { if case .success = $0 { XCTFail() } }
    }

    // MARK: - 主识别变慢时备用抢跑

    func testSlowPrimaryIsRacedByBackupAndFirstCompleteResultWins() {
        let request = Request()
        let health = AzureASRHealth()
        let s = session(health: health, primaryTimeout: 5, hedgeDelay: 0.03) { kind, _, _, done in
            if kind == .mai { return request }
            done(.success(.init(text: "backup"))); return nil
        }
        let started = Date()
        result(s) { XCTAssertEqual(try? $0.get().text, "backup") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "不应等到主识别超时")
        XCTAssertTrue(request.cancelled)
        XCTAssertEqual(s.report.usedModels, [AzureASRKind.speechFast.rawValue])
        XCTAssertEqual(s.report.events.count, 1)
    }

    func testPrimaryStillWinsWhenItReturnsBeforeHedgedBackup() {
        let backup = Request()
        let s = session(primaryTimeout: 5, hedgeDelay: 0.02) { kind, _, _, done in
            guard kind == .mai else { return backup }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { done(.success(.init(text: "primary"))) }
            return nil
        }
        result(s) { XCTAssertEqual(try? $0.get().text, "primary") }
        XCTAssertTrue(backup.cancelled)
        XCTAssertEqual(s.report.usedModels, [AzureASRKind.mai.rawValue])
        XCTAssertTrue(s.report.events.isEmpty, "主识别最终胜出，不应提示已切换")
    }

    func testFastPrimaryNeverStartsBackup() {
        var kinds: [AzureASRKind] = []
        let s = session(hedgeDelay: 0.05) { kind, _, _, done in
            kinds.append(kind); done(.success(.init(text: "ok"))); return nil
        }
        result(s) { _ in }
        Thread.sleep(forTimeInterval: 0.12)
        XCTAssertEqual(kinds, [.mai])
    }

    func testHedgedBackupFailureKeepsWaitingForPrimary() {
        let s = session(primaryTimeout: 5, hedgeDelay: 0.02) { kind, _, _, done in
            if kind == .mai {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { done(.success(.init(text: "primary"))) }
            } else { done(.failure(self.http(503))) }
            return nil
        }
        result(s) { XCTAssertEqual(try? $0.get().text, "primary") }
    }

    func testEmptyHedgedBackupDoesNotDiscardPendingPrimarySpeech() {
        let s = session(primaryTimeout: 5, hedgeDelay: 0.02) { kind, _, _, done in
            if kind == .mai {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { done(.success(.init(text: "primary"))) }
            } else { done(.success(.init(text: ""))) }
            return nil
        }
        result(s) { XCTAssertEqual(try? $0.get().text, "primary") }
    }

    func testEmptyBackupIsAcceptedWhenPrimaryThenTimesOut() {
        var backups = 0
        let s = session(primaryTimeout: 0.1, hedgeDelay: 0.02) { kind, _, _, done in
            if kind == .speechFast { backups += 1; done(.success(.init(text: ""))) }
            return nil
        }
        result(s) { XCTAssertEqual(try? $0.get().text, "", "备用已确认没有语音，不应报识别失败") }
        XCTAssertEqual(backups, 1)
    }

    func testPrimaryFailureWhileHedgedReusesRunningBackup() {
        var backups = 0
        let s = session(primaryTimeout: 0.06, hedgeDelay: 0.02) { kind, _, _, done in
            guard kind == .speechFast else { return nil }
            backups += 1
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { done(.success(.init(text: "backup"))) }
            return nil
        }
        result(s) { XCTAssertEqual(try? $0.get().text, "backup") }
        XCTAssertEqual(backups, 1, "已在途的备用请求不应重复上传")
    }

    func testDisabledRecoveryNeverHedges() {
        var kinds: [AzureASRKind] = []
        let s = session(enabled: false, hedgeDelay: 0.02) { kind, _, _, done in
            kinds.append(kind)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.12) { done(.success(.init(text: "ok"))) }
            return nil
        }
        result(s) { XCTAssertEqual(try? $0.get().text, "ok") }
        XCTAssertEqual(kinds, [.mai])
    }

    func testCancellationStopsBothHedgedRequests() {
        let primary = Request(), backup = Request()
        let hedged = expectation(description: "backup started"), done = expectation(description: "cancelled")
        let s = session(primaryTimeout: 5, hedgeDelay: 0.02) { kind, _, _, _ in
            if kind == .mai { return primary }
            hedged.fulfill(); return backup
        }
        let handle = s.transcribe(samples: [0.1], sampleRate: 16000) { _ in done.fulfill() }
        wait(for: [hedged], timeout: 2); handle?.cancel(); wait(for: [done], timeout: 2)
        XCTAssertTrue(primary.cancelled); XCTAssertTrue(backup.cancelled)
    }

    func testHedgeDelayGrowsWithAudioButStaysBelowPrimaryTimeout() {
        XCTAssertEqual(AzureASRFailoverSession.hedgeDelay(audioSeconds: 6), 4.1, accuracy: 0.01)
        for seconds in stride(from: 1.0, through: 600, by: 20) {
            XCTAssertLessThan(AzureASRFailoverSession.hedgeDelay(audioSeconds: seconds),
                              AzureASRFailoverSession.primaryTimeout(audioSeconds: seconds))
        }
    }
}

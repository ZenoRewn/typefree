// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class ConnectionCheckStoreTests: XCTestCase {
    func testConfiguredButNeverTestedIsUnknown() {
        let store = ConnectionCheckStore()
        XCTAssertNil(store.record(for: "asr", fingerprint: "configured"))
    }

    func testChangedDeploymentOrKeyInvalidatesPriorSuccess() {
        let store = ConnectionCheckStore()
        let first = ConnectionCheckStore.fingerprint(["deployment": "one", "key": "fixture-key-A"])
        let token = store.begin(scope: "polish", fingerprint: first)
        XCTAssertTrue(store.complete(token, currentFingerprint: first, succeeded: true))
        XCTAssertEqual(store.record(for: "polish", fingerprint: first)?.succeeded, true)
        let changedModel = ConnectionCheckStore.fingerprint(["deployment": "two", "key": "fixture-key-A"])
        let changedKey = ConnectionCheckStore.fingerprint(["deployment": "one", "key": "fixture-key-B"])
        XCTAssertNil(store.record(for: "polish", fingerprint: changedModel))
        XCTAssertNil(store.record(for: "polish", fingerprint: changedKey))
    }

    func testLateProbeCannotReplaceNewerResult() {
        let store = ConnectionCheckStore()
        let old = store.begin(scope: "asr", fingerprint: "same")
        let recent = store.begin(scope: "asr", fingerprint: "same")
        XCTAssertTrue(store.complete(recent, currentFingerprint: "same", succeeded: false))
        XCTAssertFalse(store.complete(old, currentFingerprint: "same", succeeded: true))
        XCTAssertEqual(store.record(for: "asr", fingerprint: "same")?.succeeded, false)
    }

    func testConfigurationChangeDuringProbeRejectsResult() {
        let store = ConnectionCheckStore()
        let token = store.begin(scope: "ask", fingerprint: "old")
        XCTAssertFalse(store.complete(token, currentFingerprint: "new", succeeded: true))
        XCTAssertNil(store.record(for: "ask", fingerprint: "new"))
    }

    func testScopesAreIndependentAndFingerprintHasNoRawCredential() {
        let store = ConnectionCheckStore()
        let fingerprint = ConnectionCheckStore.fingerprint(["key": "fake-secret-for-test", "endpoint": "https://example.invalid"])
        XCTAssertFalse(fingerprint.contains("fake-secret"))
        XCTAssertEqual(fingerprint.count, 64)
        let token = store.begin(scope: "polish", fingerprint: fingerprint)
        store.complete(token, currentFingerprint: fingerprint, succeeded: true)
        XCTAssertNil(store.record(for: "asr", fingerprint: fingerprint))
    }
}

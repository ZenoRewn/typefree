// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class OutputSessionStateTests: XCTestCase {
    func testLateOutputFromPreviousRecordingIsRejected() {
        var state = OutputSessionState()
        let old = state.begin()
        let current = state.begin()
        XCTAssertFalse(state.claimFinalization(for: old))
        XCTAssertTrue(state.claimFinalization(for: current))
        XCTAssertTrue(state.matches(current))
    }

    func testDuplicateTerminalEventsAreRejected() {
        var state = OutputSessionState()
        let id = state.begin()
        XCTAssertTrue(state.claimFinalization(for: id))
        XCTAssertFalse(state.claimFinalization(for: id))
        XCTAssertFalse(state.acceptsUpdates(for: id))
    }

    func testCancellationInvalidatesQueuedOutputAndLateCallbacks() {
        var state = OutputSessionState()
        let id = state.begin()
        state.invalidate()
        XCTAssertFalse(state.matches(id))
        XCTAssertFalse(state.claimFinalization(for: id))
        XCTAssertFalse(state.acceptsUpdates(for: id))
    }
}

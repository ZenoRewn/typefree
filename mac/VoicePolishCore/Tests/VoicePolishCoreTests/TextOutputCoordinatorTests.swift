// Author: Zeno Ren
#if os(macOS)
import AppKit
import XCTest
@testable import VoicePolishCore

@MainActor
final class TextOutputCoordinatorTests: XCTestCase {
    private final class Clock {
        var jobs: [() -> Void] = []
        func schedule(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) {
            jobs.append(work)
        }
        func runNext() { jobs.removeFirst()() }
    }

    func testCompletionWaitsForPasteAndRestoresRichClipboard() async {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let original = NSPasteboardItem()
        original.setString("original", forType: .string)
        let richData = Data([0, 1, 2, 255])
        original.setData(richData, forType: .rtf)
        pb.writeObjects([original])
        let clock = Clock()
        let output = TextOutputCoordinator(pasteboard: pb, schedule: clock.schedule)
        var results: [TextOutputCoordinator.Result] = []
        var posted: [String] = []
        output.deliver("dictation", isValid: { true }, readiness: { .ready }, postPaste: {
            posted.append(pb.string(forType: .string) ?? "")
            return true
        }, completion: { results.append($0) })
        XCTAssertTrue(results.isEmpty)
        XCTAssertEqual(pb.string(forType: .string), "original")
        clock.runNext()
        XCTAssertEqual(posted, ["dictation"])
        XCTAssertEqual(results, [.pastePosted])
        clock.runNext()
        XCTAssertEqual(pb.string(forType: .string), "original")
        XCTAssertEqual(pb.data(forType: .rtf), richData)
    }

    func testOverlappingPastesRestoreOriginalNotFirstTemporaryResult() async {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.setString("original", forType: .string)
        let writer = PasteboardTransactionWriter(pasteboard: pb)
        let first = writer.write("first", restorePrevious: true)!
        let second = writer.write("second", restorePrevious: true)!
        XCTAssertFalse(writer.restore(first))
        XCTAssertEqual(pb.string(forType: .string), "second")
        XCTAssertTrue(writer.restore(second))
        XCTAssertEqual(pb.string(forType: .string), "original")
    }

    func testExternalCopyOfIdenticalTextInvalidatesRestoration() async {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.setString("original", forType: .string)
        let writer = PasteboardTransactionWriter(pasteboard: pb)
        let token = writer.write("dictation", restorePrevious: true)!
        pb.clearContents()
        pb.setString("dictation", forType: .string)
        XCTAssertFalse(writer.restore(token))
        XCTAssertEqual(pb.string(forType: .string), "dictation")
    }

    func testNewPasteAfterExternalCopyRestoresNewUserContent() async {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let writer = PasteboardTransactionWriter(pasteboard: pb)
        let first = writer.write("first", restorePrevious: true)!
        pb.clearContents()
        let file = NSPasteboardItem()
        file.setString("file:///tmp/example.txt", forType: .fileURL)
        pb.writeObjects([file])
        let second = writer.write("second", restorePrevious: true)!
        XCTAssertFalse(writer.restore(first))
        XCTAssertTrue(writer.restore(second))
        XCTAssertEqual(pb.string(forType: .fileURL), "file:///tmp/example.txt")
    }

    func testCancelledQueuedDeliveryDoesNotTouchClipboardOrPostKeys() async {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.setString("original", forType: .string)
        let clock = Clock()
        let output = TextOutputCoordinator(pasteboard: pb, schedule: clock.schedule)
        var valid = true
        var results: [TextOutputCoordinator.Result] = []
        output.deliver("old", isValid: { valid }, readiness: { .ready }, postPaste: {
            XCTFail("Cancelled text must not be pasted")
            return true
        }, completion: { results.append($0) })
        valid = false
        clock.runNext()
        XCTAssertEqual(results, [.cancelled])
        XCTAssertEqual(pb.string(forType: .string), "original")
        XCTAssertTrue(clock.jobs.isEmpty)
    }

    func testTargetChangeWhileQueuedCopiesInsteadOfPasting() async {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let clock = Clock()
        let output = TextOutputCoordinator(pasteboard: pb, schedule: clock.schedule)
        var readiness = TextOutputCoordinator.Readiness.ready
        var results: [TextOutputCoordinator.Result] = []
        output.deliver("safe result", isValid: { true }, readiness: { readiness }, postPaste: {
            XCTFail("Changed target must not receive a paste")
            return true
        }, completion: { results.append($0) })
        readiness = .targetChanged
        clock.runNext()
        XCTAssertEqual(results, [.copiedOnlyTargetChanged])
        XCTAssertEqual(pb.string(forType: .string), "safe result")
        XCTAssertTrue(clock.jobs.isEmpty)
    }

    func testPermissionLossIsCheckedImmediatelyBeforePaste() async {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let clock = Clock()
        let output = TextOutputCoordinator(pasteboard: pb, schedule: clock.schedule)
        var results: [TextOutputCoordinator.Result] = []
        output.deliver("manual", isValid: { true }, readiness: { .needsAccessibility }, postPaste: {
            XCTFail("No paste without permission")
            return true
        }, completion: { results.append($0) })
        clock.runNext()
        XCTAssertEqual(results, [.copiedOnlyNeedsAccessibility])
        XCTAssertEqual(pb.string(forType: .string), "manual")
    }

    func testPostingFailureKeepsResultForManualPaste() async {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.setString("original", forType: .string)
        let clock = Clock()
        let output = TextOutputCoordinator(pasteboard: pb, schedule: clock.schedule)
        var results: [TextOutputCoordinator.Result] = []
        output.deliver("manual", isValid: { true }, readiness: { .ready }, postPaste: { false },
                       completion: { results.append($0) })
        clock.runNext()
        XCTAssertEqual(results, [.copiedOnlyPasteUnavailable])
        XCTAssertEqual(pb.string(forType: .string), "manual")
        XCTAssertTrue(clock.jobs.isEmpty)
    }

    func testRepeatedScheduledCallbackPostsAndCompletesOnlyOnce() async {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let clock = Clock()
        let output = TextOutputCoordinator(pasteboard: pb, schedule: clock.schedule)
        var posts = 0
        var completions = 0
        output.deliver("one", isValid: { true }, readiness: { .ready }, postPaste: {
            posts += 1
            return true
        }, completion: { _ in completions += 1 })
        let queued = clock.jobs.removeFirst()
        queued()
        queued()
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(clock.jobs.count, 1)
    }
}
#endif

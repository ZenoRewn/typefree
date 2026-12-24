// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class RecentTranscriptionResultsTests: XCTestCase {
    private func entry(_ id: String, output: String = "result", asr: String = "spoken", kind: String? = nil) -> AIPolisher.PolishLog {
        .init(time: "2026-09-20 12:00:00", app: "Test", asr: asr, output: output,
              duration_ms: 1, input_tokens: 0, output_tokens: 0, id: id, kind: kind)
    }

    func testOnlyFiveNewestUsableDictationsAppear() {
        let entries = [entry("ask", kind: "ask"), entry("failed", asr: ""), entry("blank", output: " \n")]
            + (1...8).map { entry(String($0)) }
        let results = RecentTranscriptionResults.select(from: entries, retention: .forever)
        XCTAssertEqual(results.map(\.id), ["1", "2", "3", "4", "5"])
    }

    func testPreviewTruncationPreservesFullCopiedTextAndEmoji() {
        let body = String(repeating: "👨‍👩‍👧‍👦", count: 60) + "\n最后一句"
        let result = RecentTranscriptionResults.select(from: [entry("one", output: body)], retention: .forever)[0]
        XCTAssertEqual(result.text, body)
        XCTAssertEqual(result.preview.count, 49)
        XCTAssertTrue(result.preview.hasSuffix("…"))
    }

    func testPreviewCollapsesWhitespaceOnlyForDisplay() {
        let body = "第一行\n  第二行\t结尾"
        let result = RecentTranscriptionResults.select(from: [entry("one", output: body)], retention: .forever)[0]
        XCTAssertEqual(result.preview, "第一行 第二行 结尾")
        XCTAssertEqual(result.text, body)
    }

    func testOriginalTranscriptIsAvailableOnlyWhenItDiffers() {
        let results = RecentTranscriptionResults.select(
            from: [entry("one", output: "整理后", asr: "嗯，整理前"), entry("two", output: "一样", asr: " 一样\n")], retention: .forever)
        XCTAssertEqual(results.map(\.original), ["嗯，整理前", nil])
    }

    func testResultRemembersWhereItWasDictated() {
        XCTAssertEqual(RecentTranscriptionResults.select(from: [entry("one")], retention: .forever)[0].app, "Test")
    }

    func testNoHistorySettingAndExpiredHistoryProduceNoResults() {
        let logs = [entry("one")]
        XCTAssertTrue(RecentTranscriptionResults.select(from: logs, retention: .off).isEmpty)
        XCTAssertTrue(RecentTranscriptionResults.select(from: logs, retention: .oneDay,
                                                       now: Date(timeIntervalSince1970: 1_900_000_000)).isEmpty)
    }
}

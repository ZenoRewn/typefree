// Author: Zeno Ren
import XCTest
@testable import VoicePolishCore

final class HistoryTimeLabelTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }()

    private func now(_ raw: String) -> Date { HistoryTimeLabel.date(raw, calendar: calendar)! }

    func testDayHeadingIsRelativeForRecentDays() {
        let today = now("2026-12-24 09:00:00")
        XCTAssertEqual(HistoryTimeLabel.day("2026-12-24 00:01:00", now: today, calendar: calendar), "今天")
        XCTAssertEqual(HistoryTimeLabel.day("2026-12-23 23:59:59", now: today, calendar: calendar), "昨天")
    }

    func testOlderDaysShowWeekdayAndOnlyOtherYearsShowTheYear() {
        let today = now("2026-12-24 09:00:00")
        XCTAssertEqual(HistoryTimeLabel.day("2026-12-20 08:00:00", now: today, calendar: calendar), "12月20日 周日")
        XCTAssertEqual(HistoryTimeLabel.day("2025-12-31 08:00:00", now: today, calendar: calendar), "2025年12月31日")
    }

    func testShortLabelDropsTodayButKeepsOtherDays() {
        let today = now("2026-12-24 09:00:00")
        XCTAssertEqual(HistoryTimeLabel.short("2026-12-24 08:05:00", now: today, calendar: calendar), "08:05")
        XCTAssertEqual(HistoryTimeLabel.short("2026-12-23 18:32:00", now: today, calendar: calendar), "昨天 18:32")
        XCTAssertEqual(HistoryTimeLabel.short("2026-12-20 18:32:00", now: today, calendar: calendar), "12月20日 18:32")
    }

    func testUnreadableTimestampIsShownAsIs() {
        XCTAssertEqual(HistoryTimeLabel.day("未知时间"), "未知时间")
        XCTAssertEqual(HistoryTimeLabel.time("未知时间"), "未知时间")
        XCTAssertEqual(HistoryTimeLabel.short("未知时间"), "未知时间")
    }
}

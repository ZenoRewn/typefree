// Author: Zeno Ren
import Foundation

/// 把历史记录里的 "2026-12-24 14:32:10" 变成界面上的日期标题和时间。读不懂的时间原样显示。
public enum HistoryTimeLabel {
    /// 分组标题：今天 / 昨天 / 12月20日 周日 / 2025年12月31日
    public static func day(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = date(raw, calendar: calendar) else { return raw }
        if let near = relativeDay(date, now: now, calendar: calendar) { return near }
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        return format(date, sameYear ? "M月d日 EEE" : "yyyy年M月d日", calendar)
    }

    /// 只有时刻：14:32
    public static func time(_ raw: String, calendar: Calendar = .current) -> String {
        date(raw, calendar: calendar).map { format($0, "HH:mm", calendar) } ?? raw
    }

    /// 菜单里用：今天只写时刻，其他日子带上日期。
    public static func short(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = date(raw, calendar: calendar) else { return raw }
        let time = format(date, "HH:mm", calendar)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        return (relativeDay(date, now: now, calendar: calendar) ?? format(date, "M月d日", calendar)) + " " + time
    }

    static func date(_ raw: String, calendar: Calendar = .current) -> Date? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = calendar.timeZone
        parser.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return parser.date(from: raw)
    }

    private static func relativeDay(_ date: Date, now: Date, calendar: Calendar) -> String? {
        if calendar.isDate(date, inSameDayAs: now) { return "今天" }
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now) else { return nil }
        return calendar.isDate(date, inSameDayAs: yesterday) ? "昨天" : nil
    }

    private static func format(_ date: Date, _ pattern: String, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

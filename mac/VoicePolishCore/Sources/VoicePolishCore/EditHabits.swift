// Author: Zeno Ren
import Foundation

/// Formatting habits learned from what the user does to delivered text, per kind of app.
/// `StyleProfiler` reads past outputs, which mostly describe the tidying model itself; an edit,
/// or sending the text untouched, is the user's own verdict. Only yes/no counters are stored.
public struct EditHabits: Codable, Equatable {
    public enum Habit: String, Codable, CaseIterable {
        case dropsFinalPeriod, avoidsLists, joinsParagraphs, splitsParagraphs

        var instruction: String {
            switch self {
            case .dropsFinalPeriod: return "最后一句末尾不加句号"
            case .avoidsLists: return "不用编号列表，并列内容写成自然的句子"
            case .joinsParagraphs: return "不分段，写成连续的一段"
            case .splitsParagraphs: return "内容较长时按意思分段"
            }
        }
    }

    static let window = 10
    static let minEvidence = 3
    /// scene → habit → latest verdicts, oldest first
    private var verdicts: [String: [String: [Bool]]] = [:]

    public init() {}

    public mutating func record(delivered: String, final: String, scene: SceneCategory) {
        for (habit, value) in Self.observations(delivered: delivered, final: final) {
            verdicts[scene.rawValue, default: [:]][habit.rawValue, default: []].append(value)
            let extra = verdicts[scene.rawValue]![habit.rawValue]!.count - Self.window
            if extra > 0 { verdicts[scene.rawValue]![habit.rawValue]!.removeFirst(extra) }
        }
    }

    public func habits(for scene: SceneCategory) -> [Habit] {
        Habit.allCases.filter { habit in
            let values = verdicts[scene.rawValue]?[habit.rawValue] ?? []
            let agreed = values.filter { $0 }.count
            return agreed >= Self.minEvidence && agreed * 3 >= values.count * 2
        }
    }

    public func promptSection(for scene: SceneCategory) -> String? {
        let active = habits(for: scene)
        guard !active.isEmpty else { return nil }
        return """


        ## 用户在当前场合的排版习惯（来自用户对以往结果的修改）
        \(active.map { "- " + $0.instruction }.joined(separator: "\n"))
        这些习惯只决定排版，优先于上面的排版规则；其余整理规则照常执行。
        """
    }

    /// Readable list for the settings page.
    public var summaries: [String] {
        SceneCategory.allCases.compactMap { scene in
            let active = habits(for: scene)
            return active.isEmpty ? nil : scene.displayName + "：" + active.map(\.instruction).joined(separator: "、")
        }
    }

    /// Each habit the pair says something about, and whether the user showed it.
    static func observations(delivered: String, final: String) -> [Habit: Bool] {
        let before = delivered.trimmingCharacters(in: .whitespacesAndNewlines)
        let after = final.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DeliveredEditTracker.similarity(before, after) >= 0.7 else { return [:] }
        var result: [Habit: Bool] = [:]

        func ending(_ text: String) -> String { String(text.filter { $0.isLetter || $0.isNumber }.suffix(4)) }
        if ending(before) == ending(after), let old = before.last, let new = after.last {
            let hadPeriod = "。.".contains(old), hasPeriod = "。.".contains(new)
            let endsPlain = new.isLetter || new.isNumber
            if hadPeriod, hasPeriod || endsPlain { result[.dropsFinalPeriod] = endsPlain }
            else if hasPeriod, old.isLetter || old.isNumber { result[.dropsFinalPeriod] = false }
        }

        let hadList = listLines(before) >= 2, hasList = listLines(after) >= 2
        if hadList { result[.avoidsLists] = !hasList } else if hasList { result[.avoidsLists] = false }

        if !hadList, !hasList {
            let hadBreaks = before.contains("\n"), hasBreaks = after.contains("\n")
            if hadBreaks { result[.joinsParagraphs] = !hasBreaks }
            else if hasBreaks { result[.joinsParagraphs] = false }
            if !hadBreaks, before.count >= 60 { result[.splitsParagraphs] = hasBreaks }
            else if hadBreaks, !hasBreaks { result[.splitsParagraphs] = false }
        }
        return result
    }

    private static func listLines(_ text: String) -> Int {
        text.split(separator: "\n").filter { StyleProfiler.containsListLine(String($0)) }.count
    }

    // MARK: - Storage, next to config.json

    public static func fileURL(for config: VoicePolishConfig = .shared) -> URL {
        config.configFileURL.deletingLastPathComponent().appendingPathComponent("edit_habits.json")
    }
    public static func load(from url: URL = fileURL()) -> EditHabits {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(EditHabits.self, from: $0) } ?? EditHabits()
    }
    public func save(to url: URL = fileURL()) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

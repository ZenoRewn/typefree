// Author: Zeno Ren
import Foundation

/// 停顿留下的多余中文标点：连着的几个只留最强的一个，段首和文末的逗号、顿号去掉。
/// 只处理含逗号、顿号或分号的连续标点；「？！」「……」这类有意的写法不动。
enum PunctuationTidy {
    private static let weak: Set<Character> = ["，", "、", "；"]
    private static let strong: Set<Character> = ["。", "！", "？", "："]

    static func clean(_ text: String) -> String {
        var result = "", run: [Character] = []
        func flush() {
            guard !run.isEmpty else { return }
            defer { run = [] }
            guard run.contains(where: weak.contains) else { result += String(run); return }
            if let mark = run.first(where: strong.contains) { result.append(mark); return }
            if result.isEmpty || result.last?.isNewline == true { return }
            result.append(run.contains("；") ? "；" : run.contains("，") ? "，" : "、")
        }
        for character in text {
            if weak.contains(character) || strong.contains(character) { run.append(character) }
            else { flush(); result.append(character) }
        }
        if !run.allSatisfy(weak.contains) { flush() }
        return result
    }
}

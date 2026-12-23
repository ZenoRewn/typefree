import Foundation

/// 一条「听错 → 正确写法」
public struct LearnedCorrection: Hashable {
    public let target: String
    public let variant: String
    public init(target: String, variant: String) { self.target = target; self.variant = variant }
}

/// 对比修改前后的文字，提取术语纠正。
/// 从 HotWordsAutoLearner 移入核心包：输入框监控、手动纠正、历史挖掘共用同一套规则，并可测试。
public enum CorrectionExtractor {
    private struct Token {
        let text: String
        let range: Range<String.Index>
    }

    /// 修正词最短长度（允许单字纠正，如 "向"→"相"）
    private static let minCorrectionLength = 1
    /// 修正词最长长度（超过的不学，太长大概率已经是整句）
    private static let maxCorrectionLength = 12
    /// 提取差异时的最小上下文字符数：确保学到的替换有足够区分度
    private static let minContextLength = 2

    public static func corrections(original: String, edited: String, requireSoundAlike: Bool = true) -> [LearnedCorrection] {
        let originalTokens = tokenize(original)
        let editedTokens = tokenize(edited)
        // The comparison table grows with the product of both lengths; very long dictations are not worth it.
        guard originalTokens.count * editedTokens.count <= 1_000_000 else { return [] }

        let lcs = longestCommonSubsequence(
            originalTokens.map(\.text),
            editedTokens.map(\.text)
        )

        // 收集 raw diff 段：(oldSegment tokens, newSegment tokens, LCS 左侧锚点 index, 右侧锚点 index)
        struct RawDiff {
            let oldTokens: [Token]
            let newTokens: [Token]
            let leftAnchorOI: Int?  // LCS 锚点在 originalTokens 中的 index（左侧）
            let rightAnchorOI: Int? // 右侧锚点
            let leftAnchorNI: Int?
            let rightAnchorNI: Int?
        }

        var diffs: [RawDiff] = []
        var oi = 0, ni = 0, li = 0

        while li < lcs.count {
            let anchor = lcs[li]

            var oldSegment: [Token] = []
            while oi < originalTokens.count && originalTokens[oi].text != anchor {
                oldSegment.append(originalTokens[oi])
                oi += 1
            }

            var newSegment: [Token] = []
            while ni < editedTokens.count && editedTokens[ni].text != anchor {
                newSegment.append(editedTokens[ni])
                ni += 1
            }

            if !oldSegment.isEmpty || !newSegment.isEmpty {
                let leftOI = (li > 0 && oi > 0) ? oi - oldSegment.count - 1 : nil
                let leftNI = (li > 0 && ni > 0) ? ni - newSegment.count - 1 : nil
                diffs.append(RawDiff(
                    oldTokens: oldSegment, newTokens: newSegment,
                    leftAnchorOI: leftOI, rightAnchorOI: oi < originalTokens.count ? oi : nil,
                    leftAnchorNI: leftNI, rightAnchorNI: ni < editedTokens.count ? ni : nil
                ))
            }

            if oi < originalTokens.count { oi += 1 }
            if ni < editedTokens.count { ni += 1 }
            li += 1
        }

        // 尾部
        if oi < originalTokens.count || ni < editedTokens.count {
            let oldTail = oi < originalTokens.count ? Array(originalTokens[oi...]) : []
            let newTail = ni < editedTokens.count ? Array(editedTokens[ni...]) : []
            if !oldTail.isEmpty || !newTail.isEmpty {
                let leftOI = oi > 0 ? oi - 1 : nil
                let leftNI = ni > 0 ? ni - 1 : nil
                diffs.append(RawDiff(
                    oldTokens: oldTail, newTokens: newTail,
                    leftAnchorOI: leftOI, rightAnchorOI: nil,
                    leftAnchorNI: leftNI, rightAnchorNI: nil
                ))
            }
        }

        // 对每个 diff，扩展上下文使替换词有足够区分度
        var corrections: [LearnedCorrection] = []
        for diff in diffs {
            let rawOld = segmentText(from: diff.oldTokens, in: original)
            let rawNew = segmentText(from: diff.newTokens, in: edited)

            let oldTrimmed = rawOld.trimmingCharacters(in: .whitespacesAndNewlines)
            let newTrimmed = rawNew.trimmingCharacters(in: .whitespacesAndNewlines)

            guard !oldTrimmed.isEmpty, !newTrimmed.isEmpty else { continue }
            guard oldTrimmed != newTrimmed else { continue }

            // 扩展上下文：如果差异太短（如单字），向左/右拉入共同锚点使其有足够区分度
            var expandedOld = oldTrimmed
            var expandedNew = newTrimmed

            let diffCharCount = max(oldTrimmed.count, newTrimmed.count)
            if diffCharCount < minContextLength {
                // 向左扩展：拉入左侧共同锚点（如 "徐" + "向" → "徐向"）
                if let loi = diff.leftAnchorOI, let lni = diff.leftAnchorNI,
                   loi >= 0 && loi < originalTokens.count,
                   lni >= 0 && lni < editedTokens.count,
                   originalTokens[loi].text == editedTokens[lni].text {
                    let leftContext = originalTokens[loi].text
                    expandedOld = leftContext + expandedOld
                    expandedNew = leftContext + expandedNew
                }
                // 只有左边没有可用锚点时，才向右扩展
                if expandedOld.count == diffCharCount {
                    if let roi = diff.rightAnchorOI, let rni = diff.rightAnchorNI,
                       roi >= 0 && roi < originalTokens.count,
                       rni >= 0 && rni < editedTokens.count,
                       originalTokens[roi].text == editedTokens[rni].text {
                        let rightContext = originalTokens[roi].text
                        expandedOld = expandedOld + rightContext
                        expandedNew = expandedNew + rightContext
                    }
                }
            }

            if let correction = validateCorrection(old: expandedOld, new: expandedNew, requireSoundAlike: requireSoundAlike) {
                corrections.append(correction)
            }
        }

        return corrections
    }

    /// 严格验证一个替换是否可以作为术语纠正
    private static func validateCorrection(old: String, new: String, requireSoundAlike: Bool) -> LearnedCorrection? {
        let oldTrimmed = old.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTrimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)

        // 没变化
        guard newTrimmed != oldTrimmed else { return nil }

        // 新词为空（纯删除）不学
        guard !newTrimmed.isEmpty else { return nil }

        // 旧词为空（纯添加）不学
        guard !oldTrimmed.isEmpty else { return nil }

        // 长度限制
        guard oldTrimmed.count <= maxCorrectionLength else { return nil }
        guard newTrimmed.count >= minCorrectionLength else { return nil }
        guard newTrimmed.count <= maxCorrectionLength else { return nil }

        // 不学整句话，只学短术语
        guard !isSentenceLike(oldTrimmed), !isSentenceLike(newTrimmed) else { return nil }

        // 不学单个英文字母/数字，避免 k -> key 这类误伤
        guard !isSingleASCIIAlphaNumeric(oldTrimmed), !isSingleASCIIAlphaNumeric(newTrimmed) else { return nil }

        // 不学单个汉字的同音/形近替换（如 他→她、在→再、的→得）：做成全局替换很危险，
        // 容易把以后本来正确的字也一起改错。带上下文的（如 徐向→徐相）会扩展成多字，不受此限。
        guard !(isSingleCJKCharacter(oldTrimmed) && isSingleCJKCharacter(newTrimmed)) else { return nil }

        // 新旧长度比不能差太大
        let ratio = Double(max(newTrimmed.count, oldTrimmed.count)) / Double(max(1, min(newTrimmed.count, oldTrimmed.count)))
        guard ratio <= 5.0 else { return nil }

        // 不记录纯标点变化
        guard !isPurelyPunctuation(newTrimmed) else { return nil }
        guard !isPurelyPunctuation(oldTrimmed) else { return nil }

        // 不记录纯数字变化
        guard !isPurelyDigits(newTrimmed) else { return nil }
        guard !isPurelyDigits(oldTrimmed) else { return nil }

        // 读音不像的是在改内容（周四→周三），不是纠正听错
        if requireSoundAlike, !MishearingCheck.isLikelyMishearing(old: oldTrimmed, new: newTrimmed) { return nil }

        return LearnedCorrection(target: newTrimmed, variant: oldTrimmed)
    }

    private static func longestCommonSubsequence(_ a: [String], _ b: [String]) -> [String] {
        let m = a.count, n = b.count
        guard m > 0 && n > 0 else { return [] }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 1...m {
            for j in 1...n {
                if a[i-1] == b[j-1] {
                    dp[i][j] = dp[i-1][j-1] + 1
                } else {
                    dp[i][j] = max(dp[i-1][j], dp[i][j-1])
                }
            }
        }

        var result: [String] = []
        var i = m, j = n
        while i > 0 && j > 0 {
            if a[i-1] == b[j-1] {
                result.append(a[i-1])
                i -= 1; j -= 1
            } else if dp[i-1][j] > dp[i][j-1] {
                i -= 1
            } else {
                j -= 1
            }
        }

        return result.reversed()
    }

    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var currentEnglish = ""
        var currentEnglishStart: String.Index?

        var index = text.startIndex
        while index < text.endIndex {
            let char = text[index]
            if char.isASCII && (char.isLetter || char.isNumber) {
                if currentEnglishStart == nil {
                    currentEnglishStart = index
                }
                currentEnglish.append(char)
            } else {
                if !currentEnglish.isEmpty {
                    let start = currentEnglishStart ?? index
                    tokens.append(Token(text: currentEnglish, range: start..<index))
                    currentEnglish = ""
                    currentEnglishStart = nil
                }
                if !char.isWhitespace {
                    let nextIndex = text.index(after: index)
                    tokens.append(Token(text: String(char), range: index..<nextIndex))
                }
            }
            index = text.index(after: index)
        }
        if !currentEnglish.isEmpty {
            let start = currentEnglishStart ?? text.endIndex
            tokens.append(Token(text: currentEnglish, range: start..<text.endIndex))
        }

        return tokens
    }

    private static func segmentText(from tokens: [Token], in source: String) -> String {
        guard let first = tokens.first, let last = tokens.last else { return "" }
        return String(source[first.range.lowerBound..<last.range.upperBound])
    }

    private static func isPurelyPunctuation(_ text: String) -> Bool {
        let cjkPunc: Set<Character> = [
            "，", "。", "！", "？", "、", "；", "：",
            "\u{201C}", "\u{201D}", "\u{2018}", "\u{2019}",  // ""''
            "…", "—", "·"
        ]
        return text.allSatisfy { char in
            char.isPunctuation || char.isSymbol || char.isWhitespace || cjkPunc.contains(char)
        }
    }

    private static func isPurelyDigits(_ text: String) -> Bool {
        text.allSatisfy { $0.isNumber || $0.isWhitespace || ",.，。".contains($0) }
    }

    private static func isSentenceLike(_ text: String) -> Bool {
        if text.contains(where: { "。！？!?；;\n\r".contains($0) }) {
            return true
        }

        let commaCount = text.reduce(into: 0) { count, char in
            if "，,、：:".contains(char) {
                count += 1
            }
        }
        return commaCount >= 2
    }

    private static func isSingleASCIIAlphaNumeric(_ text: String) -> Bool {
        guard text.count == 1, let scalar = text.unicodeScalars.first else { return false }
        return CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII
    }

    /// 是否是单个 CJK 汉字（统一表意文字主区 / 扩展A / 兼容区）
    private static func isSingleCJKCharacter(_ text: String) -> Bool {
        guard text.count == 1, let scalar = text.unicodeScalars.first else { return false }
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0xF900...0xFAFF).contains(v)
    }
}

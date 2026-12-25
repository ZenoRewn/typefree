import Foundation

/// 语音口令：用户在一句话的开头或结尾说「用英文」「翻译成英文」「English」，本次输出英文。
/// 识别完全用程序规则，不交给模型「领会」：
/// 拿不准时当正文：漏认口令，用户一眼能看到、重说一遍就行；误认会把用户的话悄悄删掉。
/// - 只认句首和句尾，中间出现一律当正文；
/// - 口令和正文之间要有停顿，避免「用英文写信的人越来越少」「把这个 PPT 翻译成英文」这类正文被误认；
/// - 「把……，翻译成英文」是要翻译那个东西，「翻译成英文，然后……」是一串步骤的第一步，都是正文；
/// - 口令前面紧跟「不要 / 别 / 不用」等否定词的不算（「这段话不要翻译成英文」是正文）；
/// - 去掉口令后正文要有实质内容，只有口令的整句当正文。
public struct OutputLanguageCommand: Equatable {
    public enum Position: String { case leading, trailing }

    public let target: OutputLanguage
    public let position: Position
    public let matchedPhrase: String
    /// 去掉口令后的正文（已去掉口令旁边的标点）
    public let strippedText: String

    public static let configKey = OutputLanguage.commandEnabledConfigKey
    static let negations: [String] = ["不要", "别", "不用", "不能", "无需", "不需要", "不必", "不会", "没有", "不是", "不", "没"]
    /// 句首口令后面紧跟这些词 → 口令是一串步骤里的第一步，是正文
    static let nextSteps: [String] = ["然后", "接着", "再", "并", "同时", "最后", "之后", "而且", "另外", "还有"]
    static let notNextSteps: [String] = ["再次", "再见"]
    /// 正文至少要有这么多有意义的字符，否则整句当正文
    static let minimumContentCharacters = 3
    /// 句尾口令后面常带的语气词/客套（「用英文吧」「翻译成英文好吗」「用英文说」「in English please」），
    /// 匹配句尾时先剥掉这些再比对；只在剥完后紧邻的是口令时才算数，否则整句照旧按正文处理。
    static let trailingFillers: [String] = [
        "可以吗", "好吗", "好么", "行吗", "谢谢", "一下", "就行", "吧", "呗", "哦", "啊", "呀", "哈", "说", "please",
    ].sorted { $0.count > $1.count }

    public static func detect(in text: String, languages: [OutputLanguage] = OutputLanguage.builtin) -> OutputLanguageCommand? {
        let trimmed = trimEdges(text)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        // 句尾候选：原句，以及剥掉句尾语气词/客套后的句子（两者不同时才多一个候选）
        let withoutFillers = stripTrailingFillers(trimmed)
        let trailingCandidates: [String] = withoutFillers == trimmed ? [trimmed] : [trimmed, withoutFillers]
        var pairs: [(String, OutputLanguage)] = []
        for language in languages where language.enabled {
            for phrase in language.phrases {
                let p = phrase.trimmingCharacters(in: .whitespaces)
                if !p.isEmpty { pairs.append((p, language)) }
            }
        }
        pairs.sort { $0.0.count > $1.0.count }   // 长口令优先（"翻译成英文" 先于 "用英文"）

        for (phrase, language) in pairs {
            let p = phrase.lowercased()
            // 英文口令（English / in English）在英文句子里本来就是普通单词，空格不算停顿，必须有标点隔开
            let needsPunctuation = phrase.unicodeScalars.contains { isASCIILetter($0) }
            // 句尾（先试原句，再试剥掉语气词后的句子）
            for candidate in trailingCandidates where candidate.lowercased().hasSuffix(p) {
                let bodyEnd = candidate.index(candidate.endIndex, offsetBy: -phrase.count)
                let body = String(candidate[..<bodyEnd])
                if hasPause(endingWith: body, punctuationOnly: needsPunctuation), !isNegated(before: body),
                   !hasObjectToTranslate(body, phrase: phrase), let stripped = validBody(trimEdges(body)) {
                    return OutputLanguageCommand(target: language, position: .trailing, matchedPhrase: phrase, strippedText: stripped)
                }
            }
            // 句首：口令后面必须有停顿（中文口令：标点或空格；英文口令：标点）
            if lower.hasPrefix(p) {
                let afterStart = trimmed.index(trimmed.startIndex, offsetBy: phrase.count)
                let rest = String(trimmed[afterStart...])
                let boundaryOK = needsPunctuation
                    ? hasPunctuationBoundary(rest.unicodeScalars)
                    : (rest.unicodeScalars.first.map(isSeparator) ?? false)
                if boundaryOK, !startsWithNextStep(rest), let stripped = validBody(trimEdges(rest)) {
                    return OutputLanguageCommand(target: language, position: .leading, matchedPhrase: phrase, strippedText: stripped)
                }
            }
        }
        return nil
    }

    /// 正文说的就是口令要的语言：没有东西可翻译。只看文字种类，拿不准（如纯拉丁字母）返回 false。
    var bodyIsAlreadyInTarget: Bool { Self.writtenLanguage(of: strippedText) == target.id }

    // MARK: - 细节

    private static let separators = CharacterSet(charactersIn: "，。、！？；：,.!?;:\"“”‘’'()（）[]【】…—-~～ \t\n\r")

    static func isSeparator(_ scalar: UnicodeScalar) -> Bool { separators.contains(scalar) }
    static func isASCIILetter(_ scalar: UnicodeScalar) -> Bool { (65...90).contains(Int(scalar.value)) || (97...122).contains(Int(scalar.value)) }
    /// 跳过空白后，紧邻的第一个字符是标点
    static func hasPunctuationBoundary<S: Sequence>(_ scalars: S) -> Bool where S.Element == UnicodeScalar {
        for sc in scalars {
            if sc == " " || sc == "\t" { continue }
            return isSeparator(sc)
        }
        return false
    }

    /// 能当停顿的标点。不含顿号（「英文输出、日文输出」是并列）和引号括号（「改成“翻译成英文”」是引用）。
    private static let pauses = CharacterSet(charactersIn: "，。！？；：,.!?;:…—-~～\n\r")

    /// 正文末尾（口令之前）有没有停顿：有标点就算；只有空格时，前面是英文或数字的不算，那是中英文之间的排版空格
    static func hasPause(endingWith body: String, punctuationOnly: Bool) -> Bool {
        let tail = body.unicodeScalars.reversed().prefix(while: isSeparator)
        if tail.contains(where: pauses.contains) { return true }
        guard !punctuationOnly, !tail.isEmpty, tail.allSatisfy({ $0 == " " || $0 == "\t" }) else { return false }
        return body.unicodeScalars.dropLast(tail.count).last.map { !$0.isASCII } ?? false
    }

    /// 「翻译成 / 翻成 / 转成」需要一个对象；正文里已经用「把 / 帮我」交代了要处理什么，说的就是翻译它，不是翻译这句话
    static func hasObjectToTranslate(_ body: String, phrase: String) -> Bool {
        guard let verb = phrase.first, "翻译转".contains(verb) else { return false }
        return body.contains("把") || body.contains("帮我")
    }

    static func startsWithNextStep(_ rest: String) -> Bool {
        let body = trimEdges(rest)
        return nextSteps.contains { body.hasPrefix($0) } && !notNextSteps.contains { body.hasPrefix($0) }
    }

    /// 按文字种类判断主要语言，返回 zh / ja / ko；夹着几个汉字的英文句子不算中文
    static func writtenLanguage(of text: String) -> String? {
        var han = 0, kana = 0, hangul = 0, latinWords = 0, inWord = false
        for scalar in text.unicodeScalars {
            let isLatin = isASCIILetter(scalar)
            if isLatin, !inWord { latinWords += 1 }
            inWord = isLatin
            switch scalar.value {
            case 0x4E00...0x9FFF: han += 1
            case 0x3040...0x30FF: kana += 1
            case 0xAC00...0xD7AF: hangul += 1
            default: break
            }
        }
        guard han + kana + hangul > latinWords else { return nil }
        if hangul > 0 { return "ko" }
        return kana > 0 ? "ja" : "zh"
    }

    static func trimEdges(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.drop(while: isSeparator).reversed().drop(while: isSeparator).reversed()))
    }

    /// 反复剥掉句尾的语气词/客套及其旁边的标点（「用英文说吧。」→「用英文」）
    static func stripTrailingFillers(_ s: String) -> String {
        var current = trimEdges(s)
        while true {
            let lower = current.lowercased()
            guard let filler = trailingFillers.first(where: { lower.hasSuffix($0.lowercased()) }) else { return current }
            current = trimEdges(String(current.dropLast(filler.count)))
        }
    }

    /// 口令前面（去掉标点后）紧跟否定词 → 是正文，不是口令
    static func isNegated(before body: String) -> Bool {
        let tail = trimEdges(body)
        return negations.contains { tail.hasSuffix($0) }
    }

    /// 正文要有实质内容
    static func validBody(_ body: String) -> String? {
        let meaningful = body.unicodeScalars.filter { $0.properties.isAlphabetic || $0.properties.numericType != nil }.count
        return meaningful >= minimumContentCharacters ? body : nil
    }
}

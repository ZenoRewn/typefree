// Author: Zeno Ren
import Foundation

/// Points the tidying model at words in this transcript that may be misheard personal terms.
/// Only suspects are mentioned, so most requests carry no extra instructions and context decides.
public enum VocabularyHints {
    static let limit = 6

    /// - words: the user's vocabulary.
    /// - observed: corrections the user made before, including ones seen only once so far.
    public static func find(in text: String, words: [String], observed: [LearnedCorrection]) -> [LearnedCorrection] {
        let text = String(text.prefix(4_000))
        guard !text.isEmpty, !(words.isEmpty && observed.isEmpty) else { return [] }
        let known = Set(words.map { $0.lowercased() })
        let runs = latinRuns(in: text)
        lazy var han = syllableRuns(in: text)
        var result: [LearnedCorrection] = []
        func add(_ variant: String, _ target: String) {
            guard result.count < limit, variant != target, !result.contains(where: { $0.variant == variant }) else { return }
            result.append(LearnedCorrection(target: target, variant: variant))
        }

        for word in words where text.range(of: word, options: .caseInsensitive) == nil {
            if word.allSatisfy(MishearingCheck.isHan) {
                guard word.count >= 2 else { continue }
                let target = word.map(Syllable.init)
                search: for run in han where run.count >= target.count {
                    for start in 0...(run.count - target.count) {
                        let window = run[start..<(start + target.count)]
                        if zip(window, target).allSatisfy({ $0.soundsLike($1) }) {
                            add(String(window.map(\.character)), word); break search
                        }
                    }
                }
            } else if !word.contains(where: MishearingCheck.isHan) {
                let letters = SoundAlike.letters(word)
                guard letters.count >= SoundAlike.minLetters else { continue }
                let size = max(1, latinRuns(in: word).reduce(0) { $0 + $1.count })
                search: for run in runs {
                    for count in 1...(size + 1) where run.count >= count {
                        for start in 0...(run.count - count) {
                            let window = run[start..<(start + count)]
                            let heard = String(text[window.first!.lowerBound..<window.last!.upperBound])
                            let spoken = SoundAlike.letters(heard)
                            guard !known.contains(heard.lowercased()),
                                  spoken == letters || SoundAlike.isNearMiss(spoken, letters) else { continue }
                            add(heard, word); break search
                        }
                    }
                }
            }
        }
        for correction in observed {
            guard let range = text.range(of: correction.variant, options: .caseInsensitive), isWholeWord(range, in: text) else { continue }
            add(String(text[range]), correction.target)
        }
        return result
    }

    public static func promptSection(_ hints: [LearnedCorrection]) -> String? {
        guard !hints.isEmpty else { return nil }
        return """


        ## 本次转写里可能听错的词
        \(hints.map { "- 「\($0.variant)」可能是「\($0.target)」" }.joined(separator: "\n"))
        上下文说得通才改成后者，否则保持原词；其余整理规则照常执行。
        """
    }

    // MARK: - Details

    private struct Syllable {
        let character: Character
        let sound: String
        let initial: String
        let core: String
        init(_ character: Character) {
            self.character = character
            sound = MishearingCheck.pinyin(of: character)
            let parts = MishearingCheck.split(sound)
            initial = parts.initial
            core = MishearingCheck.finalCore(parts.final)
        }
        func soundsLike(_ other: Syllable) -> Bool {
            if character == other.character { return true }
            guard sound == other.sound || (core == other.core && (initial == other.initial
                || MishearingCheck.similarInitials.contains { $0.contains(initial) && $0.contains(other.initial) })) else { return false }
            return !MishearingCheck.meaningfulHomophones.contains { $0.contains(character) && $0.contains(other.character) }
        }
    }

    private static func syllableRuns(in text: String) -> [[Syllable]] {
        var known: [Character: Syllable] = [:]
        return text.split(whereSeparator: { !MishearingCheck.isHan($0) }).map { run in
            run.map { character in
                if let syllable = known[character] { return syllable }
                let syllable = Syllable(character)
                known[character] = syllable
                return syllable
            }
        }
    }

    /// Latin words grouped into runs that are separated by nothing but spaces.
    private static func latinRuns(in text: String) -> [[Range<String.Index>]] {
        var runs: [[Range<String.Index>]] = [[]]
        var start: String.Index?
        func close(at index: String.Index) { if let begin = start { runs[runs.count - 1].append(begin..<index); start = nil } }
        for index in text.indices {
            let character = text[index]
            if character.isASCII, character.isLetter || character.isNumber { if start == nil { start = index }; continue }
            close(at: index)
            if character != " ", !runs[runs.count - 1].isEmpty { runs.append([]) }
        }
        close(at: text.endIndex)
        return runs.filter { !$0.isEmpty }
    }

    private static func isWholeWord(_ range: Range<String.Index>, in text: String) -> Bool {
        func latin(_ character: Character?) -> Bool { character.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false }
        let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : nil
        let after = range.upperBound < text.endIndex ? text[range.upperBound] : nil
        return !(latin(text[range].first) && latin(before)) && !(latin(text[range].last) && latin(after))
    }
}

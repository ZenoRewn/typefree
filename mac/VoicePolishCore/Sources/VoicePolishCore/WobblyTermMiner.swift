// Author: Zeno Ren
import Foundation

/// Finds the personal terms speech recognition gets right only some of the time.
///
/// Frequent words alone are poor evidence: a term that is always recognised gains nothing from the
/// vocabulary, and one that is always misheard would teach the mistake. A term qualifies when the
/// history shows both spellings: the tidying step keeps repairing it, or a rarer near-miss exists.
public enum WobblyTermMiner {
    public struct Sample {
        public let asr: String
        public let output: String
        public init(asr: String, output: String) { self.asr = asr; self.output = output }
    }

    static let minLatinRepairs = 2
    static let minHanRepairs = 3
    static let minRecords = 3

    public static func terms(from samples: [Sample], existingLowercased: Set<String>, dismissedLowercased: Set<String> = [],
                             capacity: Int, isCommonWord: (String) -> Bool) -> [String] {
        guard capacity > 0 else { return [] }
        let existing = existingLowercased.map { SoundAlike.letters($0) }.filter { !$0.isEmpty }
        func allowed(_ term: String) -> Bool {
            let key = term.lowercased()
            guard !existingLowercased.contains(key), !dismissedLowercased.contains(key) else { return false }
            let words = VocabularyMiner.latinTokens(in: term, minLength: 1, maxLength: 40).map { $0.lowercased() }
            if !words.isEmpty, words.allSatisfy({ isCommonWord($0) || VocabularyMiner.stopwords.contains($0) }) { return false }
            let letters = SoundAlike.letters(term)
            return !existing.contains { $0 != letters && SoundAlike.isNearMiss($0, letters) }
        }

        var evidence: [String: (forms: [String: Int], count: Int)] = [:]
        func add(_ term: String, count: Int) {
            var entry = evidence[term.lowercased()] ?? ([:], 0)
            entry.forms[term, default: 0] += count
            entry.count += count
            evidence[term.lowercased()] = entry
        }

        // 1. Terms the tidying step repaired in several separate recordings.
        var repairs: [String: Int] = [:]
        for sample in samples where sample.asr != sample.output {
            let targets = Set(CorrectionExtractor.corrections(original: sample.asr, edited: sample.output)
                .filter { !existingLowercased.contains($0.variant.lowercased()) }.map(\.target))
            for target in targets { repairs[target, default: 0] += 1 }
        }
        for (target, count) in repairs {
            let needed = target.contains(where: MishearingCheck.isHan) ? minHanRepairs : minLatinRepairs
            if count >= needed, allowed(target) { add(target, count: count) }
        }

        // 2. Names with one usual spelling and rarer near-misses.
        var records: [String: (forms: [String: Int], count: Int)] = [:]
        var tidied: [String: Int] = [:]   // recordings whose tidied text contains the word
        for sample in samples {
            for word in Set(VocabularyMiner.latinTokens(in: sample.output, minLength: SoundAlike.minLetters, maxLength: 24).map { $0.lowercased() }) {
                tidied[word, default: 0] += 1
            }
            var seen = Set<String>()
            for text in [sample.output, sample.asr] {
                for token in VocabularyMiner.latinTokens(in: text, minLength: SoundAlike.minLetters, maxLength: 24)
                where seen.insert(token.lowercased()).inserted {
                    var entry = records[token.lowercased()] ?? ([:], 0)
                    entry.forms[token, default: 0] += 1
                    entry.count += 1
                    records[token.lowercased()] = entry
                }
            }
        }
        for (key, entry) in records where entry.count >= minRecords {
            let form = VocabularyMiner.canonicalForm(of: entry.forms)
            guard form.contains(where: { $0.isUppercase || $0.isNumber }), allowed(form) else { continue }
            let letters = SoundAlike.letters(key)
            let misses = records.filter { other, value in
                value.count < entry.count && !isCommonWord(other) && SoundAlike.isNearMiss(SoundAlike.letters(other), letters)
            }
            if !misses.isEmpty { add(form, count: misses.values.reduce(0) { $0 + $1.count }) }
        }

        // 3. Of several near spellings only the one used most may be learned, whichever way it was found.
        // Counted in tidied texts: a term misheard every time occurs there only in its repaired form.
        let dominant = evidence.filter { key, _ in
            let letters = SoundAlike.letters(key), count = tidied[key] ?? 0
            return !tidied.contains { other, value in
                (value > count || (value == count && other < key)) && !isCommonWord(other)
                    && SoundAlike.isNearMiss(SoundAlike.letters(other), letters)
            }
        }
        return dominant.values
            .map { (term: VocabularyMiner.canonicalForm(of: $0.forms), count: $0.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.term < $1.term }
            .prefix(capacity).map(\.term)
    }
}

/// Closeness of two Latin spellings, stricter than `MishearingCheck`: it compares arbitrary words
/// from a text, not a pair the user or the tidying step already linked.
enum SoundAlike {
    static let minLetters = 4
    private static let inflections: Set<String> = ["s", "es", "d", "ed", "r", "er", "ing", "ly"]

    static func letters(_ text: String) -> String {
        text.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func isNearMiss(_ a: String, _ b: String) -> Bool {
        guard a != b, a.first == b.first, min(a.count, b.count) >= minLetters,
              a.filter(\.isNumber) == b.filter(\.isNumber), abs(a.count - b.count) <= max(a.count, b.count) / 3 else { return false }
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        if long.hasPrefix(short), inflections.contains(String(long.dropFirst(short.count))) { return false }
        return Double(MishearingCheck.editDistance(Array(a), Array(b))) / Double(max(a.count, b.count)) <= 0.34
    }
}

// Author: Zeno Ren
import Foundation

public enum TextGenerationTask: String { case polish, translation, answer }

public struct TokenUsage: Codable, Equatable {
    public let input: Int
    public let output: Int
    public init(input: Int = 0, output: Int = 0) { self.input = input; self.output = output }

    static func parse(_ object: Any?) -> TokenUsage {
        let usage = object as? [String: Any] ?? [:]
        return TokenUsage(input: usage["prompt_tokens"] as? Int ?? usage["input_tokens"] as? Int ?? 0,
                          output: usage["completion_tokens"] as? Int ?? usage["output_tokens"] as? Int ?? 0)
    }
}

public struct TextGenerationResult {
    public let text: String
    public let usage: TokenUsage
    public let attempts: Int
    public let elapsedMilliseconds: Int
    public init(text: String, usage: TokenUsage = TokenUsage(), attempts: Int = 1, elapsedMilliseconds: Int = 0) {
        self.text = text; self.usage = usage; self.attempts = attempts; self.elapsedMilliseconds = elapsedMilliseconds
    }
}

public struct TranscriptionResult {
    public enum Completeness { case complete, incomplete }
    public let text: String
    public let completeness: Completeness
    public let requestID: String?
    public let usage: TokenUsage
    public let attempts: Int
    public let elapsedMilliseconds: Int
    public init(text: String, completeness: Completeness = .complete, requestID: String? = nil, usage: TokenUsage = TokenUsage(), attempts: Int = 1, elapsedMilliseconds: Int = 0) {
        self.text = text; self.completeness = completeness; self.requestID = requestID; self.usage = usage
        self.attempts = attempts; self.elapsedMilliseconds = elapsedMilliseconds
    }
}

public struct IncompleteTranscriptionError: LocalizedError {
    public let partialResult: TranscriptionResult
    public let underlying: Error
    public var errorDescription: String? { "录音末段识别失败，结果不完整：\(underlying.localizedDescription)" }
}

public protocol AIRequestCancelling: AnyObject { func cancel() }

public protocol TextGenerating {
    @discardableResult
    func generate(task: TextGenerationTask, messages: [[String: String]], onPartial: ((String) -> Void)?,
                  completion: @escaping (Result<TextGenerationResult, Error>) -> Void) -> AIRequestCancelling?
}

public protocol FileTranscribing {
    @discardableResult
    func transcribe(samples: [Float], sampleRate: Int,
                    completion: @escaping (Result<TranscriptionResult, Error>) -> Void) -> AIRequestCancelling?
}

/// Chunk boundaries are pause boundaries, not word continuations. Keep CJK adjacency,
/// but restore whitespace between Latin words/numbers and after English punctuation.
enum TranscriptJoiner {
    static func join(_ parts: [String]) -> String {
        parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.reduce("") { left, right in
                guard let last = left.last, let first = right.first else { return left + right }
                let punctuation = ".,!?;:".contains(last) && left.contains(where: isLatinLetter)
                let space = isLatinOrNumber(first) && (isLatinOrNumber(last) || punctuation)
                return left + (space ? " " : "") + right
            }
    }

    private static func isLatinLetter(_ c: Character) -> Bool {
        c.isLetter && c.unicodeScalars.allSatisfy { $0.value < 0x250 }
    }
    private static func isLatinOrNumber(_ c: Character) -> Bool { isLatinLetter(c) || c.isNumber }
}

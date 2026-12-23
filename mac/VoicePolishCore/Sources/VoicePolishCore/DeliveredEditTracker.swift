// Author: Zeno Ren
import Foundation

/// Follows one delivered text while the user edits it, and keeps the last version that still was
/// that text. Sending clears the field and the next message may appear in it; neither is an edit.
public struct DeliveredEditTracker {
    public enum Observation: Equatable { case unchanged, edited, gone }

    public let delivered: String
    /// The text as the user left it; equals `delivered` when nothing was changed.
    public private(set) var finalText: String
    public var wasEdited: Bool { finalText != delivered }

    public init(delivered: String) {
        self.delivered = delivered
        finalText = delivered
    }

    public mutating func observe(_ segment: String) -> Observation {
        let current = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        if current == delivered.trimmingCharacters(in: .whitespacesAndNewlines) {
            finalText = delivered
            return .unchanged
        }
        guard Self.similarity(delivered, current) >= 0.5 else { return .gone }
        finalText = segment
        return .edited
    }

    /// Share of characters both texts have in common, regardless of order. Linear, so it can run on every poll.
    static func similarity(_ a: String, _ b: String) -> Double {
        let first = a.filter { !$0.isWhitespace }, second = b.filter { !$0.isWhitespace }
        guard !first.isEmpty, !second.isEmpty else { return 0 }
        var counts: [Character: Int] = [:]
        for character in first { counts[character, default: 0] += 1 }
        var common = 0
        for character in second where counts[character, default: 0] > 0 { counts[character]! -= 1; common += 1 }
        return Double(2 * common) / Double(first.count + second.count)
    }
}

// Author: Zeno Ren
import Foundation

public enum RecentTranscriptionResults {
    public struct Item: Equatable {
        public let id: String
        public let time: String
        public let text: String
        /// 识别原文；和输出一样时为 nil。
        public let original: String?
        /// 当时正在使用的 App。
        public let app: String
        public var preview: String {
            let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return String(line.prefix(48)) + (line.count > 48 ? "…" : "")
        }
    }

    /// Input order is newest first. Preview truncation never alters copied text.
    public static func select<S: Sequence>(from entries: S, retention: AIPolisher.HistoryRetention,
                                           now: Date = Date()) -> [Item] where S.Element == AIPolisher.PolishLog {
        var result: [Item] = []
        for entry in entries {
            guard AIPolisher.shouldKeepPolishLog(entry, retention: retention, now: now), !entry.isAsk,
                  !entry.asr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !entry.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let original = entry.asr.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(Item(id: entry.id ?? "\(entry.time)-\(result.count)", time: entry.time, text: entry.output,
                               original: original == entry.output.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : original,
                               app: entry.app))
            if result.count == 5 { break }
        }
        return result
    }

    /// Call on a utility queue, never from a menu tracking callback. Reuses the
    /// encrypted history and its lock; only the newest usable entries are decoded.
    public static func load(from url: URL, retention: AIPolisher.HistoryRetention) -> [Item] {
        guard retention != .off else { return [] }
        return HistoryFileLock.withLock {
            guard let content = try? String(contentsOf: url, encoding: .utf8) else { return [] }
            let encryptor = HistoryCrypto.defaultEncryptor()
            let entries = content.split(separator: "\n").reversed().lazy.compactMap {
                HistoryCrypto.decodeLine(String($0), enc: encryptor)
            }
            return select(from: entries, retention: retention)
        }
    }

    public static func isCurrent(_ item: Item, retention: AIPolisher.HistoryRetention, now: Date = Date()) -> Bool {
        let entry = AIPolisher.PolishLog(time: item.time, app: "", asr: item.text, output: item.text,
                                       duration_ms: 0, input_tokens: 0, output_tokens: 0)
        return AIPolisher.shouldKeepPolishLog(entry, retention: retention, now: now)
    }
}

extension AIPolisher {
    public static let historyDidChangeNotification = Notification.Name("voicePolishHistoryDidChange")

    public static func notifyHistoryChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: historyDidChangeNotification, object: nil)
        }
    }
}

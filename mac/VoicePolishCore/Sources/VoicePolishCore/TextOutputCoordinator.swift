// Author: Zeno Ren
#if os(macOS)
import AppKit

/// Owns only this writer's temporary clipboard writes. Snapshots retain all item
/// types, and overlapping writes inherit the original user's snapshot. macOS does
/// not provide a cross-process compare-and-swap operation on the pasteboard.
@MainActor
public final class PasteboardTransactionWriter {
    public struct Token: Equatable { fileprivate let id = UUID() }
    private struct Pending {
        let token: Token
        let changeCount: Int
        let original: [NSPasteboardItem]
    }
    private let pasteboard: NSPasteboard
    private var pending: Pending?

    public init(pasteboard: NSPasteboard) { self.pasteboard = pasteboard }

    /// A token also signals a successful permanent write, but cannot restore it.
    @discardableResult
    public func write(_ text: String, restorePrevious: Bool) -> Token? {
        let original: [NSPasteboardItem]
        if let pending, pending.changeCount == pasteboard.changeCount {
            original = pending.original
        } else {
            original = (pasteboard.pasteboardItems ?? []).map { item in
                let copy = NSPasteboardItem()
                for type in item.types {
                    if let data = item.data(forType: type) { copy.setData(data, forType: type) }
                }
                return copy
            }
        }
        pending = nil
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            pasteboard.clearContents()
            if !original.isEmpty { pasteboard.writeObjects(original) }
            return nil
        }
        let token = Token()
        if restorePrevious {
            pending = Pending(token: token, changeCount: pasteboard.changeCount, original: original)
        }
        return token
    }

    public func keep(_ token: Token) {
        if pending?.token == token { pending = nil }
    }

    @discardableResult
    public func restore(_ token: Token) -> Bool {
        guard let snapshot = pending, snapshot.token == token else { return false }
        pending = nil
        guard pasteboard.changeCount == snapshot.changeCount else { return false }
        pasteboard.clearContents()
        return snapshot.original.isEmpty || pasteboard.writeObjects(snapshot.original)
    }
}

/// Schedules and validates a paste immediately before touching the clipboard.
/// `pastePosted` means key events were posted, not that the receiving editor
/// acknowledged them. All dependencies run on the main actor.
@MainActor
public final class TextOutputCoordinator {
    public enum Result: Equatable {
        case pastePosted, copiedOnlyNeedsAccessibility, copiedOnlyTargetChanged
        case copiedOnlyPasteUnavailable, cancelled, copyFailed
    }
    public enum Readiness { case ready, needsAccessibility, targetChanged }
    public typealias Scheduler = (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private let writer: PasteboardTransactionWriter
    private let schedule: Scheduler

    public init(pasteboard: NSPasteboard = .general, schedule: @escaping Scheduler = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }) {
        writer = PasteboardTransactionWriter(pasteboard: pasteboard)
        self.schedule = schedule
    }

    public func deliver(_ text: String, isValid: @escaping () -> Bool,
                        readiness: @escaping () -> Readiness,
                        postPaste: @escaping () -> Bool,
                        completion: @escaping (Result) -> Void) {
        var started = false
        schedule(0.03) { [self] in
            guard !started else { return }
            started = true
            guard !text.isEmpty, isValid() else { completion(.cancelled); return }
            let state = readiness()
            guard let token = writer.write(text, restorePrevious: state == .ready) else {
                completion(.copyFailed)
                return
            }
            switch state {
            case .needsAccessibility: completion(.copiedOnlyNeedsAccessibility)
            case .targetChanged: completion(.copiedOnlyTargetChanged)
            case .ready:
                guard postPaste() else {
                    writer.keep(token)
                    completion(.copiedOnlyPasteUnavailable)
                    return
                }
                schedule(0.2) { [writer] in writer.restore(token) }
                completion(.pastePosted)
            }
        }
    }
}
#endif

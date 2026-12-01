// Author: Zeno Ren
import Foundation

/// Owned by the UI thread. A session survives normal completion so that queued
/// delivery/learning can validate it; starting again or cancelling invalidates it.
public struct OutputSessionState {
    public private(set) var id: UUID?
    private var finalized = false

    public init() {}

    @discardableResult
    public mutating func begin() -> UUID {
        let next = UUID()
        id = next
        finalized = false
        return next
    }

    public mutating func invalidate() { id = nil; finalized = false }
    public func matches(_ session: UUID) -> Bool { id == session }
    public func acceptsUpdates(for session: UUID) -> Bool { matches(session) && !finalized }

    public mutating func claimFinalization(for session: UUID) -> Bool {
        guard acceptsUpdates(for: session) else { return false }
        finalized = true
        return true
    }
}

// Author: Zeno Ren
import Foundation
import CryptoKit

/// UI-owned, in-memory evidence from explicit connection probes. Configuration
/// presence is not connectivity evidence; no credentials or responses persist.
public final class ConnectionCheckStore {
    public struct Token: Equatable {
        fileprivate let id = UUID()
        fileprivate let scope: String
        fileprivate let fingerprint: String
    }
    public struct Record {
        public let succeeded: Bool
        public let checkedAt: Date
        fileprivate let fingerprint: String
    }
    private var active: [String: Token] = [:]
    private var records: [String: Record] = [:]

    public init() {}

    public static func fingerprint(_ configuration: [String: String]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: configuration, options: [.sortedKeys])) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public func begin(scope: String, fingerprint: String) -> Token {
        let token = Token(scope: scope, fingerprint: fingerprint)
        active[scope] = token
        return token
    }

    @discardableResult
    public func complete(_ token: Token, currentFingerprint: String, succeeded: Bool, now: Date = Date()) -> Bool {
        guard active[token.scope] == token else { return false }
        active[token.scope] = nil
        guard token.fingerprint == currentFingerprint else { return false }
        records[token.scope] = Record(succeeded: succeeded, checkedAt: now, fingerprint: currentFingerprint)
        return true
    }

    /// Another identity was chosen: finished and running probes no longer say anything about it.
    public func reset() { active.removeAll(); records.removeAll() }

    public func record(for scope: String, fingerprint: String) -> Record? {
        guard let record = records[scope], record.fingerprint == fingerprint else { return nil }
        return record
    }
}

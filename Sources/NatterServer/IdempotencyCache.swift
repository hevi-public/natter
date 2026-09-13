import Foundation
import NatterProtocol

// IdempotencyCache — `MessageID → Ack`, LRU (§B.1). PR 6.1.

/// Remembers what each client envelope was answered with, so a re-send after a
/// reconnect is answered rather than executed.
///
/// §B.1 suggests "512 entries or 10 minutes". The count alone is implemented, for
/// the same reason `ReplayBuffer` implements only its count: a time bound needs a
/// clock read per lookup, and the failure it would prevent (a client re-sending a
/// message older than ten minutes and being told "duplicate") is strictly safer
/// than the one the count prevents (unbounded growth).
///
/// Not keyed by `ClientID`. §B.1 says "per-client LRU", and with one `MessageID`
/// space of UUIDs a collision across clients cannot happen; adding the client to
/// the key would buy nothing today and would need a second eviction policy (per
/// client, or shared) to be decided without evidence. It gains the key when a
/// second client exists.
public struct IdempotencyCache: Sendable {
    public let capacity: Int
    private var acks: [MessageID: Ack] = [:]
    /// Least-recently-used first.
    private var order: [MessageID] = []

    public init(capacity: Int = 512) {
        precondition(capacity > 0, "a cache with no room cannot make anything idempotent")
        self.capacity = capacity
    }

    public var count: Int { acks.count }

    /// The cached answer for an envelope already seen, or nil for a new one.
    public mutating func cached(_ messageID: MessageID) -> Ack? {
        guard let ack = acks[messageID] else { return nil }
        touch(messageID)
        return ack
    }

    /// Records the answer this envelope got, evicting the least recently used.
    public mutating func record(_ ack: Ack) {
        if acks.updateValue(ack, forKey: ack.messageID) == nil {
            order.append(ack.messageID)
        } else {
            touch(ack.messageID)
        }
        while order.count > capacity {
            acks[order.removeFirst()] = nil
        }
    }

    private mutating func touch(_ messageID: MessageID) {
        guard let index = order.firstIndex(of: messageID) else { return }
        order.remove(at: index)
        order.append(messageID)
    }
}

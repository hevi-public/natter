import Foundation
import NatterProtocol

// ReplayBuffer — the bounded ring a late subscriber catches up from (§B.5).
// PR 6.1.

/// A bounded, in-memory ring of stamped envelopes, oldest first.
///
/// Sizing: §B.5's default is "4 000 events or 10 minutes, whichever is smaller".
/// Only the count is implemented. A time bound needs a clock read on every append
/// to be honest, and it would drop events a subscriber could still have been
/// served — the count alone is what makes the ring BOUNDED, which is the property
/// the fallback to `snapshot` exists for. Plan §6 risk 2 ("measure before
/// sizing") is the reason not to invent a second limit before anything has been
/// measured.
///
/// Coalescing of consecutive `replyDelta`s on append is offered by §B.5 and is
/// NOT done here, for a reason the note in the plan could not see: a merged pair
/// would have to keep one of the two `Seq`s, and then `events(after:)` would
/// return a set of envelopes whose sequence numbers have a hole in them. A client
/// whose cursor landed in that hole could not tell "already applied" from
/// "dropped". Coalescing belongs where the gap is invisible — in the fan-out to a
/// slow subscriber, which is a thing to build when a subscriber is observed to be
/// slow.
///
/// **The display byte budget** (ADR 0019 item 8, natter#206 phase B,
/// 2026-10-03). A canvas `show` carries up to 240 KiB of agent data, so a ring
/// counted only in envelopes could hold about 1 GiB of it. The `data` of the
/// retained `show` envelopes is therefore capped at `displayDataBudget` bytes
/// in total (encoded size, `JSONValue.encodedByteCount`). An append that goes
/// over it replaces the OLDEST retained `show`s with `showElided` — same
/// envelope, same `Seq`, same panel, template and title, no data — until it
/// fits. Elided rather than dropped, for the reason above: a dropped envelope
/// would be a hole in `events(after:)`. Worst case: the budget in payload
/// plus `capacity` small envelopes.
public struct ReplayBuffer: Sendable {
    /// §B.5's default.
    public static let defaultCapacity = 4_000
    /// ADR 0019 item 8's budget for retained `show` data: 8 MiB.
    public static let defaultDisplayDataBudget = 8 * 1024 * 1024

    public let capacity: Int
    public let displayDataBudget: Int
    /// Oldest first.
    public private(set) var entries: [ServerEnvelope] = []
    /// `show` data bytes each entry still holds, aligned with `entries`; 0 for every other envelope.
    private var dataBytes: [Int] = []
    /// The sum of `dataBytes`: retained `show` data, never above `displayDataBudget` after an append.
    public private(set) var retainedDisplayDataBytes = 0

    public init(capacity: Int = defaultCapacity, displayDataBudget: Int = defaultDisplayDataBudget) {
        precondition(capacity > 0, "a ring with no room cannot serve any cursor")
        self.capacity = capacity
        self.displayDataBudget = displayDataBudget
    }

    /// The oldest `Seq` still in the ring, nil while it is empty.
    public var oldest: Seq? { entries.first?.seq }
    /// The newest `Seq` in the ring, nil while it is empty.
    public var newest: Seq? { entries.last?.seq }

    /// Appends a stamped envelope, dropping the oldest when full.
    ///
    /// Only sequenced envelopes belong here: an `ack` is a reply to one client and
    /// a lease change is about one device, and replaying either to a late
    /// subscriber would be telling it about somebody else's session.
    public mutating func append(_ envelope: ServerEnvelope) {
        precondition(envelope.seq != nil, "only a sequenced envelope can be replayed")
        let bytes = Self.showDataBytes(envelope)
        entries.append(envelope)
        dataBytes.append(bytes)
        retainedDisplayDataBytes += bytes
        if entries.count > capacity {
            let overflow = entries.count - capacity
            retainedDisplayDataBytes -= dataBytes.prefix(overflow).reduce(0, +)
            entries.removeFirst(overflow)
            dataBytes.removeFirst(overflow)
        }
        elideOldestShowData()
    }

    /// Elides retained `show`s, oldest first, until their data fits the budget.
    private mutating func elideOldestShowData() {
        var index = 0
        while retainedDisplayDataBytes > displayDataBudget, index < entries.count {
            if dataBytes[index] > 0, let elided = Self.elided(entries[index]) {
                entries[index] = elided
                retainedDisplayDataBytes -= dataBytes[index]
                dataBytes[index] = 0
            }
            index += 1
        }
    }

    /// The encoded size of a `show`'s data; 0 for anything else.
    static func showDataBytes(_ envelope: ServerEnvelope) -> Int {
        guard case .display(_, .show(_, let data, _)) = envelope.body else { return 0 }
        return (try? data.encodedByteCount()) ?? 0
    }

    /// The same envelope with its `show` data replaced by `showElided`.
    static func elided(_ envelope: ServerEnvelope) -> ServerEnvelope? {
        guard case .display(let panel, .show(let template, _, let title)) = envelope.body else { return nil }
        return ServerEnvelope(
            seq: envelope.seq, sessionSeq: envelope.sessionSeq, conversationID: envelope.conversationID,
            at: envelope.at, body: .display(panel, .showElided(template: template, title: title)))
    }

    /// Everything after `cursor`, or nil when the cursor is too old to be served
    /// — which is the server's signal to send a `snapshot` instead.
    ///
    /// "Too old" is precisely `cursor < oldest - 1`: a cursor equal to the event
    /// just before the ring's head is servable, because everything after it is
    /// still here. A cursor AHEAD of the ring is served an empty list rather than
    /// a snapshot: it has seen more than the server has, which only happens to a
    /// client holding a cursor from a previous server process, and a snapshot is
    /// the wrong answer to "you are ahead" — `nil` would make it one.
    public func events(after cursor: Seq?) -> [ServerEnvelope]? {
        guard let cursor else { return nil }        // no cursor: snapshot
        guard let oldest else { return [] }         // empty ring: nothing to catch up on
        guard cursor.rawValue + 1 >= oldest.rawValue else { return nil }
        return entries.filter { ($0.seq?.rawValue ?? 0) > cursor.rawValue }
    }
}

import Foundation

// MARK: - Identity and ordering (plan §1.3, target-architecture §B.1)

/// The identity of one input → output pair; the transcript, approvals,
/// artifacts and tool activity all hang off it. A user turn and its
/// assistant reply share one `ExchangeID` (today they are two unrelated
/// `UUID`s — ChatEngine.swift's `currentUserTurnID`/`currentAssistantTurnID`
/// — which this replaces once the pivot lands). Client-generated.
///
/// PR 2.1 (plan §3): added ahead of anything using it, so the identity
/// vocabulary exists before the types that will carry it. Nothing
/// constructs or stores one yet.
public struct ExchangeID: Hashable, Codable, Sendable {
    public let rawValue: UUID
    public init(rawValue: UUID = UUID()) { self.rawValue = rawValue }
}

/// The identity of one conversation.
public struct ConversationID: Hashable, Codable, Sendable {
    public let rawValue: UUID
    public init(rawValue: UUID = UUID()) { self.rawValue = rawValue }
}

/// Stable per-install client identity, persisted by the client.
public struct ClientID: Hashable, Codable, Sendable {
    public let rawValue: UUID
    public init(rawValue: UUID = UUID()) { self.rawValue = rawValue }
}

/// The idempotency key for one client envelope. The server keeps a
/// per-client LRU of `MessageID → Ack` and answers a repeat with the cached
/// ack rather than re-executing.
public struct MessageID: Hashable, Codable, Sendable {
    public let rawValue: UUID
    public init(rawValue: UUID = UUID()) { self.rawValue = rawValue }
}

/// Server-scoped identity for a pending tool-permission ask; wraps the
/// harness's own request id (a `String`, not a `UUID` — the harness
/// assigns it, not us).
public struct ApprovalID: Hashable, Codable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// A held audio lease's token (target-architecture §D.3).
public struct LeaseToken: Hashable, Codable, Sendable {
    public let rawValue: UUID
    public init(rawValue: UUID = UUID()) { self.rawValue = rawValue }
}

/// A per-conversation sequence number for replayable transcript events.
/// Strictly increasing; a client can ask to replay from the last `Seq` it saw.
public struct Seq: Comparable, Codable, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static func < (lhs: Seq, rhs: Seq) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A session-level sequence number (conversation list, lease changes) —
/// a separate space from `Seq` so conversation replay and session-level
/// replay never interleave.
public struct SessionSeq: Comparable, Codable, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static func < (lhs: SessionSeq, rhs: SessionSeq) -> Bool { lhs.rawValue < rhs.rawValue }
}

// MARK: - Placeholders filled in by later phases
//
// `Artifact`/`ArtifactID` — a typed reference to something the agent produced,
// present ahead of a producer per target-architecture §D.6 — were removed
// 2026-09-17 (owner review of PR #130, natter#TBD): nothing constructed one,
// and a placeholder with no reader is a claim about code that does not exist.
// §D.6 is unchanged as the shape to reintroduce once a harness can emit one.

/// What kind of client is attached to a conversation. Placeholder: `.audio`
/// is the only role today (this app); target-architecture §1.7 adds others
/// (a spoke with no audio subscriber, an iOS client) as the extension points
/// they describe are built. Present now so server rules that will need to
/// distinguish roles can be typed from the start.
public enum ClientRole: String, Codable, Sendable, CaseIterable {
    case audio
}

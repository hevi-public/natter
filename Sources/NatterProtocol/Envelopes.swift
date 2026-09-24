import Foundation

// MARK: - envelopes (plan §1.3, target-architecture §B.2)
//
// PR 6.1. The frame every message travels in. Added now because `SessionServer`
// needs something to stamp a `Seq` onto and to keep in its replay ring: a
// `ServerMessage` on its own has no ordering and no conversation, and a ring of
// bare messages could not answer "everything after cursor c".
//
// Two sequence spaces, exactly as §B.1 describes: `seq` is set on the
// conversation-scoped, replayable events, `sessionSeq` on the session-scoped
// ones (the lease), and both are nil on an `ack`, which is a reply rather than
// an event.

/// One client message with its idempotency key and its sender.
///
/// `messageID` is the key the server's LRU answers a repeat from (§B.1): a
/// client that re-sends after a reconnect gets the cached `Ack` and the message
/// is not executed twice.
public struct ClientEnvelope: Codable, Sendable, Equatable {
    public let messageID: MessageID
    public let clientID: ClientID
    public let sentAt: Date
    public let body: ClientMessage

    public init(
        messageID: MessageID = MessageID(), clientID: ClientID, sentAt: Date, body: ClientMessage
    ) {
        self.messageID = messageID
        self.clientID = clientID
        self.sentAt = sentAt
        self.body = body
    }
}

/// One server message, stamped.
///
/// `seq` is the per-conversation replay cursor: set on everything a late
/// subscriber must be able to catch up on, nil on the rest. `conversationID` is
/// nil for session-scoped messages (`ack`, the lease), which is what separates
/// "my conversation moved" from "this device lost the microphone".
public struct ServerEnvelope: Codable, Sendable, Equatable {
    public let seq: Seq?
    public let sessionSeq: SessionSeq?
    public let conversationID: ConversationID?
    public let at: Date
    public let body: ServerMessage

    public init(
        seq: Seq? = nil, sessionSeq: SessionSeq? = nil,
        conversationID: ConversationID? = nil, at: Date, body: ServerMessage
    ) {
        self.seq = seq
        self.sessionSeq = sessionSeq
        self.conversationID = conversationID
        self.at = at
        self.body = body
    }
}

/// The server's answer to one client envelope (§B.4).
///
/// `.rejected` carries the `Notice` the user is shown or told, because a refusal
/// the client cannot explain is indistinguishable from a bug: the spoken-answer
/// rule (ADR 0010 §3) refuses through here, and "your phone is not holding the
/// microphone" is the only useful thing to say about it.
///
/// There is no `.duplicate`: the server keeps no idempotency cache (removed
/// 2026-09-17, see `SessionServer.swift`'s header; its return is #137), so a
/// re-sent envelope is executed again.
public struct Ack: Codable, Sendable, Equatable {
    public enum Result: Codable, Sendable, Equatable {
        case accepted
        case rejected(Notice)
    }

    public let messageID: MessageID
    public let result: Result

    public init(messageID: MessageID, result: Result) {
        self.messageID = messageID
        self.result = result
    }

    public var isAccepted: Bool {
        if case .accepted = result { return true }
        return false
    }
}

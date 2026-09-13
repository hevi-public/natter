import Foundation

// MARK: - snapshot and the transcript entry it carries (§B.5)
//
// PR 6.1. What a subscriber gets when its cursor is older than the replay ring
// (or absent): the whole conversation as of one `Seq`, applied by replacing state
// wholesale, after which the live stream continues from `seq + 1`.

/// One line of the transcript as a client holds it.
///
/// `§1.4`'s `TranscriptEntry` is keyed by `ExchangeID` and has `.toolActivity`
/// and `.approval` roles of its own. This one deliberately is not, yet: the
/// server's transcript is still `[ChatTurn]` (`NatterConversation.TranscriptLog`),
/// whose rows carry a bare `UUID` and render tool activity and settled approvals
/// as `.notice` text. An entry that claimed an `ExchangeID` the server cannot
/// supply would be a field that is always nil, and the `Projection ==
/// Projection` equivalence §2 asks for would have to ignore it. It gains the key
/// when the server's transcript becomes entry-keyed.
public struct TranscriptEntry: Codable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable, Equatable, CaseIterable {
        case user, assistant, notice
    }

    public var role: Role
    public var text: String
    public var isComplete: Bool

    public init(role: Role, text: String, isComplete: Bool) {
        self.role = role
        self.text = text
        self.isComplete = isComplete
    }

    /// The server's own transcript row, as a client sees it. A straight mapping:
    /// the three roles are the same three.
    public init(_ turn: ChatTurn) {
        switch turn.role {
        case .user: role = .user
        case .assistant: role = .assistant
        case .notice: role = .notice
        }
        text = turn.text
        isComplete = turn.isComplete
    }
}

/// The whole conversation at one `Seq` (§B.5).
///
/// §B.5's `summary`, `config`, `exchanges` and `artifacts` are absent. The
/// exchange queue is one active exchange with nothing behind it (`StateCore`
/// already says so through `queueDepth`), there is no artifact producer, and
/// `ConversationConfig` does not exist until 7.4 splits `ChatConfig` — three
/// fields that could only be filled with placeholders. Each arrives with the
/// thing it describes.
public struct ConversationSnapshot: Codable, Sendable, Equatable {
    public let conversationID: ConversationID
    /// Everything with `seq <= this` is already folded in; the live stream
    /// continues at `seq + 1`.
    public let seq: Seq
    public let transcript: [TranscriptEntry]
    public let pendingApprovals: [ApprovalRequest]
    public let stateCore: StateCore
    public let at: Date

    public init(
        conversationID: ConversationID, seq: Seq, transcript: [TranscriptEntry],
        pendingApprovals: [ApprovalRequest], stateCore: StateCore, at: Date
    ) {
        self.conversationID = conversationID
        self.seq = seq
        self.transcript = transcript
        self.pendingApprovals = pendingApprovals
        self.stateCore = stateCore
        self.at = at
    }
}

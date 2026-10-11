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
///
/// `origin` and `createdAt` (natter#243, natter#245) are the two fields a row
/// carries beyond its words. Both are optional and absent from the encoding when
/// nil, so a snapshot from a server that does not record them is what it was.
/// Both are `let`: set when the row is appended, and a streaming delta or the
/// seal (the only things that change an entry) cannot touch them.
public struct TranscriptEntry: Codable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable, Equatable, CaseIterable {
        case user, assistant, notice
    }

    public var role: Role
    public var text: String
    public var isComplete: Bool
    /// Where a user row came from; nil for any other row and for one whose origin
    /// was not recorded.
    public let origin: TurnOrigin?
    /// When the row was appended, in whole seconds (`ChatTurn.createdAt`). The
    /// fold takes it from the envelope that made the row; the server takes it
    /// from the `now` it appended with, and the two are the same reading.
    public let createdAt: Date?

    public init(
        role: Role, text: String, isComplete: Bool,
        origin: TurnOrigin? = nil, createdAt: Date? = nil
    ) {
        self.role = role
        self.text = text
        self.isComplete = isComplete
        self.origin = origin
        self.createdAt = createdAt?.wholeSecond
    }

    /// The server's own transcript row, as a client sees it. A straight mapping:
    /// the three roles are the same three.
    public init(_ turn: ChatTurn) {
        let role: Role
        switch turn.role {
        case .user: role = .user
        case .assistant: role = .assistant
        case .notice: role = .notice
        }
        self.init(
            role: role, text: turn.text, isComplete: turn.isComplete,
            origin: turn.origin, createdAt: turn.createdAt)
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

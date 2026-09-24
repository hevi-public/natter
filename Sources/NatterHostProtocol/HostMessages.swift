import Foundation
import NatterProtocol

// The host protocol's two directions (ADR 0015). Synthesized Codable
// throughout, encoded by `HostCodec` exactly as `WireCodec` encodes the wire:
// an enum case nests its payload under the case name, an unlabelled payload is
// `_0`, a case with no payload is `{}`, dates are seconds since 1970. One
// fixture per case is pinned in `Tests/NatterHostProtocolTests/Fixtures`, and
// `gpui/natter-host-proto` decodes the same files.

/// Bumped on any change a frontend built against the previous version could
/// not decode or would misread. Sent first, in `hello`.
///
/// 2 (2026-09-24, ADR 0016's follow-up): the host serves `AppModel`, so the
/// `sidebar` message, `newConversation`/`select` and `ViewFrame.conversationID`
/// arrived; a version-1 frontend cannot decode `sidebar`.
public enum HostProtocolVersion {
    public static let current = 2
}

// MARK: - host → frontend

public enum HostMessage: Sendable, Equatable, Codable {
    /// The first line the host writes, before any engine starts.
    case hello(HostHello)
    /// Everything the frontend draws, newest wins. See `ViewFrame`.
    case view(ViewFrame)
    /// The conversation list and which one is selected, newest wins. Sent at
    /// once when the selection or the set of conversations changes, and at
    /// most every half second when only titles or times moved.
    case sidebar(Sidebar)
    /// The last line the host writes before it exits on its own.
    case exited(HostExit)
}

public struct HostHello: Sendable, Equatable, Codable {
    public var protocolVersion: Int
    /// For the frontend's log only, so a stray host can be found and named.
    public var hostPID: Int32

    public init(protocolVersion: Int = HostProtocolVersion.current, hostPID: Int32) {
        self.protocolVersion = protocolVersion
        self.hostPID = hostPID
    }
}

/// One coalesced view of the conversation and the device, built from the
/// engine's `ClientViewState`. Frames may be dropped in favour of a newer one,
/// so every field is level-triggered — except `transcript`, which is a patch
/// against the transcript the host last SENT (not the last it produced), which
/// is what keeps dropping frames safe.
public struct ViewFrame: Sendable, Equatable, Codable {
    /// Which engine produced `seq`. `seq` restarts for every engine, so a
    /// frontend orders frames by `(engineGen, seq)`, never by `seq` alone.
    public var engineGen: UInt64
    public var seq: UInt64
    /// When the engine emitted the state. The frontend logs its own receive
    /// time against this: the apply lag the rescue path was built to cover.
    public var emittedAt: Date
    public var status: ChatStatus
    public var partialText: String
    public var micOpen: Bool
    public var micMode: MicMode
    public var bargeIn: BargeInMode
    public var activeModel: String?
    public var claudeSessionID: String?
    /// Parked asks, oldest first. The card shows the first.
    public var approvals: [ApprovalCard]
    /// nil when the transcript is unchanged since the last frame sent.
    public var transcript: TranscriptPatch?
    /// Which conversation this view is of. A frontend whose sidebar has
    /// already moved to another one shows the swap as in flight until a frame
    /// for the new one arrives. nil from a host with no conversation list.
    public var conversationID: UUID?

    public init(
        engineGen: UInt64, seq: UInt64, emittedAt: Date, status: ChatStatus,
        partialText: String, micOpen: Bool, micMode: MicMode, bargeIn: BargeInMode,
        activeModel: String?, claudeSessionID: String?,
        approvals: [ApprovalCard], transcript: TranscriptPatch?,
        conversationID: UUID? = nil
    ) {
        self.engineGen = engineGen
        self.seq = seq
        self.emittedAt = emittedAt
        self.status = status
        self.partialText = partialText
        self.micOpen = micOpen
        self.micMode = micMode
        self.bargeIn = bargeIn
        self.activeModel = activeModel
        self.claudeSessionID = claudeSessionID
        self.approvals = approvals
        self.transcript = transcript
        self.conversationID = conversationID
    }
}

public struct Sidebar: Sendable, Equatable, Codable {
    /// Most recently updated first, as the SwiftUI sidebar orders them.
    public var conversations: [ConversationSummary]
    public var selectedID: UUID?

    public init(conversations: [ConversationSummary], selectedID: UUID?) {
        self.conversations = conversations
        self.selectedID = selectedID
    }
}

/// One sidebar row. `title` is already the displayed name
/// (`Conversation.displayTitle`); `titling` is true while a title is being
/// generated, when the SwiftUI app shows "Naming…".
public struct ConversationSummary: Sendable, Equatable, Codable {
    public var id: UUID
    public var title: String
    public var updatedAt: Date
    public var titling: Bool

    public init(id: UUID, title: String, updatedAt: Date, titling: Bool) {
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
        self.titling = titling
    }
}

/// A parked tool-permission ask as the card shows it. The wording is the
/// host's (`PermissionAsk.friendlyName`, NatterApprovals): a frontend never
/// phrases an approval itself, so there is one producer of that text.
public struct ApprovalCard: Sendable, Equatable, Codable {
    /// Echoed back unchanged in `HostCommand.decide`, which is what ties a
    /// click to the ask that was on screen.
    public var requestID: String
    public var title: String
    public var summary: String

    public init(requestID: String, title: String, summary: String) {
        self.requestID = requestID
        self.title = title
        self.summary = summary
    }
}

/// Replace rows `from...` of the frontend's transcript with `rows`, leaving it
/// `from + rows.count` long. A frontend holding fewer than `from` rows has no
/// base for the patch and sends `resync` instead of rendering a torn
/// transcript.
public struct TranscriptPatch: Sendable, Equatable, Codable {
    public var from: Int
    public var rows: [ChatTurn]

    public init(from: Int, rows: [ChatTurn]) {
        self.from = from
        self.rows = rows
    }
}

public struct HostExit: Sendable, Equatable, Codable {
    public enum Reason: String, Sendable, Codable, CaseIterable {
        /// The frontend sent `shutdown`.
        case shutdown
        /// The command pipe closed: the frontend quit or died.
        case inputClosed
        /// Writing to the frontend failed: nobody is reading any more.
        case outputClosed
    }
    public var reason: Reason

    public init(reason: Reason) {
        self.reason = reason
    }
}

// MARK: - frontend → host

public enum HostCommand: Sendable, Equatable, Codable {
    case start
    case stop
    case sendText(text: String)
    /// Space-equivalent in open mic mode: send what was heard now.
    case sendNow
    case micPress
    case micRelease
    case micToggle
    case interrupt
    case setBargeIn(mode: BargeInMode)
    /// A touch answer to the ask with this id. Reaches the engine through
    /// `VoiceSession.decidePermission(requestID:_:)`, the same path as the
    /// SwiftUI card's buttons.
    case decide(requestID: String, decision: PermissionDecision)
    /// Send the next frame's transcript from row 0.
    case resync
    /// A new, empty conversation, selected (`AppModel.newConversation`).
    case newConversation
    /// Switch to this conversation; its engine is built stopped
    /// (`AppModel.select`, which never auto-starts).
    case select(id: UUID)
    /// Stop the engine (refusing every parked ask) and exit.
    case shutdown
}

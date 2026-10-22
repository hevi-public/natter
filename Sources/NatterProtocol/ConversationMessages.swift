import Foundation

// MARK: - conversation-level messages (plan §1.3, target-architecture §B.3/§B.4)
//
// PR 5.4. The sequenced SERVER messages `ConversationReducer` (NatterConversation)
// already produces, plus the three CLIENT commands that will produce its events,
// as `Codable & Sendable` value types with no behaviour attached.
//
// Scope, and what is deliberately missing. These are the conversation-scoped
// half only: no envelope, no `Seq` stamping, no session-level messages
// (`welcome`, `ack`, the conversation list, the lease) and no `snapshot`. The
// server stamps `Seq` and wraps these when it exists (6.1, §B.2/§B.5); a
// `snapshot` needs the exchange queue and the artifact store that 6.1 brings,
// and inventing its shape now would be a claim about code that does not exist.
//
// Every field here is filled in by the reducer today, with three exceptions
// noted at their declarations (`ExchangeAccepted.queuePosition`,
// `ToolActivity.Phase.finished`, `ApprovalResolved.byClient`) — each is a field
// the shape cannot omit but that nothing can yet populate meaningfully, and each
// says so.

// MARK: exchanges and turns

/// Where one exchange's turn is. §D.2's exchange state machine, as it reaches a
/// client.
public enum TurnState: Codable, Sendable, Equatable {
    /// Accepted but not yet handed to the agent. Unreachable until the queue
    /// lands (6.1): today's client interrupts first, so the head is always sent
    /// at once. (`Utterance.queueIfBusy`, the field this depended on, was
    /// removed 2026-09-17 as a zero-reader placeholder — natter#TBD.)
    case queued
    /// Handed to the agent, nothing produced yet.
    case sent
    /// The agent has produced something for this exchange — text or tool use.
    /// It opens no transcript row (#103).
    case streaming
    /// A tool is waiting for the user; the agent's turn is parked.
    case awaitingApproval
    case done(TurnOutcome)
}

public enum TurnOutcome: String, Codable, Sendable, Equatable, CaseIterable {
    /// The agent finished the turn.
    case ok
    /// The agent reported an error, or its process died mid-turn.
    case error
    /// The user cut it off (barge-in). A continuation does not end in an
    /// outcome — the exchange is withdrawn instead.
    case interrupted
}

/// The server took responsibility for one utterance.
public struct ExchangeAccepted: Codable, Sendable, Equatable {
    public let exchangeID: ExchangeID
    /// The text as sent to the agent, after the client's own assembly.
    public let input: String
    /// Position in the queue; always 0 today — one exchange is active and
    /// nothing waits behind it (queue v1 is 6.1, plan §1.5).
    public let queuePosition: Int
    public let acceptedAt: Date
    /// Where the utterance came from (natter#243): the user row this message
    /// makes is marked with it, on the server and in every client's fold. Absent
    /// from the encoding when nil, so a message from a server that does not
    /// record it is byte-for-byte what it was, and an old one decodes with nil.
    public let origin: TurnOrigin?

    public init(
        exchangeID: ExchangeID, input: String, queuePosition: Int, acceptedAt: Date,
        origin: TurnOrigin? = nil
    ) {
        self.exchangeID = exchangeID
        self.input = input
        self.queuePosition = queuePosition
        self.acceptedAt = acceptedAt
        self.origin = origin
    }
}

/// Why an exchange was taken back. One case because one thing does it: the user
/// resumed speaking before hearing any of the reply, so the reclaimed text comes
/// back as a new utterance (`ChatEngine.continueUtterance`).
public enum WithdrawReason: String, Codable, Sendable, Equatable, CaseIterable {
    case continuation
}

public struct TurnStateChange: Codable, Sendable, Equatable {
    public let exchangeID: ExchangeID
    public let state: TurnState
    public let at: Date

    public init(exchangeID: ExchangeID, state: TurnState, at: Date) {
        self.exchangeID = exchangeID
        self.state = state
        self.at = at
    }
}

/// Reply text, append-only per exchange and per row: text after a
/// `replyBlockDone` opens a new assistant row (#103) (§B.5). Carried even for a
/// turn the user has already cancelled: the text was really produced, and
/// whether to SPEAK it is the client's decision, taken with its own speech epoch
/// — which is why the reducer emits this one before its epoch guard.
public struct ReplyDelta: Codable, Sendable, Equatable {
    public let exchangeID: ExchangeID
    /// Which content block; `replyBlockDone` closes it — and seals the row it was
    /// written into.
    public let blockIndex: Int
    public let text: String

    public init(exchangeID: ExchangeID, blockIndex: Int, text: String) {
        self.exchangeID = exchangeID
        self.blockIndex = blockIndex
        self.text = text
    }
}

/// A tool the agent ran, for the transcript entry the reducer writes as
/// `[run git status…]` (the bare `[Bash…]` until natter#167).
public struct ToolActivity: Codable, Sendable, Equatable {
    /// `.finished(ok:)` from §B.4 is absent on purpose: no `HarnessEvent` reports
    /// a tool finishing, so a case for it would be a claim about a harness that
    /// does not exist. It arrives with the harness event.
    public enum Phase: String, Codable, Sendable, Equatable, CaseIterable {
        case started
    }

    public let exchangeID: ExchangeID
    public let toolName: String
    public let friendlyName: String
    /// What the call does, in the approval announcement's own words
    /// (`PermissionAsk.writtenDescription` in NatterApprovals): *"run git
    /// status"*. Computed once, by the reducer, and carried here because this
    /// module cannot see the describer, and a fold that re-derived it would
    /// be a second producer of the row (natter#167, 2026-09-24).
    public let summary: String
    public let phase: Phase
    /// The file change this call asked for, when it is one (Edit, MultiEdit,
    /// Write); nil for every other tool. Read by the Changes window, never by
    /// the transcript row, which stays the one-line `summary` (ADR 0017).
    /// Optional, so every message without one encodes exactly as before.
    public let fileEdit: FileEdit?

    public init(
        exchangeID: ExchangeID, toolName: String, friendlyName: String, summary: String,
        phase: Phase, fileEdit: FileEdit? = nil
    ) {
        self.exchangeID = exchangeID
        self.toolName = toolName
        self.friendlyName = friendlyName
        self.summary = summary
        self.phase = phase
        self.fileEdit = fileEdit
    }

    /// The transcript row for this activity — `[run git status…]`. The server
    /// appends it and the client fold appends it, both through this one
    /// spelling, so the two copies cannot disagree about the brackets
    /// (INV-TRANSCRIPT-one-producer-per-row).
    public var transcriptText: String { Self.transcriptText(summary: summary) }

    /// The spelling itself. The reducer appends from this directly, because it
    /// writes the row even when there is no exchange to emit an activity for.
    public static func transcriptText(summary: String) -> String { "[\(summary)…]" }
}

/// A line for the user that is not the agent talking: an error, an interruption,
/// an automatic approval.
public struct Notice: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, Equatable, CaseIterable {
        case info, warning, error
    }

    public let exchangeID: ExchangeID?
    public let kind: Kind
    public let text: String
    /// Should the audio holder say this out loud? False for every notice the
    /// conversation produces today — each one is already visible where it
    /// matters, and the proactive-speech case (plan §1.7) has no producer yet.
    public let spoken: Bool

    public init(exchangeID: ExchangeID?, kind: Kind, text: String, spoken: Bool = false) {
        self.exchangeID = exchangeID
        self.kind = kind
        self.text = text
        self.spoken = spoken
    }
}

/// Where the conversation is. The SERVER's half of today's `ChatStatus`: the
/// client composes what it shows from this plus its own audio facts (§1.3), which
/// is why `listening` and `speaking` are not here.
public enum ConversationPhase: String, Codable, Sendable, Equatable, CaseIterable {
    case launching, idle, working, awaitingApproval, failed
}

/// What the harness told us about itself. The CLI resolves an alias like
/// "sonnet", so `resolvedModel` is the only place the concrete id can be learned.
public struct HarnessInfo: Codable, Sendable, Equatable {
    public let sessionID: String?
    public let resolvedModel: String?

    public init(sessionID: String?, resolvedModel: String?) {
        self.sessionID = sessionID
        self.resolvedModel = resolvedModel
    }
}

public struct StateCore: Codable, Sendable, Equatable {
    public let phase: ConversationPhase
    public let queueDepth: Int
    public let pendingApprovals: Int
    public let harness: HarnessInfo?

    public init(
        phase: ConversationPhase, queueDepth: Int, pendingApprovals: Int, harness: HarnessInfo?
    ) {
        self.phase = phase
        self.queueDepth = queueDepth
        self.pendingApprovals = pendingApprovals
        self.harness = harness
    }
}

/// Why a conversation cannot continue. One case, because one thing ends a
/// conversation today (`ChatEngine.failAndStop` from `.claudeFailed`); an STT
/// failure is the CLIENT's, and §1.4 notes it must stop tearing the conversation
/// down at all.
public enum FailureReason: Codable, Sendable, Equatable {
    case harnessDied(String)
}

// MARK: approvals (plan §1.5, target-architecture §D.4)

/// A tool-permission ask, as it reaches every client.
///
/// `spokenAnnouncement` is computed by the server — `ApprovalPhrasing`, the one
/// producer of a spoken line (ADR 0010 §1) — and is spoken verbatim. A client
/// cannot compose one, which is the point: natter#46 is what a second producer
/// costs.
///
/// §1.5's `riskClauses`, `expiresAt` and `answerPolicy` are absent. The risk
/// clauses are not separately exposed by `ApprovalPhrasing`: `riskSuffix` folds
/// every raised one into the announcement (unconditionally since natter#154,
/// 2026-09-19), and a second copy on the wire would be a second thing a client
/// could compose a line from. The same is true of the comprehension marker
/// that change added — whether the spoken line is the whole command is folded
/// into the sentence, not carried as a field (`INV-S46-partial-spoken`).
/// `expiresAt` needs the timeout that plan §5 pins at nil, and `answerPolicy`
/// needs the audio lease — both 6.1.
public struct ApprovalRequest: Codable, Sendable, Equatable {
    public let id: ApprovalID
    public let conversationID: ConversationID
    /// The exchange whose turn is parked. Optional only for safety: an ask
    /// outside a turn has never been observed.
    public let exchangeID: ExchangeID?
    public let toolName: String
    public let friendlyName: String
    public let summary: String
    /// What the tool is pointed at, unprettified (see `PermissionAsk`).
    public let rawArgument: String
    public let rawArgumentIsStructured: Bool
    /// The deterministic line, spoken verbatim. A narrated upgrade arrives as
    /// `approvalPhrased` and is ignored once the client has started speaking.
    public let spokenAnnouncement: String
    public let askedAt: Date

    public init(
        id: ApprovalID, conversationID: ConversationID, exchangeID: ExchangeID?,
        toolName: String, friendlyName: String, summary: String,
        rawArgument: String, rawArgumentIsStructured: Bool,
        spokenAnnouncement: String, askedAt: Date
    ) {
        self.id = id
        self.conversationID = conversationID
        self.exchangeID = exchangeID
        self.toolName = toolName
        self.friendlyName = friendlyName
        self.summary = summary
        self.rawArgument = rawArgument
        self.rawArgumentIsStructured = rawArgumentIsStructured
        self.spokenAnnouncement = spokenAnnouncement
        self.askedAt = askedAt
    }
}

/// How an answer arrived, on the wire (§D.4).
///
/// Wider than `NatterApprovals.DecisionSource` on purpose, and the two are not
/// the same thing: `DecisionSource` is the set of channels a PERSON can answer
/// through, and it is deliberately narrow so that `DecisionInput` — the only
/// input `ApprovalQueue.decide` accepts — cannot be constructed for something
/// nobody decided (natter#81). The extra cases here describe resolutions that
/// are not answers: a standing rule (`policy`), an interruption, teardown, and a
/// timeout that plan §5 keeps at "never proceed, only deny".
public enum DecisionVia: String, Codable, Sendable, Equatable, CaseIterable {
    case voice, touch, typed, policy, interrupt, teardown, timeout
}

/// One settled ask, for every client that can see the conversation.
///
/// Not to be confused with `NatterApprovals.ApprovalResolved`, which carries the
/// whole `PermissionAsk` because `PermissionRuleStore` records `friendlyName` and
/// `inputSummary` alongside the decision. That one is the persistence payload,
/// this one is the wire; they converge when 7.4 splits the rule store out.
public struct ApprovalResolved: Codable, Sendable, Equatable {
    public let id: ApprovalID
    public let decision: PermissionDecision
    public let via: DecisionVia
    /// Which client answered. nil today: there is one client, in-process, and
    /// `ClientID` does not mean anything until the transport exists (6.1).
    public let byClient: ClientID?
    public let at: Date

    public init(
        id: ApprovalID, decision: PermissionDecision, via: DecisionVia,
        byClient: ClientID?, at: Date
    ) {
        self.id = id
        self.decision = decision
        self.via = via
        self.byClient = byClient
        self.at = at
    }
}

// MARK: - server → client

/// §B.4, as far as the code reaches.
///
/// The first block is the conversation-scoped, sequenced half the reducer
/// produces (PR 5.4): the server stamps each with a `Seq` and appends it to the
/// replay ring, and nothing here knows about that, which is why the reducer can
/// emit them purely. The second block is what `SessionServer` itself produces
/// (PR 6.1) — a reply, a catch-up and the lease — none of which a conversation
/// can know about.
///
/// Still absent, and each for the same reason as in 5.4: `welcome`/`bye` and the
/// conversation list need a session object with more than one conversation in
/// it, `artifact` needs a producer, and `audioHolderState` needs a second device
/// to relay to.
public enum ServerMessage: Codable, Sendable, Equatable {
    case exchangeAccepted(ExchangeAccepted)
    case exchangeWithdrawn(ExchangeID, reason: WithdrawReason)
    case turnState(TurnStateChange)
    case replyDelta(ReplyDelta)
    /// Block `blockIndex` ended, and the assistant row it was written into is
    /// sealed: the client marks it complete and the next `replyDelta` opens a
    /// fresh row (#103). Unlike `replyDelta` this is emitted only inside the
    /// reducer's speech-epoch guard, because it carries a transcript mutation
    /// that must happen on both sides or on neither (the seal sits inside that
    /// guard by the 2026-09-01 decision on PR #112).
    case replyBlockDone(ExchangeID, blockIndex: Int)
    case toolActivity(ToolActivity)
    case approvalRequested(ApprovalRequest)
    /// The narrated upgrade to an announcement, same deadline rule: a client that
    /// has started speaking the deterministic line ignores this (ADR 0010).
    case approvalPhrased(ApprovalID, spokenAnnouncement: String)
    case approvalCancelled(ApprovalID, reason: String)
    case approvalResolved(ApprovalResolved)
    case notice(Notice)
    case stateCore(StateCore)
    case conversationFailed(reason: FailureReason)

    // MARK: session-scoped (PR 6.1) — unsequenced, or `sessionSeq`-stamped

    /// The answer to one client envelope, keyed by its `MessageID`.
    case ack(Ack)
    /// Catch-up for a subscriber whose cursor is older than the replay ring, or
    /// absent. Carries its own `Seq`; the live stream continues after it.
    case snapshot(ConversationSnapshot)
    case leaseGranted(LeaseGrant)
    case leaseRevoked(role: ClientRole, reason: LeaseRevoked)
    /// Broadcast to everyone. `holder: nil` means the role is FREE — the server
    /// never auto-assigns it (§D.3).
    case leaseHolderChanged(role: ClientRole, holder: LeaseHolder?)

    // MARK: agent-driven display (ADR 0018, natter#202)

    /// The agent showed something. `SessionServer.showDisplay` (natter#202
    /// phase B) is the one producer: it assigns the panel and broadcasts
    /// this case; `Projection.apply`'s `.display` case is the one client-side
    /// fold.
    case display(PanelID, DisplayCommand)
}

// MARK: - client → server

/// One user turn on its way to the server (§B.3). The exchange id is the
/// CLIENT's: it names the input→output pair before the server has seen it, which
/// is what makes a re-send idempotent and a withdrawal nameable.
public struct Utterance: Codable, Sendable, Equatable {
    public enum Source: Codable, Sendable, Equatable {
        /// Recognized speech, with the finalized segments the client would
        /// restore on a continuation.
        case voice(segments: [String])
        case typed
    }

    public let conversationID: ConversationID
    public let exchangeID: ExchangeID
    public let text: String
    public let source: Source
    public let capturedAt: Date

    public init(
        conversationID: ConversationID, exchangeID: ExchangeID, text: String,
        source: Source, capturedAt: Date
    ) {
        self.conversationID = conversationID
        self.exchangeID = exchangeID
        self.text = text
        self.source = source
        self.capturedAt = capturedAt
    }
}

extension Utterance.Source {
    /// What the user turn sent from this source is marked as (natter#243).
    /// Exhaustive on purpose: a new source decides its own origin here.
    public var origin: TurnOrigin {
        switch self {
        case .voice: return .spoken
        case .typed: return .typed
        }
    }
}

public struct Interrupt: Codable, Sendable, Equatable {
    public enum Reason: Codable, Sendable, Equatable {
        /// The user cut the assistant off. `cause` is the trace's `via=` text.
        case bargeIn(cause: String)
        /// The user had not finished; the named exchange is withdrawn and its
        /// text comes back in the next utterance.
        case continuation(reclaim: ExchangeID)
    }

    public let conversationID: ConversationID
    public let reason: Reason

    public init(conversationID: ConversationID, reason: Reason) {
        self.conversationID = conversationID
        self.reason = reason
    }
}

/// A human answering one ask. The server checks `via` against the audio lease
/// and refuses a spoken answer from a non-holder or one captured while the
/// announcement was playing — defence in depth behind the client's own echo
/// window (plan §1.4, §D.4). That check is 6.1's; the fields it needs are here.
public struct ApprovalDecision: Codable, Sendable, Equatable {
    public let conversationID: ConversationID
    public let approvalID: ApprovalID
    public let decision: PermissionDecision
    public let via: DecisionVia
    /// When the user's words were heard, for the echo rule. nil for a tap.
    public let heardAt: Date?
    /// Was our own voice playing when this was captured? A true here is refused.
    public let capturedWhileSpeaking: Bool

    public init(
        conversationID: ConversationID, approvalID: ApprovalID,
        decision: PermissionDecision, via: DecisionVia,
        heardAt: Date?, capturedWhileSpeaking: Bool
    ) {
        self.conversationID = conversationID
        self.approvalID = approvalID
        self.decision = decision
        self.via = via
        self.heardAt = heardAt
        self.capturedWhileSpeaking = capturedWhileSpeaking
    }
}

/// What a client asks for, to the extent there is something to ask.
///
/// `hello`, `subscribeList` and the conversation lifecycle
/// (`create`/`configure`/`rename`/`delete`) are still absent: they are about a
/// session holding MANY conversations, and there is one. `audioState` is absent
/// because there is no second device to relay it to.
///
/// PR 6.1 also added `subscribe`, `unsubscribe`, `leaseClaim`, `leaseRenew` and
/// `leaseRelease` as wire cases; removed 2026-09-17 (owner review of PR #130,
/// natter#TBD) because production never constructed any of them — the in-process
/// client calls `SessionServer.subscribe(...)`/`.claim(...)` directly, never
/// through a `ClientMessage`. They return with a socket transport, which is the
/// first client that cannot call those methods in-process.
public enum ClientMessage: Codable, Sendable, Equatable {
    case utterance(Utterance)
    case interrupt(Interrupt)
    case approvalDecision(ApprovalDecision)
}

/// Attach to a conversation's event stream. `cursor` is the last `Seq` the client
/// applied: inside the replay ring it is caught up event by event, otherwise it
/// gets a `snapshot` and the live stream after it (§B.5). nil asks for a snapshot
/// outright, which is what a fresh client wants.
public struct Subscribe: Codable, Sendable, Equatable {
    public let conversationID: ConversationID
    public let cursor: Seq?

    public init(conversationID: ConversationID, cursor: Seq?) {
        self.conversationID = conversationID
        self.cursor = cursor
    }
}

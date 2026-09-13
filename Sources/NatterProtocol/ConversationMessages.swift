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
    /// lands (6.1): `Utterance.queueIfBusy` defaults false, so today's client
    /// interrupts first and the head is always sent at once.
    case queued
    /// Handed to the agent, nothing produced yet.
    case sent
    /// The agent has produced something for this exchange — text or tool use.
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

    public init(exchangeID: ExchangeID, input: String, queuePosition: Int, acceptedAt: Date) {
        self.exchangeID = exchangeID
        self.input = input
        self.queuePosition = queuePosition
        self.acceptedAt = acceptedAt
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

/// Reply text, append-only per exchange (§B.5). Carried even for a turn the
/// user has already cancelled: the text was really produced, and whether to
/// SPEAK it is the client's decision, taken with its own speech epoch — which is
/// why the reducer emits this one before its epoch guard.
public struct ReplyDelta: Codable, Sendable, Equatable {
    public let exchangeID: ExchangeID
    /// Which content block; `replyBlockDone` closes it.
    public let blockIndex: Int
    public let text: String

    public init(exchangeID: ExchangeID, blockIndex: Int, text: String) {
        self.exchangeID = exchangeID
        self.blockIndex = blockIndex
        self.text = text
    }
}

/// A tool the agent ran, for the transcript entry today's engine writes as
/// `[Bash…]`.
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
    public let phase: Phase

    public init(exchangeID: ExchangeID, toolName: String, friendlyName: String, phase: Phase) {
        self.exchangeID = exchangeID
        self.toolName = toolName
        self.friendlyName = friendlyName
        self.phase = phase
    }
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
/// them into the announcement under the `deterministic:` dedup rule, and a second
/// copy on the wire would be a second thing a client could compose a line from.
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

/// The conversation-scoped, sequenced half of §B.4. The server stamps each of
/// these with a `Seq` and appends it to the replay ring (6.1); nothing here
/// knows about that, which is why the reducer can emit them purely.
public enum ServerMessage: Codable, Sendable, Equatable {
    case exchangeAccepted(ExchangeAccepted)
    case exchangeWithdrawn(ExchangeID, reason: WithdrawReason)
    case turnState(TurnStateChange)
    case replyDelta(ReplyDelta)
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
    /// Queue it instead of refusing when a turn is already active. Defaults
    /// false, which preserves today's behaviour exactly: the client interrupts
    /// first (plan §1.5).
    public let queueIfBusy: Bool

    public init(
        conversationID: ConversationID, exchangeID: ExchangeID, text: String,
        source: Source, capturedAt: Date, queueIfBusy: Bool = false
    ) {
        self.conversationID = conversationID
        self.exchangeID = exchangeID
        self.text = text
        self.source = source
        self.capturedAt = capturedAt
        self.queueIfBusy = queueIfBusy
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

/// The conversation-scoped half of §B.3. `hello`, `subscribe`, the conversation
/// lifecycle and the lease messages arrive with the transport (6.1) — they are
/// about a session, and there is no session object to be wrong about yet.
public enum ClientMessage: Codable, Sendable, Equatable {
    case utterance(Utterance)
    case interrupt(Interrupt)
    case approvalDecision(ApprovalDecision)
}

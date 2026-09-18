import Foundation
import NatterApprovals
import NatterProtocol

// ConversationState — the server-side half of ChatEngine's conversation state,
// extracted in PR 5.3 (plan §3 Phase 5.3, ADR 0009). A value, hosted by the
// engine actor for now; `SessionServer` hosts it in 6.1 without the reducer
// changing.

/// What the reducer needs to know about the client's audio at the moment an
/// event arrives.
///
/// Both facts are the CLIENT's by plan §1.3 ("listening, speaking, micOpen …
/// are facts about the device holding audio" and are deliberately not on the
/// wire), and both are read by code that moved in here, so they travel with the
/// event rather than being mirrored in the state where they could drift:
///
/// - `epoch` is the TTS interruption epoch (`NatterSupport.Epoch`), owned by the
///   engine because bumping it is what stops playback. The reducer only ever
///   compares it with `ConversationState.turnEpoch` — "is this delta still the
///   turn the user is listening to". §D.2 replaces that comparison with
///   `ExchangeID` once deltas carry one; until then the comparison is the
///   behaviour and it is kept exactly.
/// - `speaking` decides one thing here: whether a finished turn may publish
///   `.listening` (today's `if running, !speaking` at `claudeTurnDone`). That is
///   `ClientPhase` composition, which §1.3 gives to the client; for 5.3 the
///   engine still owns one `ChatStatus`, so the fact comes in and the reducer
///   emits the status it would have set.
public struct SpeechFacts: Sendable, Equatable {
    /// The engine's live `Epoch.current()`.
    public var epoch: Int
    /// Is reply (or announcement) audio playing right now?
    public var speaking: Bool

    public init(epoch: Int, speaking: Bool) {
        self.epoch = epoch
        self.speaking = speaking
    }
}

/// Everything the conversation knows: the transcript, the turn in flight, the
/// parked approvals and what the harness said about itself.
///
/// Every field is `public var` deliberately. This value is hosted INSIDE the
/// engine actor in 5.3, and the engine still owns the client half of the same
/// turn — it increments `turnSentenceCount` when it queues a sentence,
/// `turnAudioFinishedCount` when one finishes playing, and clears
/// `endOfSpeechCuePending` when a barge-in disarms the cue. Hiding those behind
/// `private(set)` would mean a mutating method per client write and no more
/// safety than the reducer tests already give. Each field below says which side
/// owns it after 6.2, which is the list that PR's move is made from.
///
/// NOT here, and why:
/// - `replyBuffer` and the sentence chunking stayed in the engine. Plan §1.4
///   puts `SentenceChunker` on the client ("`replyBuffer`, sentence extraction
///   → `SentenceChunker` on `replyDelta`/`replyBlockDone` | C") and §1.2 forbids
///   a server module importing NatterSpeech, so the reducer emits
///   `.replyText`/`.replyFlush`/`.replyDiscard` and the engine chunks. This is
///   also the shape 6.2 needs: the chunker sits behind the wire's `replyDelta`.
/// - `speaking`, `partialText`, the utterance assembler, the mic gate, the cue
///   schedulers and the `Epoch` itself: client, all of them (§1.4).
public struct ConversationState: Sendable {
    // MARK: identity (server)

    /// This conversation's id. One conversation exists today, so nothing routes
    /// by it yet — but the wire messages PR 5.4 emits carry it
    /// (`ApprovalRequest.conversationID`), and a conversation that had no
    /// identity until it became plural would be the wrong shape to become plural
    /// from. `SessionServer` makes it a dictionary key in 6.1. Injectable so a
    /// golden fixture is not a fresh UUID every run.
    public let id: ConversationID

    // MARK: the transcript (server)

    /// The conversation as the user sees it. Server-owned: §1.3 has the client
    /// reducing its own copy from sequenced events.
    public var transcript: TranscriptLog

    // MARK: the turn in flight (server, except where noted)

    /// Is the agent working on a turn? `phase == .active(ExchangeID)` in §D.2 —
    /// "there is no boolean to forget" — which arrives with the exchange queue
    /// in 6.1. Until then it is the same boolean, in one place.
    public var inTurn = false

    /// The TTS epoch this turn's speech was queued under. A delta whose epoch no
    /// longer matches belongs to a turn the user has already cancelled, and is
    /// not spoken (it still reaches the transcript — the text is not wrong, only
    /// unwanted as audio, which is today's behaviour and is tested).
    public var turnEpoch = 0

    /// When the send happened. Read by the engine's `isContinuation()`, which
    /// stays client-side (§1.4: continuation is the client's decision).
    public var turnStartedAt = Date.distantPast

    /// Sentences queued for this turn. Written by the engine's `speak()` — the
    /// single place it is incremented — and reset here at send. Client after 6.2,
    /// with the chunker.
    public var turnSentenceCount = 0

    /// Reply audio sentences fully played since the last send — the "has the
    /// user actually heard an answer" signal that bounds continuations. Written
    /// by the engine on `.spokenEnd`; client after 6.2.
    public var turnAudioFinishedCount = 0

    /// Armed at send, disarmed by the end-of-speech cue or a barge-in, so the
    /// "your turn" cue sounds at most once per reply and never after an
    /// interrupted one. The cue itself is the client's (§1.4), and so is this
    /// flag after 6.2; it is reset here because the send is what arms it.
    public var endOfSpeechCuePending = false

    /// Has this exchange's turn pair been opened? (See `openTurns()`.)
    public var turnsAppended = false

    /// The user's bubble for the exchange in flight, so a continuation can
    /// withdraw it.
    public var currentUserTurnID: UUID?

    /// The assistant's bubble for the exchange in flight, nil until the reply
    /// actually produces something.
    public var currentAssistantTurnID: UUID?

    /// The exchange in flight — §D.2's input→output pair, client-generated and
    /// carried by every wire message about this turn (PR 5.4). nil between turns.
    /// It does not replace `currentUserTurnID`/`currentAssistantTurnID` yet: those
    /// are the transcript's own row ids, and collapsing all three into one
    /// `ExchangeID`-keyed `TranscriptEntry` is §1.4's change, not this one's.
    public var currentExchangeID: ExchangeID?

    /// Which content block the reply is on: 0 until the first `blockDone`, then
    /// 1, and so on. Only the wire reads it (`ReplyDelta.blockIndex`,
    /// `replyBlockDone`) — the client's chunker works on the text alone.
    public var replyBlockIndex = 0

    /// Interrupt acks still expected from the agent — every `interrupt()` we
    /// issue comes back as a `turnDone err=true`. A late ack must not be
    /// misattributed to the NEXT turn: a field trace showed one arriving
    /// 230ms after the continuation's re-send, painting a phantom
    /// "claude error: (turn aborted)" notice and clearing `inTurn` while the
    /// new turn was still streaming.
    ///
    /// This is where plan §1.1/§3 2.2 said it would end up. PR 2.2 could not
    /// move it into `ClaudeCLIHarness` because the swallow is two
    /// flight-recorder lines the verify probes read — `clde turnDone err=true`,
    /// which `ChatEngine.logEvent` writes when the event ARRIVES, and then
    /// `interrupt ack consumed (N still pending)`. Both are still written in
    /// that order and byte-identically: `logEvent` runs at the top of `handle`,
    /// before the reducer is called, and the second line is this reducer's
    /// `.log` effect. It moves into the harness when `HarnessEvent.turnDone`
    /// carries `.interrupted` and the trace line changes with it.
    public var pendingInterruptAcks = 0

    // MARK: approvals (server)

    /// Tool-permission asks parked on the user, the standing always-allow rules,
    /// the own-announcement echo window and which ask is being narrated
    /// (`NatterApprovals.ApprovalQueue`, PR 5.2). The reducer is the only thing
    /// that mutates it through events; the engine still calls the two
    /// NON-mutating queries directly (`voiceAnswer`, `typedAnswer` — a
    /// classification is not an event) and `denyAll`/`reset` from
    /// `stopInternal`, which is a field-by-field teardown the plan deletes at
    /// 6.3 rather than reducer events.
    public var approvals: ApprovalQueue

    // MARK: harness facts (server)

    /// The agent session id backing this conversation — set once the session's
    /// init event arrives (same id when resuming).
    public var claudeSessionID: String?

    /// What the CLI resolved this session's model to, from the init event. The
    /// app launches by alias ("sonnet"), so this is the only place the concrete
    /// id (and hence which generation is running) can be learned.
    public var activeModel: String?

    public init(
        id: ConversationID = ConversationID(),
        restoredTranscript: [ChatTurn] = [],
        alwaysAllowedTools: Set<String> = []
    ) {
        self.id = id
        transcript = TranscriptLog(restored: restoredTranscript)
        approvals = ApprovalQueue(alwaysAllowed: alwaysAllowedTools)
    }

    // MARK: - what a client is told about the whole conversation

    /// `StateCore` as of now (PR 5.4). Derived, never stored: a second copy of
    /// `inTurn` and `approvals.pending.count` is a second thing that can be
    /// wrong.
    ///
    /// `phase` is the SERVER's half of today's `ChatStatus` — `.launching` is the
    /// engine's `.starting` (nothing in the reducer can observe it yet) and
    /// `.failed` is emitted explicitly by the harness-death path, so the three
    /// reachable from here are the three below.
    public func stateCore(phase: ConversationPhase? = nil) -> StateCore {
        StateCore(
            phase: phase ?? (approvals.pending.isEmpty ? (inTurn ? .working : .idle)
                                                       : .awaitingApproval),
            // Queue v1 is 6.1: one exchange is active and nothing waits behind it.
            queueDepth: inTurn ? 1 : 0,
            pendingApprovals: approvals.pending.count,
            harness: claudeSessionID == nil && activeModel == nil
                ? nil
                : HarnessInfo(sessionID: claudeSessionID, resolvedModel: activeModel))
    }

    // MARK: - transcript operations
    //
    // Moved from ChatEngine (`appendTurnsIfNeeded`, `markAssistantTurnComplete`,
    // `appendNotice`, and `continueUtterance`'s transcript half) in PR 5.3. They
    // are `mutating func`s on the state rather than reducer effects because they
    // change conversation state, and an effect is something only the host can
    // do.

    /// Appends the empty assistant turn the first time the reply produces
    /// output, so a turn that never answers (cancelled by a continuation)
    /// leaves no empty bubble. (`ChatEngine.appendTurnsIfNeeded`; the name is
    /// plural because the user's half is appended at send.)
    public mutating func openTurns() {
        guard !turnsAppended else { return }
        turnsAppended = true
        let assistantID = UUID()
        currentAssistantTurnID = assistantID
        transcript.append(ChatTurn(id: assistantID, role: .assistant, text: "", isComplete: false))
    }

    public mutating func markAssistantTurnComplete() {
        if let id = currentAssistantTurnID { transcript.markComplete(id: id) }
        currentAssistantTurnID = nil
    }

    public mutating func appendNotice(_ text: String) {
        transcript.append(ChatTurn(id: UUID(), role: .notice, text: text, isComplete: true))
    }

    /// Invisible repair for a continuation: since no reply audio was heard
    /// (`isContinuation` guarantees it), both the cancelled send's bubble AND
    /// the partial reply bubble come out — the merged re-send replaces them
    /// wholesale. §D.2's `exchangeWithdrawn`, one exchange at a time.
    public mutating func withdrawExchange() {
        if let id = currentUserTurnID { transcript.remove(id: id) }
        currentUserTurnID = nil
        if let id = currentAssistantTurnID { transcript.remove(id: id) }
        currentAssistantTurnID = nil
        turnsAppended = false
    }
}

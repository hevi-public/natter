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

    /// Has this exchange's reply produced anything — text, a tool use, an approval
    /// notice, or an error — i.e. has §D.2's `sent → streaming` been said? Once per
    /// exchange; reset at send. It does NOT mean an assistant row exists (since #103
    /// a row exists only once there is text): see `currentAssistantTurnID`.
    public var replyStarted = false

    /// The user's bubble for the exchange in flight, so a continuation can withdraw it.
    public var currentUserTurnID: UUID?

    /// The assistant row deltas land in: nil before the reply's first text and
    /// BETWEEN content blocks — a block end seals the row (#103), and the next
    /// text opens a fresh one below whatever landed in between (a tool notice).
    public var currentAssistantTurnID: UUID?

    /// Every assistant row this exchange's reply opened, oldest first, so a
    /// continuation can withdraw all of them (`withdrawExchange`). Reset at send
    /// and cleared when the exchange ends (turnDone, barge-in, stop).
    public var replyTurnIDs: [UUID] = []

    /// The exchange in flight — §D.2's input→output pair, client-generated and
    /// carried by every wire message about this turn (PR 5.4). nil between turns.
    /// It does not replace `currentUserTurnID`/`currentAssistantTurnID` yet: those
    /// are the transcript's own row ids, and collapsing all three into one
    /// `ExchangeID`-keyed `TranscriptEntry` is §1.4's change, not this one's.
    public var currentExchangeID: ExchangeID?

    /// Which content block the reply is on: 0 until the first block end the
    /// reducer acts on (in turn, live epoch), then 1, and so on. Counts every
    /// block type the harness reports (thinking and tool_use included), so it is
    /// NOT a row number. Only the wire reads it (`ReplyDelta.blockIndex`,
    /// `replyBlockDone`).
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
    // do. Reshaped for natter#103 (one assistant row per content block): the
    // "open the pair" operation became `markReplyStarted` (a flag, no row) plus
    // `appendReplyText` (the row, on text only).

    /// Flips `replyStarted`; true exactly once per exchange. The reducer and
    /// `SessionServer.markReplyStarted` both emit `turnState(.streaming)` on the
    /// flip and nowhere else, which is what keeps that message once-per-exchange.
    public mutating func markReplyStarted() -> Bool {
        guard !replyStarted else { return false }
        replyStarted = true
        return true
    }

    /// The ONLY thing that opens an assistant row (INV-TRANSCRIPT: one producer;
    /// the wire form is the `replyDelta` the reducer emits beside this call).
    /// Empty text opens nothing — the same rule as `TranscriptLog.appendText` and
    /// the client fold, or the server would hold an empty row the wire never
    /// described.
    ///
    /// `now` stamps the row when this call OPENS it (`ChatTurn.createdAt`,
    /// natter#245) and is not read again: later text lands in the open row
    /// through `TranscriptLog.appendText`, which cannot reach the stamp.
    public mutating func appendReplyText(_ text: String, now: Date) {
        guard !text.isEmpty else { return }
        let id: UUID
        if let open = currentAssistantTurnID {
            id = open
        } else {
            id = UUID()
            currentAssistantTurnID = id
            replyTurnIDs.append(id)
            transcript.append(ChatTurn(
                id: id, role: .assistant, text: "", isComplete: false, createdAt: now))
        }
        transcript.appendText(text, to: id)
    }

    /// The seal: the open assistant row (if any) is complete and no longer the
    /// row deltas land in. Idempotent (`TranscriptLog.markComplete`). Reached from
    /// every block end, every notice append, send, turn end, barge-in and stop —
    /// so an open assistant row is always the transcript's LAST row.
    public mutating func markAssistantTurnComplete() {
        if let id = currentAssistantTurnID { transcript.markComplete(id: id) }
        currentAssistantTurnID = nil
    }

    /// Seals first, then appends: nothing lands under an open bubble. Every notice
    /// the reducer or the host (`SessionServer.postNotice`) appends goes through
    /// here, which is what puts the `[Read…]` line BETWEEN the two halves of a
    /// split reply (#103). `now` is the row's `createdAt`, and the same reading
    /// the caller broadcasts the row's message with.
    public mutating func appendNotice(_ text: String, now: Date) {
        markAssistantTurnComplete()
        transcript.append(ChatTurn(
            id: UUID(), role: .notice, text: text, isComplete: true, createdAt: now))
    }

    /// Invisible repair for a continuation: since no reply audio was heard, the
    /// cancelled send's bubble AND every reply bubble (one per content block since
    /// #103) come out — the merged re-send replaces them wholesale. Notices between
    /// them (tool activity) stay, as before. §D.2's `exchangeWithdrawn`.
    public mutating func withdrawExchange() {
        if let id = currentUserTurnID { transcript.remove(id: id) }
        currentUserTurnID = nil
        for id in replyTurnIDs { transcript.remove(id: id) }
        replyTurnIDs.removeAll()
        currentAssistantTurnID = nil
        replyStarted = false
    }
}

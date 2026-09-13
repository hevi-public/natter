import Foundation
import NatterAgent
import NatterApprovals
import NatterProtocol

// ConversationReducer — the server half of ChatEngine's event loop as a pure
// function, extracted in PR 5.3 (plan §3 Phase 5.3; ADR 0009: "a value type
// `ConversationState` and a pure function
// `ConversationReducer.reduce(&state, event, now) -> [Effect]`", hosted by the
// server rather than living in its own actor so the event path keeps zero awaits
// — hazards G2/G3).
//
// What moved in, from ChatEngine.swift at 0f4fa8b:
//   - the claude cases of `handle(_:)` (1531–1619: blockDone, toolUse,
//     permissionAsk/Cancelled, delta, turnDone incl. the interrupt-ack swallow,
//     ready, failed);
//   - `sendUtterance`'s server half (1881–1904);
//   - `bargeIn` (1811–1830) and `continueUtterance` (1846–1872) minus their
//     client halves;
//   - `appendTurnsIfNeeded`, `markAssistantTurnComplete`, `appendNotice`
//     (1909–1956) — onto `ConversationState`;
//   - `resolve` / `speakAnnouncement`'s queue call (2070–2086).
//
// What did NOT move, and why (plan §1.4 assigns each to the client):
//   - `isContinuation()` and `cueIfSpeechFinished()`. Both are the client's
//     judgement: the first asks "has the user HEARD an answer yet", the second
//     plays a sound when the reply's audio is finished. They read
//     `turnAudioFinishedCount`/`turnSentenceCount`/`turnStartedAt`, which live
//     on the state, and the reducer orders the second one through `.turnEnded`.
//   - the sentence chunker and `replyBuffer` (see `ConversationState`'s note).
//   - `interruptPlayback`, the `.sent` cue, the mic gate, the assembler, the
//     snapshot. The reducer orders the first through `.stopSpeaking` so the
//     deny-all-after-playback-stopped sequence stays the reducer's.
//
// Purity: no clock (every operation takes `now`), no I/O, no actor, no await.
// The one impurity is `UUID()` for new transcript turns, which is what the code
// it replaces does; ids are not asserted in any golden.

// MARK: - events

/// Everything that can move a conversation.
///
/// Enumerated from what the moved code actually consumes, so there is no case
/// here without a call site. §1.3's wider `ClientMessage` vocabulary
/// (`subscribe`, `configureConversation`, `leaseClaim`, …) arrives with the
/// transport in 6.1; PR 5.4 adds the SERVER-side wire messages this reducer
/// already produces.
public enum ConversationEvent: Sendable {
    /// Everything the agent said, verbatim from `NatterAgent.HarnessEvent`.
    case harness(HarnessEvent, speech: SpeechFacts)

    /// One user turn leaves for the agent. `segments` is deliberately absent:
    /// the finalized segments are restored by the client's assembler on a
    /// continuation and the conversation never reads them.
    case send(utterance: String, speech: SpeechFacts)

    /// The user cut the assistant off. `cause` is the trace's `via=` text, built
    /// by whoever detected it (energy, speech, a key, a mic press).
    case bargeIn(cause: String, speech: SpeechFacts)

    /// The user had not finished: the reply is discarded unheard and the sent
    /// fragment is reclaimed, so the exchange is withdrawn rather than ended.
    /// `restoringSegments` is only for the trace line (it counts the client's
    /// finalized segments, which the conversation does not own).
    case continuation(cause: String, restoringSegments: Int)

    /// A human answered a parked approval. `DecisionInput` is the only way in —
    /// natter#81, and the reason this case carries no bare `Bool`.
    case decision(DecisionInput)

    /// The narration race finished, with a phrase or with nothing in time. The
    /// race itself is unstructured and stays in the engine (see
    /// `ChatEngine.narrate`); this is its result coming back on the actor.
    case narrated(requestID: String, phrase: String?)
}

// MARK: - effects

/// What the host must do, in the order given. Nothing here performs I/O; the
/// engine's `apply(_:)` is the only place an effect becomes an action.
///
/// No case requires an `await` — that is the property ADR 0009 trades a separate
/// `Conversation` actor for, and `ConversationEffectTests` asserts it with an
/// exhaustive switch so a new case cannot slip past it.
public enum ConversationEffect: Sendable, Equatable {
    /// Hand one user turn to the agent (`AgentHarness.send`).
    case harnessSend(String)

    /// Ask the agent to stop generating (`AgentHarness.interrupt`). Always
    /// emitted AFTER the deny-all responses: a parked ask holds the turn open,
    /// so the interrupt alone would not end it (verified against the CLI — the
    /// subprocess survives the pair and the next turn works).
    case harnessInterrupt

    /// Reply text the user is still listening for: append it to the sentence
    /// buffer and speak whatever complete sentences that makes. Emitted only
    /// while the turn is live AND its speech epoch still holds.
    case replyText(String)

    /// End of a block (or of an uninterrupted turn): speak what is left in the
    /// buffer, trimmed, and empty it.
    case replyFlush

    /// Drop whatever is buffered unspoken — a new send, or the end of a turn.
    case replyDiscard

    /// Stop playback and invalidate queued speech (`interruptPlayback`). A
    /// client action the reducer ORDERS rather than performs, because its
    /// position is load-bearing: it sits between the `BARGE-IN`/`CONTINUE` line
    /// and the deny-all, which is the order the trace and the probes have. In
    /// 6.2 the client does this itself on its way to sending the interrupt and
    /// this case goes away.
    case stopSpeaking

    /// The turn is over as far as the conversation is concerned: the client
    /// restarts its silence bookkeeping and fires the end-of-speech cue if the
    /// whole reply has been heard (`cueIfSpeechFinished`). An effect and not a
    /// state change because both are the client's.
    case turnEnded

    /// Publish a status. The host keeps its own `if running` guard — a status
    /// written after teardown would contradict `stop()`.
    case status(ChatStatus)

    /// One flight-recorder line, verbatim. The text is the probes' API
    /// (`scripts/check-log-vocabulary.sh`), which is why it is built here rather
    /// than reconstructed by the host.
    case log(String)

    /// The conversation cannot continue (`failAndStop`). Today the host tears the
    /// whole pipeline down; §1.4 notes that a harness death should stop tearing
    /// down the microphone, which is 6.1's change, not this one's.
    case fail(String)

    /// One `ApprovalEffect` from the hosted `ApprovalQueue`, to be applied by
    /// the host's existing applier, in order (PR 5.2).
    case approval(ApprovalEffect)

    /// `pendingApprovals` changed: re-arm the approval hold cue (the client's
    /// single-writer rule, `ChatEngine.rearmApprovalHoldCue`). Emitted exactly
    /// where the engine called it before — after a cancellation, a decision, a
    /// narration result and a deny-all — and nowhere else: a newly parked ask
    /// deliberately does NOT re-arm, because its hold is measured from the
    /// QUESTION being queued, not from the ask arriving.
    case rearmApprovalHold
}

// MARK: - the reducer

public enum ConversationReducer {
    /// One event, applied to the state, returning what the host must do.
    public static func reduce(
        _ state: inout ConversationState, _ event: ConversationEvent, now: Date
    ) -> [ConversationEffect] {
        switch event {
        case .harness(let harnessEvent, let speech):
            return harness(&state, harnessEvent, speech: speech, now: now)

        case .send(let utterance, let speech):
            return send(&state, utterance: utterance, speech: speech, now: now)

        case .bargeIn(let cause, let speech):
            return bargeIn(&state, cause: cause, speaking: speech.speaking)

        case .continuation(let cause, let restoringSegments):
            return continuation(&state, cause: cause, restoringSegments: restoringSegments)

        case .decision(let input):
            // A stale id is not found by `decide` and is logged, never an error.
            return state.approvals.decide(input).map { .approval($0) } + [.rearmApprovalHold]

        case .narrated(let requestID, let phrase):
            // The queue decides whether this is still the ask in front of the
            // user, and composes the line — it is the only producer of a spoken
            // announcement (ADR 0010 §1), which is why the PHRASE goes in.
            //
            // The hold cue's lead-in is measured from the QUESTION, not from the
            // ask landing: with the narrator's head start in between, re-arming
            // at arrival would start the count early and drop the ping onto the
            // announcement it is supposed to wait behind.
            return state.approvals
                .narrationResult(requestID: requestID, phrase: phrase, now: now)
                .map { .approval($0) } + [.rearmApprovalHold]
        }
    }

    // MARK: the agent

    private static func harness(
        _ state: inout ConversationState, _ event: HarnessEvent,
        speech: SpeechFacts, now: Date
    ) -> [ConversationEffect] {
        switch event {
        case .ready(let session, let model):
            // Arrives on every init event: resume keeps the same id, a fresh
            // session delivers a new one.
            state.claudeSessionID = session
            if let model { state.activeModel = model }
            return []

        case .delta(let text):
            guard state.inTurn else { return [] }
            state.openTurns()
            if let id = state.currentAssistantTurnID { state.transcript.appendText(text, to: id) }
            // The transcript keeps the text of a cancelled turn (it was really
            // said); only the AUDIO is dropped, by the epoch.
            guard speech.epoch == state.turnEpoch else { return [] }
            return [.replyText(text)]

        case .blockDone:
            guard state.inTurn, speech.epoch == state.turnEpoch else { return [] }
            return [.replyFlush]

        case .toolUse(let name):
            guard state.inTurn else { return [] }
            state.openTurns()
            state.appendNotice("[\(name)…]")
            return []

        case .permissionAsk(let ask):
            // Auto-allow by a standing rule, or park and announce the first one:
            // `ApprovalQueue.ask` decides which and returns the effects in the
            // order they must happen. No `.rearmApprovalHold` here — see that
            // case's doc.
            return state.approvals.ask(ask).map { .approval($0) }

        case .permissionCancelled(let requestID):
            return state.approvals.cancelled(requestID: requestID)
                .map { .approval($0) } + [.rearmApprovalHold]

        case .turnDone(let isError, let message):
            return turnDone(&state, isError: isError, message: message, speech: speech)

        case .died(let reason):
            return [.fail("claude process died: \(reason)")]
        }
    }

    private static func turnDone(
        _ state: inout ConversationState, isError: Bool, message: String?, speech: SpeechFacts
    ) -> [ConversationEffect] {
        // Our own interrupt() comes back as a turnDone err=true. If a
        // continuation already re-sent by the time the ack arrives, this
        // event describes the CANCELLED turn — swallowing it is the only
        // correct move (acting on it painted a phantom error notice and
        // cleared inTurn under the live turn, field trace). Nothing else
        // happens for a swallowed ack: not the status, not the end-of-speech
        // cue, not the buffer.
        if isError, state.pendingInterruptAcks > 0 {
            state.pendingInterruptAcks -= 1
            return [.log("interrupt ack consumed (\(state.pendingInterruptAcks) still pending)")]
        }
        var effects: [ConversationEffect] = []
        if state.inTurn {
            if isError {
                state.openTurns()
                state.markAssistantTurnComplete()
                state.appendNotice("claude error: \(message ?? "(turn aborted)")")
            } else {
                if speech.epoch == state.turnEpoch { effects.append(.replyFlush) }
                state.markAssistantTurnComplete()
            }
        }
        state.inTurn = false
        effects.append(.replyDiscard)
        effects.append(.turnEnded)
        // `!speaking`: the reply's audio may still be playing, and `.listening`
        // would contradict it. `.speaking`'s own end re-publishes the status.
        if !speech.speaking { effects.append(.status(.listening)) }
        return effects
    }

    // MARK: the user

    private static func send(
        _ state: inout ConversationState, utterance: String, speech: SpeechFacts, now: Date
    ) -> [ConversationEffect] {
        state.inTurn = true
        state.turnEpoch = speech.epoch
        state.turnStartedAt = now
        state.turnSentenceCount = 0
        state.turnAudioFinishedCount = 0
        state.endOfSpeechCuePending = true
        state.turnsAppended = false
        state.currentAssistantTurnID = nil
        // The user's bubble appears the moment the send happens; a continuation
        // that cancels this send removes it again.
        let userID = UUID()
        state.currentUserTurnID = userID
        state.transcript.append(ChatTurn(id: userID, role: .user, text: utterance, isComplete: true))
        return [
            .log("SEND \(String(utterance.prefix(80)))"),
            .replyDiscard,
            .status(.thinking),
            .harnessSend(utterance),
        ]
    }

    private static func bargeIn(
        _ state: inout ConversationState, cause: String, speaking: Bool
    ) -> [ConversationEffect] {
        var effects: [ConversationEffect] = [
            .log("BARGE-IN [spk=\(speaking ? 1 : 0) turn=\(state.inTurn ? 1 : 0)] via=\(cause)"),
            .stopSpeaking,
        ]
        // Deny first, THEN interrupt: a parked ask holds the turn open, so the
        // interrupt alone would not end it.
        effects += denyAll(&state, reason: "barge-in", note: "interrupted")
        if state.inTurn {
            effects.append(.harnessInterrupt)
            state.pendingInterruptAcks += 1
            state.inTurn = false
        }
        state.markAssistantTurnComplete()
        state.appendNotice("[interrupted]")
        effects.append(.status(.listening))
        return effects
    }

    private static func continuation(
        _ state: inout ConversationState, cause: String, restoringSegments: Int
    ) -> [ConversationEffect] {
        var effects: [ConversationEffect] = [
            .log("CONTINUE [restoring \(restoringSegments) segments, turn=\(state.inTurn ? 1 : 0)] via=\(cause)"),
            .stopSpeaking,
        ]
        effects += denyAll(&state, reason: "continuation", note: "interrupted")
        if state.inTurn {
            effects.append(.harnessInterrupt)
            state.pendingInterruptAcks += 1
        }
        state.inTurn = false
        state.withdrawExchange()
        effects.append(.status(.listening))
        return effects
    }

    /// Refuses everything still parked, so the agent is never left waiting — and
    /// a resumed session has no dangling tool_use. The message is the same for
    /// both interrupting paths; `ChatEngine.stopInternal` keeps its own call with
    /// the teardown wording.
    private static func denyAll(
        _ state: inout ConversationState, reason: String, note: String?
    ) -> [ConversationEffect] {
        state.approvals
            .denyAll(reason: reason, message: "Interrupted by the user.", note: note)
            .map { .approval($0) } + [.rearmApprovalHold]
    }
}

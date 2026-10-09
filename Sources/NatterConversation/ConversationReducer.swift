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

    /// One user turn leaves for the agent. The exchange id is the CLIENT's by
    /// plan §1.3 — it names the input→output pair before the server has seen it,
    /// which is what makes a re-send idempotent and a withdrawal nameable.
    /// `segments` is deliberately absent: the finalized segments are restored by
    /// the client's assembler on a continuation and the conversation never reads
    /// them.
    ///
    /// `origin` is where the utterance came from (natter#243): it marks the user
    /// row this makes and rides on `exchangeAccepted`. It has no default, so a
    /// caller cannot leave it out by accident and mark the turn unknown without
    /// anything noticing: a send that really does not know says `origin: nil`,
    /// which marks neither the row nor the message and leaves both as they were
    /// before there was an origin. The one production route to this event,
    /// `SessionServer.HostEvent.send`, always passes the utterance's source.
    case send(utterance: String, exchangeID: ExchangeID, speech: SpeechFacts,
              origin: TurnOrigin?)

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
    /// race itself is unstructured and lives in `NatterApprovals.NarrationRace`;
    /// this is its result coming back on the host's actor.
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
    /// (CONVENTIONS.md §5: typed events are the probes' API; `scripts/lib/trace.sh`
    /// reads them since PR 8.5), which is why it is built here rather than
    /// reconstructed by the host.
    case log(String)

    /// The conversation cannot continue (`failAndStop`). Today the host tears the
    /// whole pipeline down; §1.4 notes that a harness death should stop tearing
    /// down the microphone, which is 6.1's change, not this one's.
    case fail(String)

    /// One `ApprovalEffect` from the hosted `ApprovalQueue`, to be applied by
    /// the host's existing applier, in order (PR 5.2).
    case approval(ApprovalEffect)

    /// One sequenced conversation message for every subscribed client
    /// (`NatterProtocol.ServerMessage`, PR 5.4).
    ///
    /// Consumed since PR 6.1: `SessionServer.publish` stamps each one with a `Seq`
    /// and broadcasts it to every subscriber, and since PR 6.3 `Projection` folds
    /// them into the client's own transcript (verified in `SessionServer.swift#publish`,
    /// 2026-09-22). What holds the sequence honest is still a golden per
    /// transition-table row (`Tests/NatterConversationTests/Goldens/`).
    case emit(ServerMessage)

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

        case .send(let utterance, let exchangeID, let speech, let origin):
            return send(&state, utterance: utterance, exchangeID: exchangeID,
                        speech: speech, origin: origin, now: now)

        case .bargeIn(let cause, let speech):
            return bargeIn(&state, cause: cause, speaking: speech.speaking, now: now)

        case .continuation(let cause, let restoringSegments):
            return continuation(&state, cause: cause, restoringSegments: restoringSegments,
                                now: now)

        case .decision(let input):
            return decision(&state, input, now: now)

        case .narrated(let requestID, let phrase):
            // The queue decides whether this is still the ask in front of the
            // user, and composes the line — it is the only producer of a spoken
            // announcement (ADR 0010 §1), which is why the PHRASE goes in.
            //
            // The hold cue's lead-in is measured from the QUESTION, not from the
            // ask landing: with the narrator's head start in between, re-arming
            // at arrival would start the count early and drop the ping onto the
            // announcement it is supposed to wait behind.
            let approvalEffects = state.approvals
                .narrationResult(requestID: requestID, phrase: phrase)
            var effects = approvalEffects.map { ConversationEffect.approval($0) }
            // The line comes out of the queue's own `.speak` effect rather than
            // being composed again here: one producer (ADR 0010 §1).
            for case .speak(let line, _) in approvalEffects {
                effects.append(.emit(.approvalPhrased(
                    ApprovalID(rawValue: requestID), spokenAnnouncement: line)))
            }
            return effects + [.rearmApprovalHold]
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
            return [.emit(.stateCore(state.stateCore()))]

        case .delta(let text):
            guard state.inTurn else { return [] }
            var effects = markReplyStarted(&state, now: now)
            // The single producer of assistant rows; opens one only for non-empty text.
            state.appendReplyText(text, now: now)
            if let exchangeID = state.currentExchangeID {
                // BEFORE the epoch guard: the text was really produced, and
                // whether to SPEAK it is the client's call, taken with its own
                // speech epoch (`ReplyDelta`'s doc).
                effects.append(.emit(.replyDelta(ReplyDelta(
                    exchangeID: exchangeID, blockIndex: state.replyBlockIndex, text: text))))
            }
            // The transcript keeps the text of a cancelled turn (it was really
            // said); only the AUDIO is dropped, by the epoch.
            guard speech.epoch == state.turnEpoch else { return effects }
            return effects + [.replyText(text)]

        case .blockDone:
            // The seal sits inside BOTH guards (decision on #112, 2026-09-01), and so
            // does its wire form: `replyBlockDone` is what tells the client to seal,
            // so it must go out exactly when the server seals — or the two copies of
            // the transcript disagree about `isComplete` (INV-TRANSCRIPT).
            guard state.inTurn, speech.epoch == state.turnEpoch else { return [] }
            var effects: [ConversationEffect] = []
            if let exchangeID = state.currentExchangeID {
                effects.append(.emit(.replyBlockDone(exchangeID, blockIndex: state.replyBlockIndex)))
            }
            state.replyBlockIndex += 1
            state.markAssistantTurnComplete()
            return effects + [.replyFlush]

        case .toolUse(let name, let rawArgument, let rawArgumentIsStructured, let fileEdit):
            guard state.inTurn else { return [] }
            var effects = markReplyStarted(&state, now: now)
            // The transcript notice is the pre-wire rendering of `toolActivity`;
            // §1.4 turns it into a `TranscriptEntry(.toolActivity)` the client
            // composes, which is why there is no `.notice` emitted beside it.
            // `appendNotice` seals the open row first, so the line lands between
            // the two halves of a split reply.
            //
            // The line is the approval describer's, computed here once and
            // carried on the wire, since the client fold cannot import
            // NatterApprovals (natter#167).
            let summary = PermissionAsk.writtenDescription(
                toolName: name, rawArgument: rawArgument,
                rawArgumentIsStructured: rawArgumentIsStructured)
            state.appendNotice(ToolActivity.transcriptText(summary: summary), now: now)
            if let exchangeID = state.currentExchangeID {
                effects.append(.emit(.toolActivity(ToolActivity(
                    exchangeID: exchangeID, toolName: name, friendlyName: name,
                    summary: summary, phase: .started, fileEdit: fileEdit))))
            }
            return effects

        case .permissionAsk(let ask):
            return permissionAsk(&state, ask, now: now)

        case .permissionCancelled(let requestID):
            let wasParked = state.approvals.pending.contains { $0.requestID == requestID }
            var effects = state.approvals.cancelled(requestID: requestID)
                .map { ConversationEffect.approval($0) }
            if wasParked {
                effects.append(.emit(.approvalCancelled(
                    ApprovalID(rawValue: requestID), reason: "the agent withdrew the request")))
                effects.append(.emit(.stateCore(state.stateCore())))
            }
            return effects + [.rearmApprovalHold]

        case .turnDone(let isError, let message):
            return turnDone(&state, isError: isError, message: message,
                            speech: speech, now: now)

        case .died(let reason):
            return [
                .emit(.conversationFailed(reason: .harnessDied(reason))),
                .emit(.stateCore(state.stateCore(phase: .failed))),
                .fail("claude process died: \(reason)"),
            ]
        }
    }

    private static func turnDone(
        _ state: inout ConversationState, isError: Bool, message: String?,
        speech: SpeechFacts, now: Date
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
        let exchangeID = state.currentExchangeID
        var notice: String?
        if state.inTurn {
            if isError {
                effects += markReplyStarted(&state, now: now)   // wire-identical `.streaming`; no row
                notice = "claude error: \(message ?? "(turn aborted)")"
                state.appendNotice(notice!, now: now)            // seals, then appends
            } else {
                if speech.epoch == state.turnEpoch { effects.append(.replyFlush) }
                state.markAssistantTurnComplete()
            }
        }
        state.inTurn = false
        state.currentExchangeID = nil
        // The exchange is over: a later continuation must not silently remove
        // finished bubbles (the fold forgets its indices on `.done` the same way).
        state.replyTurnIDs.removeAll()
        effects.append(.replyDiscard)
        if let exchangeID {
            effects.append(.emit(.turnState(TurnStateChange(
                exchangeID: exchangeID, state: .done(isError ? .error : .ok), at: now))))
            if let notice {
                effects.append(.emit(.notice(Notice(
                    exchangeID: exchangeID, kind: .error, text: notice))))
            }
        }
        effects.append(.emit(.stateCore(state.stateCore())))
        effects.append(.turnEnded)
        // `!speaking`: the reply's audio may still be playing, and `.listening`
        // would contradict it. `.speaking`'s own end re-publishes the status.
        if !speech.speaking { effects.append(.status(.listening)) }
        return effects
    }

    /// A parked ask: announced to the user, or answered by a standing rule.
    private static func permissionAsk(
        _ state: inout ConversationState, _ ask: PermissionAsk, now: Date
    ) -> [ConversationEffect] {
        // Auto-allow by a standing rule, or park and announce the first one:
        // `ApprovalQueue.ask` decides which and returns the effects in the order
        // they must happen. No `.rearmApprovalHold` here — see that case's doc.
        let autoAllowed = state.approvals.alwaysAllowed.contains(ask.toolName)
        var effects = state.approvals.ask(ask).map { ConversationEffect.approval($0) }
        if autoAllowed {
            // Resolved by policy, not by anybody answering now: `via: .policy`,
            // which is precisely a case `DecisionSource` refuses to have
            // (natter#81). The decision it replays is the `allowAlways` a person
            // gave at an earlier ask.
            effects.append(.emit(.approvalResolved(NatterProtocol.ApprovalResolved(
                id: ApprovalID(rawValue: ask.requestID), decision: .allowAlways,
                via: .policy, byClient: nil, at: now))))
            // The transcript line is NOT emitted here. `ApprovalQueue.ask` returns it
            // as `.openTurn` + `.notice(…)`, which the HOST applies — after this list
            // — and the host's `postNotice` is what puts it on the wire, in that
            // position. Emitting it here as well gave a client the line BEFORE the
            // assistant row it belongs after, which is what the PR 6.3 consistency
            // check caught on the first run (see the `.decision` case below).
            return effects
        }
        effects.append(.emit(.approvalRequested(request(for: ask, in: state))))
        if let exchangeID = state.currentExchangeID {
            effects.append(.emit(.turnState(TurnStateChange(
                exchangeID: exchangeID, state: .awaitingApproval, at: now))))
        }
        effects.append(.emit(.stateCore(state.stateCore())))
        return effects
    }

    /// One human answer. The `ApprovalRequest` the client answered is gone from
    /// the queue by the time `decide` returns, so its friendly name is read first.
    private static func decision(
        _ state: inout ConversationState, _ input: DecisionInput, now: Date
    ) -> [ConversationEffect] {
        let ask = state.approvals.pending.first { $0.requestID == input.requestID }
        // A stale id is not found by `decide` and is logged, never an error.
        var effects = state.approvals.decide(input).map { ConversationEffect.approval($0) }
        if let ask {
            effects.append(.emit(.approvalResolved(NatterProtocol.ApprovalResolved(
                id: ApprovalID(rawValue: ask.requestID), decision: input.decision,
                via: via(input.source), byClient: nil, at: now))))
            // ONE PRODUCER PER TRANSCRIPT ROW, and this is not it (PR 6.3).
            //
            // `ApprovalQueue.decide` returns `[… , .openTurn, .notice("[Bash —
            // allowed once]")]` and the HOST applies both, in that order, after this
            // list: the assistant row is opened first and the line goes under it.
            // Everything emitted HERE is broadcast while `handle` is still running —
            // i.e. before any of that — so a notice emitted here reached a client
            // ahead of the row it follows. Measured, not reasoned: it was the first
            // and only thing the strict wire/server comparison reported
            // ("transcript[1] role wire=notice legacy=assistant"). The host's
            // `SessionServer.postNotice` is the producer, which puts the message
            // exactly where the row it describes is.
            // §D.2: awaitingApproval → streaming once everything parked is
            // answered. The agent's turn was never not streaming — it was the
            // tool that was waiting.
            if state.approvals.pending.isEmpty, state.inTurn,
               let exchangeID = state.currentExchangeID {
                effects.append(.emit(.turnState(TurnStateChange(
                    exchangeID: exchangeID, state: .streaming, at: now))))
            }
            effects.append(.emit(.stateCore(state.stateCore())))
        }
        return effects + [.rearmApprovalHold]
    }

    /// `NatterApprovals.DecisionSource` → the wire's wider `DecisionVia`. `.ui`
    /// becomes `.touch`, which is §D.4's name for "answered on the card" — the
    /// CLI's y/a/n keys included, there being no separate case for a keypress that
    /// is not an utterance.
    private static func via(_ source: DecisionSource) -> DecisionVia {
        switch source {
        case .voice: return .voice
        case .typed: return .typed
        case .ui: return .touch
        }
    }

    /// The wire form of a parked ask. `spokenAnnouncement` is the DETERMINISTIC
    /// line, composed by the one producer (`ApprovalPhrasing`); a narrated
    /// upgrade follows as `approvalPhrased`, and ADR 0010's rule is that a client
    /// already speaking ignores it.
    private static func request(
        for ask: PermissionAsk, in state: ConversationState
    ) -> ApprovalRequest {
        ApprovalRequest(
            id: ApprovalID(rawValue: ask.requestID),
            conversationID: state.id,
            exchangeID: state.currentExchangeID,
            toolName: ask.toolName,
            friendlyName: ask.friendlyName,
            summary: ask.inputSummary,
            rawArgument: ask.rawArgument,
            rawArgumentIsStructured: ask.rawArgumentIsStructured,
            spokenAnnouncement: ask.spokenAnnouncement,
            askedAt: ask.askedAt)
    }

    /// Says `sent → streaming` on the wire the first time this exchange produces
    /// anything (first text, first tool use, or an error before either) — §D.2's
    /// "the turn has produced something". Appends NO row: since #103 assistant rows
    /// open on text only (`ConversationState.appendReplyText`).
    private static func markReplyStarted(
        _ state: inout ConversationState, now: Date
    ) -> [ConversationEffect] {
        guard state.markReplyStarted(), let exchangeID = state.currentExchangeID else { return [] }
        return [.emit(.turnState(TurnStateChange(exchangeID: exchangeID, state: .streaming, at: now)))]
    }

    // MARK: the user

    private static func send(
        _ state: inout ConversationState, utterance: String, exchangeID: ExchangeID,
        speech: SpeechFacts, origin: TurnOrigin?, now: Date
    ) -> [ConversationEffect] {
        state.inTurn = true
        state.currentExchangeID = exchangeID
        state.replyBlockIndex = 0
        state.turnEpoch = speech.epoch
        state.turnStartedAt = now
        state.turnSentenceCount = 0
        state.turnAudioFinishedCount = 0
        state.endOfSpeechCuePending = true
        state.replyStarted = false
        state.replyTurnIDs.removeAll()
        // A row still open here would be one the client never interrupted; seal it so
        // the user row never lands under an open bubble (an open row is always last).
        state.markAssistantTurnComplete()
        // The user's bubble appears the moment the send happens; a continuation
        // that cancels this send removes it again.
        let userID = UUID()
        state.currentUserTurnID = userID
        state.transcript.append(ChatTurn(
            id: userID, role: .user, text: utterance, isComplete: true,
            origin: origin, createdAt: now))
        return [
            .log("SEND \(String(utterance.prefix(80)))"),
            .emit(.exchangeAccepted(ExchangeAccepted(
                exchangeID: exchangeID, input: utterance, queuePosition: 0, acceptedAt: now,
                origin: origin))),
            .emit(.turnState(TurnStateChange(exchangeID: exchangeID, state: .sent, at: now))),
            .emit(.stateCore(state.stateCore())),
            .replyDiscard,
            .status(.thinking),
            .harnessSend(utterance),
        ]
    }

    private static func bargeIn(
        _ state: inout ConversationState, cause: String, speaking: Bool, now: Date
    ) -> [ConversationEffect] {
        var effects: [ConversationEffect] = [
            .log("BARGE-IN [spk=\(speaking ? 1 : 0) turn=\(state.inTurn ? 1 : 0)] via=\(cause)"),
            .stopSpeaking,
        ]
        // INV-DENYALL-before-interrupt: see docs/invariants/INV-DENYALL-before-interrupt.md
        // Deny first, THEN interrupt: a parked ask holds the turn open, so the
        // interrupt alone would not end it.
        effects += denyAll(&state, reason: "barge-in", note: "interrupted", now: now)
        let exchangeID = state.currentExchangeID
        if state.inTurn {
            effects.append(.harnessInterrupt)
            state.pendingInterruptAcks += 1
            state.inTurn = false
        }
        state.currentExchangeID = nil
        state.replyTurnIDs.removeAll()
        // `appendNotice` seals the open row before the line lands (#103).
        state.appendNotice("[interrupted]", now: now)
        if let exchangeID {
            effects.append(.emit(.turnState(TurnStateChange(
                exchangeID: exchangeID, state: .done(.interrupted), at: now))))
            effects.append(.emit(.notice(Notice(
                exchangeID: exchangeID, kind: .info, text: "[interrupted]"))))
        }
        effects.append(.emit(.stateCore(state.stateCore())))
        effects.append(.status(.listening))
        return effects
    }

    private static func continuation(
        _ state: inout ConversationState, cause: String, restoringSegments: Int, now: Date
    ) -> [ConversationEffect] {
        var effects: [ConversationEffect] = [
            .log("CONTINUE [restoring \(restoringSegments) segments, turn=\(state.inTurn ? 1 : 0)] via=\(cause)"),
            .stopSpeaking,
        ]
        effects += denyAll(&state, reason: "continuation", note: "interrupted", now: now)
        if state.inTurn {
            effects.append(.harnessInterrupt)
            state.pendingInterruptAcks += 1
        }
        state.inTurn = false
        if let exchangeID = state.currentExchangeID {
            // Withdrawn, not done: §D.2 has no outcome for it, because the text
            // comes back in the next utterance and the pair never completed.
            effects.append(.emit(.exchangeWithdrawn(exchangeID, reason: .continuation)))
        }
        state.currentExchangeID = nil
        state.withdrawExchange()
        effects.append(.emit(.stateCore(state.stateCore())))
        effects.append(.status(.listening))
        return effects
    }

    /// Refuses everything still parked, so the agent is never left waiting — and
    /// a resumed session has no dangling tool_use. The message is the same for
    /// both interrupting paths; `ChatEngine.stopInternal` keeps its own call with
    /// the teardown wording.
    private static func denyAll(
        _ state: inout ConversationState, reason: String, note: String?, now: Date
    ) -> [ConversationEffect] {
        let refused = state.approvals.pending
        var effects = state.approvals
            .denyAll(reason: reason, message: "Interrupted by the user.", note: note)
            .map { ConversationEffect.approval($0) }
        // One `approvalResolved` per refused ask, `via: .interrupt` — a
        // resolution nobody gave, which is why it is not a `DecisionSource`.
        for ask in refused {
            effects.append(.emit(.approvalResolved(NatterProtocol.ApprovalResolved(
                id: ApprovalID(rawValue: ask.requestID), decision: .deny,
                via: .interrupt, byClient: nil, at: now))))
        }
        return effects + [.rearmApprovalHold]
    }
}

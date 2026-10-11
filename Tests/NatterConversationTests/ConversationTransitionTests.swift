import Foundation
import NatterAgent
import NatterApprovals
import NatterConversation
import NatterProtocol
import Testing

/// The transition table from `docs/design/2026-09-12-target-architecture.md` §D.2,
/// as rows (plan §1.5: "Transition table is in the design doc (§D.2) and becomes
/// `NatterConversationTests` rows").
///
/// Read in 5.3's vocabulary: there is no exchange queue yet, so §D.2's
/// `accept → queued → sent` is one `send` (`ADR 0009`'s "`inTurn` is
/// `phase == .active`" arrives with the queue in 6.1), and `streaming` is
/// `inTurn` with at least one delta seen. Every row states the effects by KIND;
/// the payloads and the orderings that are behaviour — deny-all before the
/// interrupt, the interrupt-ack accounting, the withdrawal — are asserted
/// individually below, because a kind list cannot say what matters about them.
struct ConversationTransitionTests {
    // MARK: fixtures

    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    /// Fixed ids so the wire goldens are not a fresh UUID every run. The
    /// conversation's id is injectable for exactly this reason; the exchange id is
    /// the client's to choose, so a test simply chooses one.
    static let conversationID = ConversationID(
        rawValue: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!)
    static let exchangeID = ExchangeID(
        rawValue: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!)
    /// Nothing is playing and the turn's speech epoch still holds — the ordinary
    /// case, and the one every row uses unless it is about the exception.
    static let live = SpeechFacts(epoch: 7, speaking: false)

    static func ask(_ tool: String = "Bash", id: String = "req-1") -> PermissionAsk {
        PermissionAsk(
            requestID: id, toolName: tool, displayName: tool,
            inputSummary: "do the thing", rawArgument: "do the thing", askedAt: t0)
    }

    /// A fresh conversation, optionally driven through some events first.
    static func state(
        after events: [ConversationEvent] = [], alwaysAllowed: Set<String> = []
    ) -> ConversationState {
        var state = ConversationState(id: conversationID, alwaysAllowedTools: alwaysAllowed)
        for event in events {
            _ = ConversationReducer.reduce(&state, event, now: t0)
        }
        return state
    }

    @discardableResult
    static func reduce(
        _ state: inout ConversationState, _ event: ConversationEvent, now: Date = t0
    ) -> [ConversationEffect] {
        ConversationReducer.reduce(&state, event, now: now)
    }

    static let sent: [ConversationEvent] = [
        .send(utterance: "what time is it", exchangeID: exchangeID, speech: live, origin: nil),
    ]
    static let streaming: [ConversationEvent] = sent + [.harness(.delta("It is "), speech: live)]

    // MARK: the table

    struct Row: Sendable, CustomStringConvertible {
        let description: String
        let given: [ConversationEvent]
        let when: ConversationEvent
        /// What the reducer must return, by kind. `.emit` is excluded: the wire
        /// messages are the same transitions said a second way, and
        /// `ConversationWireTests` pins them as a golden rather than counting
        /// them here.
        let effects: [EffectKind]
        /// Is a turn in flight afterwards? (§D.2's `phase`, as the boolean 5.3
        /// still has.)
        let inTurn: Bool
    }

    static let table: [Row] = [
        Row(description: "(none) --send--> sent: the SEND line, the reply buffer, .thinking, the harness write",
            given: [],
            when: .send(utterance: "hello", exchangeID: exchangeID, speech: live, origin: nil),
            effects: [.log, .replyDiscard, .status, .harnessSend], inTurn: true),
        Row(description: "sent --textDelta--> streaming: the text is spoken",
            given: sent, when: .harness(.delta("Half past four."), speech: live),
            effects: [.replyText], inTurn: true),
        Row(description: "sent --ready--> sent: the harness's own facts change nothing else",
            given: sent, when: .harness(.ready(session: "s-1", model: "m-1"), speech: live),
            effects: [], inTurn: true),
        Row(description: "streaming --toolStarted--> streaming: a notice, no effect",
            given: streaming, when: .harness(.toolUse(name: "Bash", rawArgument: "ls Sources", rawArgumentIsStructured: false), speech: live),
            effects: [], inTurn: true),
        Row(description: "streaming --blockDone--> streaming: the buffer is flushed",
            given: streaming, when: .harness(.blockDone, speech: live),
            effects: [.replyFlush], inTurn: true),
        Row(description: "streaming --turnDone(.ok)--> done(ok): flush, clear, end, .listening",
            given: streaming, when: .harness(.turnDone(isError: false, message: nil), speech: live),
            effects: [.replyFlush, .replyDiscard, .turnEnded, .status], inTurn: false),
        Row(description: "streaming --turnDone(.error)--> done(error): no flush, a notice instead",
            given: streaming,
            when: .harness(.turnDone(isError: true, message: "(turn aborted)"), speech: live),
            effects: [.replyDiscard, .turnEnded, .status], inTurn: false),
        Row(description: "streaming --turnDone(.ok) while speaking--> done(ok) with no status (the reply is still playing)",
            given: streaming,
            when: .harness(.turnDone(isError: false, message: nil),
                           speech: SpeechFacts(epoch: 7, speaking: true)),
            effects: [.replyFlush, .replyDiscard, .turnEnded], inTurn: false),
        Row(description: "streaming --approvalRequested--> awaitingApproval: cue then narrate",
            given: streaming, when: .harness(.permissionAsk(ask()), speech: live),
            effects: [.approval, .approval], inTurn: true),
        Row(description: "awaitingApproval --approvalResolved--> streaming",
            given: streaming + [.harness(.permissionAsk(ask()), speech: live)],
            when: .decision(DecisionInput(requestID: "req-1", decision: .allowOnce, source: .ui)),
            effects: [.approval, .approval, .approval, .approval, .approval, .approval,
                      .rearmApprovalHold],
            inTurn: true),
        Row(description: "awaitingApproval --approvalCancelled--> streaming",
            given: streaming + [.harness(.permissionAsk(ask()), speech: live)],
            when: .harness(.permissionCancelled(requestID: "req-1"), speech: live),
            effects: [.approval, .rearmApprovalHold], inTurn: true),
        Row(description: "streaming --interrupt(.bargeIn)--> done(interrupted): stop, deny, THEN interrupt",
            given: streaming, when: .bargeIn(cause: "manual", speech: live),
            effects: [.log, .stopSpeaking, .rearmApprovalHold, .harnessInterrupt, .status],
            inTurn: false),
        Row(description: "sent --interrupt(.continuation)--> withdrawn",
            given: sent, when: .continuation(cause: "typed", restoringSegments: 2),
            effects: [.log, .stopSpeaking, .rearmApprovalHold, .harnessInterrupt, .status],
            inTurn: false),
        Row(description: "idle --interrupt(.bargeIn)--> idle: nothing to interrupt, still announced",
            given: [], when: .bargeIn(cause: "manual", speech: live),
            effects: [.log, .stopSpeaking, .rearmApprovalHold, .status], inTurn: false),
        Row(description: "any --harness died--> failed",
            given: streaming, when: .harness(.died("exit 1"), speech: live),
            effects: [.fail], inTurn: true),
        Row(description: "idle --textDelta--> idle: a delta with no turn is dropped whole",
            given: [], when: .harness(.delta("stray"), speech: live),
            effects: [], inTurn: false),
        Row(description: "idle --blockDone--> idle",
            given: [], when: .harness(.blockDone, speech: live),
            effects: [], inTurn: false),
    ]

    @Test("the §D.2 transition table", arguments: table)
    func transition(_ row: Row) {
        var state = Self.state(after: row.given)
        let effects = Self.reduce(&state, row.when)
        #expect(effects.filter { $0.kind != .emit }.map(\.kind) == row.effects)
        #expect(state.inTurn == row.inTurn)
    }

    // MARK: the orderings that are behaviour

    @Test("a barge-in refuses every parked ask BEFORE it interrupts the agent")
    func denyAllPrecedesTheInterrupt() {
        var state = Self.state(after: Self.streaming + [
            .harness(.permissionAsk(Self.ask("Bash", id: "req-1")), speech: Self.live),
            .harness(.permissionAsk(Self.ask("Write", id: "req-2")), speech: Self.live),
        ])
        let effects = Self.reduce(&state, .bargeIn(cause: "energy", speech: Self.live))
        let responses = effects.indices.filter {
            if case .approval(.respond) = effects[$0] { return true } else { return false }
        }
        let interrupt = effects.firstIndex(of: .harnessInterrupt)
        #expect(responses.count == 2, "both parked asks are answered")
        #expect(interrupt != nil)
        #expect(responses.allSatisfy { $0 < interrupt! },
                "a parked ask holds the turn open, so the interrupt alone would not end it")
        // And every one of them denies, on the authority of the refusal — never
        // an allow nobody gave (natter#81).
        for index in responses {
            guard case .approval(.respond(let response)) = effects[index] else { continue }
            #expect(response.allow == false)
            #expect(response.authority == .refusedAll(
                reason: "barge-in", message: "Interrupted by the user."))
        }
        #expect(state.approvals.pending.isEmpty)
    }

    @Test("one interrupt is one swallowed error turnDone, and the next one is real")
    func interruptAckAccounting() {
        var state = Self.state(after: Self.streaming)
        _ = Self.reduce(&state, .bargeIn(cause: "manual", speech: Self.live))
        #expect(state.pendingInterruptAcks == 1)
        // The user speaks again and the merged thought is re-sent, so a turn is
        // live when the cancelled turn's ack finally arrives.
        _ = Self.reduce(&state, .send(utterance: "hello again", exchangeID: Self.exchangeID,
                                      speech: Self.live, origin: nil))
        let turnsBefore = state.transcript.turns.count

        let swallowed = Self.reduce(
            &state, .harness(.turnDone(isError: true, message: nil), speech: Self.live))
        #expect(swallowed == [.log("interrupt ack consumed (0 still pending)")])
        #expect(state.pendingInterruptAcks == 0)
        #expect(state.inTurn, "the live turn must survive the late ack (field trace)")
        #expect(state.transcript.turns.count == turnsBefore,
                "and no phantom \"claude error\" notice")

        // The SECOND error turnDone has no ack to consume: it is the live turn
        // really failing, and it says so.
        let real = Self.reduce(
            &state, .harness(.turnDone(isError: true, message: "(turn aborted)"), speech: Self.live))
        #expect(real.filter { $0.kind != .emit }.map(\.kind)
            == [.replyDiscard, .turnEnded, .status])
        #expect(state.inTurn == false)
        #expect(state.transcript.turns.last?.role == .notice)
        #expect(state.transcript.turns.last?.text == "claude error: (turn aborted)")
    }

    @Test("a continuation withdraws the user turn and the partial assistant turn")
    func continuationWithdrawsTheExchange() {
        var state = Self.state(after: [
            .send(utterance: "Open the file", exchangeID: Self.exchangeID, speech: Self.live,
                  origin: nil),
        ])
        _ = Self.reduce(&state, .harness(.delta("Which file"), speech: Self.live))
        #expect(state.transcript.turns.map(\.role) == [.user, .assistant])
        let structureBefore = state.transcript.structureRevision

        _ = Self.reduce(&state, .continuation(cause: "speech", restoringSegments: 1))
        #expect(state.transcript.turns.isEmpty,
                "no reply audio was heard, so the merged re-send replaces both wholesale")
        #expect(state.transcript.structureRevision > structureBefore)
        #expect(state.currentUserTurnID == nil)
        #expect(state.currentAssistantTurnID == nil)
        #expect(state.replyStarted == false)
        #expect(state.replyTurnIDs.isEmpty)
        #expect(state.pendingInterruptAcks == 1)
    }

    @Test("a barge-in keeps the turns it interrupted, and closes them")
    func bargeInKeepsTheExchange() {
        var state = Self.state(after: Self.streaming)
        _ = Self.reduce(&state, .bargeIn(cause: "manual", speech: Self.live))
        #expect(state.transcript.turns.map(\.role) == [.user, .assistant, .notice])
        #expect(state.transcript.turns[1].isComplete, "the assistant turn is closed, not removed")
        #expect(state.transcript.turns.last?.text == "[interrupted]")
    }

    // MARK: the epoch

    @Test("a delta whose speech epoch has moved reaches the transcript but not the speakers")
    func staleEpochDropsTheAudioOnly() {
        var state = Self.state(after: [
            .send(utterance: "go", exchangeID: Self.exchangeID, speech: Self.live, origin: nil),
        ])
        let moved = SpeechFacts(epoch: Self.live.epoch + 1, speaking: false)
        // `.emit` excluded: the text IS on the wire, and a second client that is
        // not holding audio still sees it (`ConversationWireTests`).
        #expect(Self.reduce(&state, .harness(.delta("unwanted"), speech: moved))
            .filter { $0.kind != .emit }.isEmpty)
        #expect(state.transcript.turns.last?.text == "unwanted",
                "the text was really said; only the audio is unwanted")
        // A block end the epoch has left behind is dropped whole, `.emit` included:
        // it carries the seal, which must happen on both sides or on neither
        // (natter#103; `ConversationBlockSealTests`).
        #expect(Self.reduce(&state, .harness(.blockDone, speech: moved)) == [])
        #expect(state.transcript.turns.last?.isComplete == false, "a stale block end does not seal")
        // A turnDone still ends the turn — it just has nothing left to speak.
        #expect(Self.reduce(&state, .harness(.turnDone(isError: false, message: nil), speech: moved))
            .filter { $0.kind != .emit }.map(\.kind) == [.replyDiscard, .turnEnded, .status])
    }

    @Test("after an interrupt, the cancelled turn's deltas are dropped entirely")
    func deltasAfterAnInterruptAreDropped() {
        var state = Self.state(after: Self.streaming)
        _ = Self.reduce(&state, .bargeIn(cause: "manual", speech: Self.live))
        let turnsBefore = state.transcript.turns.count
        // The agent is still generating when the interrupt reaches it; those
        // deltas belong to a turn that is over.
        #expect(Self.reduce(&state, .harness(.delta(" more text"), speech: Self.live)).isEmpty,
                "not even on the wire: the exchange it belonged to is gone")
        #expect(state.transcript.turns.count == turnsBefore)
    }

    @Test("the send stamps the turn with the epoch it was sent under")
    func sendStampsTheEpoch() {
        var state = Self.state()
        _ = Self.reduce(&state, .send(utterance: "go", exchangeID: Self.exchangeID,
                                      speech: SpeechFacts(epoch: 3, speaking: false),
                                      origin: nil))
        #expect(state.currentExchangeID == Self.exchangeID)
        #expect(state.turnEpoch == 3)
        #expect(state.turnStartedAt == Self.t0)
        #expect(state.endOfSpeechCuePending, "the end-of-speech cue is armed by the send")
        #expect(state.turnSentenceCount == 0)
        #expect(state.turnAudioFinishedCount == 0)
    }

    // MARK: approvals, hosted

    @Test("an always-allowed tool is answered by the standing rule, with no cue and no narration")
    func standingRuleAutoAllows() {
        var state = Self.state(after: Self.streaming, alwaysAllowed: ["Bash"])
        let effects = Self.reduce(&state, .harness(.permissionAsk(Self.ask()), speech: Self.live))
        #expect(effects.filter { $0.kind != .emit }.map(\.kind)
            == [.approval, .approval, .approval, .approval])
        #expect(effects.contains(.approval(.log("perm auto-allow Bash"))))
        #expect(state.approvals.pending.isEmpty)
        // No `.rearmApprovalHold`: nothing is parked on the user, and the hold
        // cue has nothing to count.
        #expect(effects.contains(.rearmApprovalHold) == false)
    }

    @Test("a newly parked ask does not re-arm the hold cue; the question being queued does")
    func theHoldCueIsArmedByTheQuestion() {
        var state = Self.state(after: Self.streaming)
        let parked = Self.reduce(&state, .harness(.permissionAsk(Self.ask()), speech: Self.live))
        #expect(parked.contains(.rearmApprovalHold) == false,
                "the lead-in is measured from the QUESTION, not from the ask arriving")
        let narrated = Self.reduce(&state, .narrated(requestID: "req-1", phrase: nil))
        #expect(narrated.last == .rearmApprovalHold)
        // And the line is the queue's, composed from the phrase — never handed in.
        #expect(narrated.contains { effect in
            if case .approval(.speak(_, let type)) = effect { return type == .announcement }
            return false
        })
    }

    @Test("a decision for an unknown id is logged and changes nothing")
    func staleDecisionIsANoOp() {
        var state = Self.state(after: Self.streaming)
        let effects = Self.reduce(
            &state, .decision(DecisionInput(requestID: "gone", decision: .allowOnce, source: .ui)))
        #expect(effects.filter { $0.kind != .emit }.map(\.kind)
            == [.approval, .rearmApprovalHold])
        #expect(state.inTurn, "a stale answer is not an error and ends nothing")
    }

    // MARK: harness facts

    @Test("ready carries the session id and the model the CLI resolved")
    func readyRecordsTheHarnessFacts() {
        var state = Self.state()
        _ = Self.reduce(&state, .harness(.ready(session: "s-1", model: "claude-x"), speech: Self.live))
        #expect(state.claudeSessionID == "s-1")
        #expect(state.activeModel == "claude-x")
        // A resume re-announces the same session with no model: the model must
        // not be forgotten (`if let model`).
        _ = Self.reduce(&state, .harness(.ready(session: "s-1", model: nil), speech: Self.live))
        #expect(state.activeModel == "claude-x")
    }

    @Test("a harness death names the reason the engine will fail with")
    func deathCarriesTheReason() {
        var state = Self.state(after: Self.sent)
        #expect(Self.reduce(&state, .harness(.died("exit 1"), speech: Self.live))
            .filter { $0.kind != .emit } == [.fail("claude process died: exit 1")])
    }

    // MARK: the trace lines the probes read

    @Test("the decision lines are byte-identical to the ones ChatEngine wrote")
    func traceLinesAreUnchanged() {
        var state = Self.state()
        #expect(Self.reduce(&state, .send(utterance: "tell me about the build",
                                          exchangeID: Self.exchangeID, speech: Self.live,
                                          origin: nil))
            .first == .log("SEND tell me about the build"))
        // 80 characters, and not one more: `scripts/diff-decisions.sh` compares
        // these against field traces.
        var long = Self.state()
        let utterance = String(repeating: "a", count: 100)
        #expect(Self.reduce(&long, .send(utterance: utterance, exchangeID: Self.exchangeID,
                                         speech: Self.live, origin: nil)).first
            == .log("SEND " + String(repeating: "a", count: 80)))

        var bargeIn = Self.state(after: Self.streaming)
        #expect(Self.reduce(&bargeIn,
                            .bargeIn(cause: "speech \"that is not what I asked\"",
                                     speech: SpeechFacts(epoch: 7, speaking: true))).first
            == .log("BARGE-IN [spk=1 turn=1] via=speech \"that is not what I asked\""))

        var continued = Self.state(after: Self.sent)
        #expect(Self.reduce(&continued, .continuation(cause: "gated tail", restoringSegments: 3))
            .first == .log("CONTINUE [restoring 3 segments, turn=1] via=gated tail"))
    }
}

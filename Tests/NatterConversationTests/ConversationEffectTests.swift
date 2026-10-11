import Foundation
import NatterApprovals
import NatterConversation
import NatterProtocol
import Testing

/// The structural property ADR 0009 rests on: hosting the conversation as a
/// reducer instead of a per-conversation actor is only sound if carrying out its
/// effects never requires suspending. "A test asserts that no effect kind awaits;
/// the event path stays synchronous by construction" (ADR 0009, Consequences).
struct ConversationEffectTests {
    /// One value per case. Provably complete: the row below compares the kinds
    /// present here against `EffectKind.allCases`, and `EffectKind` cannot drift
    /// from `ConversationEffect` because the switch in `EffectKind.swift` is
    /// exhaustive.
    static let samples: [ConversationEffect] = [
        .harnessSend("hello"),
        .harnessInterrupt,
        .replyText("half past "),
        .replyFlush,
        .replyDiscard,
        .stopSpeaking,
        .turnEnded,
        .status(.listening),
        .log("SEND hello"),
        .fail("claude process died: exit 1"),
        .approval(.log("perm allowOnce Bash via=voice")),
        .emit(.stateCore(StateCore(
            phase: .idle, queueDepth: 0, pendingApprovals: 0, harness: nil))),
        .rearmApprovalHold,
    ]

    @Test("no ConversationEffect kind requires an await", arguments: samples)
    func noEffectRequiresAnAwait(_ effect: ConversationEffect) {
        #expect(effect.requiresAwait == false)
    }

    @Test("every effect kind has a sample, so the await assertion covers the whole vocabulary")
    func everyKindIsSampled() {
        #expect(Set(Self.samples.map(\.kind)) == Set(EffectKind.allCases))
        #expect(Self.samples.count == EffectKind.allCases.count, "one sample each, no duplicates")
    }

    @Test("the reducer never returns an effect outside the sampled vocabulary")
    func reducerStaysInsideTheVocabulary() {
        // Belt and braces on the one above: drive the whole table and check that
        // what actually comes out is made of kinds the await assertion covered.
        for row in ConversationTransitionTests.table {
            var state = ConversationTransitionTests.state(after: row.given)
            let effects = ConversationTransitionTests.reduce(&state, row.when)
            #expect(effects.allSatisfy { $0.requiresAwait == false },
                    Comment(rawValue: row.description))
        }
    }

    @Test("an ApprovalEffect reaches the host wrapped, in the queue's own order")
    func approvalEffectsTravelWhole() {
        // The reducer must not reorder, filter or re-compose what `ApprovalQueue`
        // returned — the order IS the behaviour there too (PR 5.2), and the
        // announcement has exactly one producer (ADR 0010 §1).
        var state = ConversationState(id: ConversationTransitionTests.conversationID)
        _ = ConversationReducer.reduce(
            &state,
            .send(utterance: "go", exchangeID: ConversationTransitionTests.exchangeID,
                  speech: ConversationTransitionTests.live, origin: nil),
            now: ConversationTransitionTests.t0)
        let ask = ConversationTransitionTests.ask()
        var queue = state.approvals
        let direct = queue.ask(ask)
        let throughReducer = ConversationReducer.reduce(
            &state, .harness(.permissionAsk(ask), speech: ConversationTransitionTests.live),
            now: ConversationTransitionTests.t0)
        // The wire messages PR 5.4 added come AFTER the queue's own effects and
        // change none of them.
        let legacy = throughReducer.filter { $0.kind != .emit }
        #expect(legacy == direct.map { ConversationEffect.approval($0) })
    }
}

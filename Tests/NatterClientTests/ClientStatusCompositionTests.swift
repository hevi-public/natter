import NatterClient
import NatterProtocol
import Testing

/// The `ChatStatus` composition table, row for row (PR 6.3, plan §1.3 / §B.7).
///
/// Until the pivot `status` was one stored field eleven places wrote; now it is a
/// function of this client's lifecycle phase, whether it is speaking, and the
/// conversation's phase off the wire. The table in `ClientStatus`'s own comment says
/// which situation each row reproduces; this pins the values, so "the same
/// `ChatStatus` in the same situation as before 6.3" is a test rather than a claim.
struct ClientStatusCompositionTests {
    private func compose(
        _ phase: ClientPhase, speaking: Bool = false,
        _ conversation: ConversationPhase? = nil, failure: EngineFailure? = nil
    ) -> ChatStatus {
        ClientStatus.compose(
            phase: phase, speaking: speaking, conversation: conversation, failure: failure)
    }

    private static let installingPip = InstallProgress(stage: .step, message: "pip…")
    private static let boom = EngineFailure(kind: .other, message: "boom")

    @Test("a client that is not running ignores the conversation entirely", arguments: [
        ConversationPhase.launching, .idle, .working, .awaitingApproval, .failed,
    ])
    func notRunning(conversation: ConversationPhase) {
        // The rule `stop()` and `failAndStop` depend on: nothing the conversation says
        // can contradict what the engine returned (H1).
        #expect(compose(.stopped, conversation) == .idle)
        #expect(compose(.stopped, speaking: true, conversation) == .idle)
        #expect(compose(.starting, conversation) == .starting)
        #expect(compose(.installing(Self.installingPip), conversation) == .installing(Self.installingPip))
        #expect(compose(.failed(Self.boom), conversation) == .failed(Self.boom))
        #expect(compose(.failed(Self.boom), speaking: true, conversation) == .failed(Self.boom))
    }

    @Test("while the reply is audible the status is .speaking, whatever the conversation is doing",
          arguments: [ConversationPhase.idle, .working, .awaitingApproval])
    func speakingWins(conversation: ConversationPhase) {
        // This is the row that keeps a `turnDone` arriving mid-playback from
        // publishing `.listening` over a reply the user is still hearing — which
        // before 6.3 was "the reducer deliberately emits no status when speaking".
        #expect(compose(.running, speaking: true, conversation) == .speaking)
    }

    @Test("the conversation's phase decides once nothing is audible", arguments: [
        (ConversationPhase.idle, ChatStatus.listening),
        (.working, .thinking),
        // A parked ask published no status at all before 6.3, so `.thinking` — set by
        // the send — stood. Same value here; a distinct phase would be a behaviour
        // change smuggled into a refactor (§7.5 owns that, with a view for it).
        (.awaitingApproval, .thinking),
        (.launching, .starting),
    ])
    func conversationDecides(conversation: ConversationPhase, expected: ChatStatus) {
        #expect(compose(.running, conversation) == expected)
    }

    @Test("a running client that has not subscribed yet is still .starting")
    func noStateCoreYet() {
        // nil = no `stateCore` has arrived, which in process is only the window
        // between `commitStart` and the subscribe snapshot.
        #expect(compose(.running, nil) == .starting)
    }

    @Test("a failed conversation composes to .failed with its reason")
    func conversationFailed() {
        let diedFailure = EngineFailure(kind: .harnessDied, message: "claude process died: exit 1")
        #expect(compose(.running, .failed, failure: diedFailure) == .failed(diedFailure))
        // Without a reason it still reads as failed rather than as idle: the phase is
        // the fact, the message is the detail.
        #expect(compose(.running, .failed)
            == .failed(EngineFailure(kind: .harnessDied, message: "the conversation failed")))
    }
}

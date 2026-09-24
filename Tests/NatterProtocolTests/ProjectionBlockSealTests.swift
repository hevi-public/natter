import Foundation
import NatterProtocol
import Testing

/// The client half of natter#103: `Projection` opens an assistant row on the
/// first non-empty `replyDelta`, seals it on `replyBlockDone`, `toolActivity`,
/// `notice` and `turnState(.done)`, and opens nothing on `turnState(.streaming)`
/// — the same rule, on the same messages, the server applies to its own rows, so
/// the strict client/server comparison stays silent.
struct ProjectionBlockSealTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let conversationID = ConversationID(
        rawValue: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!)
    static let exchangeID = ExchangeID(
        rawValue: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!)

    private func envelope(_ seq: UInt64, _ body: ServerMessage) -> ServerEnvelope {
        ServerEnvelope(
            seq: Seq(rawValue: seq), conversationID: Self.conversationID, at: Self.t0, body: body)
    }

    /// Folds the messages as sequenced envelopes, in order.
    private func apply(_ messages: [ServerMessage]) -> Projection {
        var projection = Projection()
        for (offset, message) in messages.enumerated() {
            projection.apply(envelope(UInt64(offset + 1), message))
        }
        return projection
    }

    private var accepted: ServerMessage {
        .exchangeAccepted(ExchangeAccepted(
            exchangeID: Self.exchangeID, input: "read the notes", queuePosition: 0,
            acceptedAt: Self.t0))
    }

    private func turn(_ state: TurnState) -> ServerMessage {
        .turnState(TurnStateChange(exchangeID: Self.exchangeID, state: state, at: Self.t0))
    }

    private func delta(_ text: String, block: Int = 0) -> ServerMessage {
        .replyDelta(ReplyDelta(exchangeID: Self.exchangeID, blockIndex: block, text: text))
    }

    private func blockDone(_ block: Int) -> ServerMessage {
        .replyBlockDone(Self.exchangeID, blockIndex: block)
    }

    /// The summary is what the reducer computes for the same call; the fold only
    /// ever copies it (natter#167).
    private func tool(_ name: String) -> ServerMessage {
        let summary = name == "Read" ? "read notes.md" : "run ls Sources"
        return .toolActivity(ToolActivity(
            exchangeID: Self.exchangeID, toolName: name, friendlyName: name,
            summary: summary, phase: .started))
    }

    @Test("a split reply folds to two bubbles with the tool line between them")
    func splitReplyFoldsToTwoBubbles() {
        let projection = apply([
            accepted, turn(.sent), turn(.streaming),
            delta("Let me read the notes file.", block: 0), blockDone(0),
            tool("Read"), blockDone(1),
            delta("It says the kettle gets descaled every Tuesday.", block: 2), blockDone(2),
            turn(.done(.ok)),
        ])
        let rows = projection.state.transcript
        #expect(rows.map(\.role) == [.user, .assistant, .notice, .assistant])
        #expect(rows[1].text == "Let me read the notes file." && rows[1].isComplete)
        #expect(rows[2].text == "[read notes.md…]")
        #expect(rows[3].text == "It says the kettle gets descaled every Tuesday." && rows[3].isComplete)
    }

    @Test("a tool-first reply has no empty bubble")
    func toolFirstReplyHasNoEmptyBubble() {
        let projection = apply([accepted, turn(.streaming), tool("Bash"), turn(.done(.ok))])
        #expect(projection.state.transcript.map(\.role) == [.user, .notice])
    }

    @Test("streaming opens nothing; the first non-empty delta does")
    func streamingOpensNothing() {
        var projection = apply([accepted, turn(.sent), turn(.streaming)])
        #expect(projection.state.transcript.count == 1)
        projection.apply(envelope(4, delta("")))
        #expect(projection.state.transcript.count == 1)
        projection.apply(envelope(5, delta("x")))
        #expect(projection.state.transcript.count == 2)
        #expect(projection.state.transcript[1].role == .assistant)
        #expect(projection.state.transcript[1].isComplete == false)
    }

    @Test("a block end with nothing open changes nothing")
    func blockEndWithNothingOpenChangesNothing() {
        var projection = apply([accepted, turn(.streaming)])
        let before = projection.state
        #expect(projection.apply(envelope(3, blockDone(0))) == [])
        #expect(projection.state == before)
    }

    @Test("a notice seals the open bubble before it lands")
    func noticeSealsBeforeItLands() {
        var projection = apply([accepted, turn(.streaming), delta("Half.")])
        let change = projection.apply(envelope(4, .notice(Notice(
            exchangeID: Self.exchangeID, kind: .info, text: "[Bash — allowed automatically]"))))
        let rows = projection.state.transcript
        #expect(rows.map(\.role) == [.user, .assistant, .notice])
        #expect(rows[1].isComplete)
        #expect(change.contains(.transcript) && change.contains(.rows))
    }

    /// A snapshot as the server would build it: a conversation id, a cursor, the
    /// rows, and a phase — nothing about which row is open, because nothing needs
    /// to say (an open assistant row is always the last row, #103).
    private func snapshot(
        _ rows: [TranscriptEntry], phase: ConversationPhase, seq: UInt64
    ) -> ConversationSnapshot {
        ConversationSnapshot(
            conversationID: Self.conversationID, seq: Seq(rawValue: seq), transcript: rows,
            pendingApprovals: [],
            stateCore: StateCore(
                phase: phase, queueDepth: phase == .idle ? 0 : 1, pendingApprovals: 0,
                harness: nil),
            at: Self.t0)
    }

    @Test("a snapshot taken mid-reply adopts its open row, so the reply continues in it")
    func midReplySnapshotAdoptsItsOpenRow() {
        var projection = Projection(from: snapshot([
            TranscriptEntry(role: .user, text: "read the notes", isComplete: true),
            TranscriptEntry(role: .assistant, text: "Let me look.", isComplete: true),
            TranscriptEntry(role: .notice, text: "[read notes.md…]", isComplete: true),
            TranscriptEntry(role: .assistant, text: "It says", isComplete: false),
        ], phase: .working, seq: 10))
        let noticeID = projection.rowIDs[2]

        #expect(projection.apply(envelope(11, delta(" the kettle.", block: 2))) == [.transcript],
                "the delta continues the adopted row; it opens nothing")
        #expect(projection.state.transcript.count == 4)
        #expect(projection.state.transcript[3].text == "It says the kettle.")

        #expect(projection.apply(envelope(12, blockDone(2))) == [.transcript])
        #expect(projection.state.transcript[3].isComplete)

        // The derived exchange: the last user row and every assistant row after it
        // (rows 0, 1 and 3) come out; the notice between the bubbles stays, with
        // the identity it had.
        #expect(projection.apply(envelope(13, .exchangeWithdrawn(
            Self.exchangeID, reason: .continuation))) == [.transcript, .rows])
        #expect(projection.state.transcript.map(\.role) == [.notice])
        #expect(projection.state.transcript.first?.text == "[read notes.md…]")
        #expect(projection.rowIDs == [noticeID])
    }

    @Test("a snapshot of a conversation at rest derives no exchange to withdraw")
    func restingSnapshotDerivesNoExchange() {
        let rows = [
            TranscriptEntry(role: .user, text: "what time is it", isComplete: true),
            TranscriptEntry(role: .assistant, text: "Half past four.", isComplete: true),
        ]
        var projection = Projection(from: snapshot(rows, phase: .idle, seq: 5))
        let before = projection.state
        #expect(projection.apply(envelope(6, .exchangeWithdrawn(
            Self.exchangeID, reason: .continuation))) == [])
        #expect(projection.state == before)
        // And nothing was adopted as open: the next text opens a row of its own.
        #expect(projection.apply(envelope(7, delta("More."))) == [.transcript, .rows])
        #expect(projection.state.transcript.count == 3)
    }

    @Test("a failed snapshot still has an open row that the stop seals")
    func failedSnapshotRowIsSealedByTheStop() {
        var projection = Projection(from: snapshot([
            TranscriptEntry(role: .user, text: "read the notes", isComplete: true),
            TranscriptEntry(role: .assistant, text: "half", isComplete: false),
        ], phase: .failed, seq: 8))
        #expect(projection.apply(envelope(9, turn(.done(.interrupted)))) == [.transcript])
        #expect(projection.state.transcript[1].isComplete)
        // `.failed` is not a phase a withdrawal follows, so no exchange indices were
        // derived: a synthetic withdrawal finds nothing to remove.
        #expect(projection.apply(envelope(10, .exchangeWithdrawn(
            Self.exchangeID, reason: .continuation))) == [])
        #expect(projection.state.transcript.map(\.role) == [.user, .assistant])
    }

    @Test("the counters move exactly when the transcript does across a seal")
    func countersMoveWithTheTranscript() {
        var projection = apply([accepted, turn(.streaming)])
        #expect(projection.apply(envelope(3, delta("a"))) == [.transcript, .rows])
        #expect(projection.apply(envelope(4, blockDone(0))) == [.transcript])
        #expect(projection.apply(envelope(5, blockDone(0))) == [])
    }

    @Test("a withdrawal after the turn is done removes nothing")
    func withdrawalAfterDoneRemovesNothing() {
        var projection = apply([accepted, delta("a"), blockDone(0), turn(.done(.ok))])
        // The reducer never emits this after a `.done`; a synthesized one finds the
        // fold has forgotten the exchange, as the server forgot `replyTurnIDs`.
        #expect(projection.apply(envelope(5, .exchangeWithdrawn(
            Self.exchangeID, reason: .continuation))) == [])
        let rows = projection.state.transcript
        #expect(rows.map(\.role) == [.user, .assistant])
        #expect(rows[1].isComplete)
    }
}

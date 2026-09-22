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

    private func tool(_ name: String) -> ServerMessage {
        .toolActivity(ToolActivity(
            exchangeID: Self.exchangeID, toolName: name, friendlyName: name, phase: .started))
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
        #expect(rows[2].text == "[Read…]")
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

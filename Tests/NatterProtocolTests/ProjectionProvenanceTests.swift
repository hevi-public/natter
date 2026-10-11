import Foundation
import NatterProtocol
import Testing

/// The client half of natter#243 and natter#245: `Projection` stamps each row it
/// appends with the `at` of the envelope that carried the message, and the user
/// row with the origin `exchangeAccepted` names. Nothing it does to a row
/// afterwards — a delta, a seal — touches either, which is the point of a time
/// that means "when this turn was created".
///
/// Every envelope here is a different second apart, because a test whose steps all
/// share one time cannot tell a row stamped once from a row stamped each time it
/// moves.
struct ProjectionProvenanceTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let conversationID = ConversationID(
        rawValue: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!)
    static let exchangeID = ExchangeID(
        rawValue: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!)

    /// `seconds` after `t0`.
    private func at(_ seconds: TimeInterval) -> Date { Self.t0.addingTimeInterval(seconds) }

    private func envelope(_ seq: UInt64, at seconds: TimeInterval, _ body: ServerMessage) -> ServerEnvelope {
        ServerEnvelope(
            seq: Seq(rawValue: seq), conversationID: Self.conversationID, at: at(seconds),
            body: body)
    }

    private func accepted(origin: TurnOrigin?) -> ServerMessage {
        .exchangeAccepted(ExchangeAccepted(
            exchangeID: Self.exchangeID, input: "read the notes", queuePosition: 0,
            acceptedAt: Self.t0, origin: origin))
    }

    private func delta(_ text: String) -> ServerMessage {
        .replyDelta(ReplyDelta(exchangeID: Self.exchangeID, blockIndex: 0, text: text))
    }

    @Test("the user row carries the origin it was accepted with and the time of its envelope",
          arguments: [TurnOrigin?.some(.typed), .some(.spoken), nil])
    func userRow(origin: TurnOrigin?) {
        var projection = Projection()
        projection.apply(envelope(1, at: 4, accepted(origin: origin)))
        let row = projection.state.transcript[0]
        #expect(row.role == .user)
        #expect(row.origin == origin)
        #expect(row.createdAt == at(4))
    }

    @Test("an assistant row is stamped by the delta that opened it, and growing or sealing it leaves the stamp")
    func assistantRowKeepsItsStamp() {
        var projection = Projection()
        projection.apply(envelope(1, at: 0, accepted(origin: .spoken)))
        projection.apply(envelope(2, at: 2, delta("It is ")))
        projection.apply(envelope(3, at: 9, delta("half past four.")))
        #expect(projection.state.transcript[1].createdAt == at(2),
                "the second delta is nine seconds in, and the row was opened at two")
        projection.apply(envelope(4, at: 20, .replyBlockDone(Self.exchangeID, blockIndex: 0)))
        #expect(projection.state.transcript[1].isComplete)
        #expect(projection.state.transcript[1].createdAt == at(2), "the seal does not restamp")
        projection.apply(envelope(5, at: 30, .turnState(TurnStateChange(
            exchangeID: Self.exchangeID, state: .done(.ok), at: at(30)))))
        #expect(projection.state.transcript.map(\.createdAt) == [at(0), at(2)])
        #expect(projection.state.transcript[1].origin == nil, "only a user row has an origin")
    }

    @Test("a block that opens after a tool line is a row of its own, stamped when it opened")
    func eachBlockIsStampedOnItsOwn() {
        var projection = Projection()
        projection.apply(envelope(1, at: 0, accepted(origin: .typed)))
        projection.apply(envelope(2, at: 2, delta("Let me look.")))
        projection.apply(envelope(3, at: 5, .replyBlockDone(Self.exchangeID, blockIndex: 0)))
        projection.apply(envelope(4, at: 7, .toolActivity(ToolActivity(
            exchangeID: Self.exchangeID, toolName: "Read", friendlyName: "Read",
            summary: "read notes.md", phase: .started))))
        projection.apply(envelope(5, at: 12, delta("It says Tuesday.")))
        projection.apply(envelope(6, at: 13, .notice(Notice(
            exchangeID: Self.exchangeID, kind: .info, text: "[interrupted]"))))
        #expect(projection.state.transcript.map(\.role)
            == [.user, .assistant, .notice, .assistant, .notice])
        #expect(projection.state.transcript.map(\.createdAt)
            == [at(0), at(2), at(7), at(12), at(13)])
        #expect(projection.state.transcript.map(\.origin) == [.typed, nil, nil, nil, nil])
    }

    @Test("a message applied without its envelope has no time to give, and its rows have none")
    func noEnvelopeNoTime() {
        var projection = Projection()
        projection.apply(accepted(origin: .typed))
        projection.apply(delta("hi"))
        projection.apply(.notice(Notice(exchangeID: Self.exchangeID, kind: .info, text: "x")))
        #expect(projection.state.transcript.map(\.createdAt) == [nil, nil, nil])
        #expect(projection.state.transcript.first?.origin == .typed,
                "the origin is in the message, and does not need the envelope")
    }

    // MARK: restore and snapshot

    private func rows() -> [TranscriptEntry] {
        [
            TranscriptEntry(role: .user, text: "hi", isComplete: true, origin: .spoken, createdAt: at(1)),
            TranscriptEntry(role: .assistant, text: "hello", isComplete: true, createdAt: at(3)),
            TranscriptEntry(role: .notice, text: "[interrupted]", isComplete: true, createdAt: at(8)),
        ]
    }

    private func snapshot(_ rows: [TranscriptEntry]) -> ConversationSnapshot {
        ConversationSnapshot(
            conversationID: Self.conversationID, seq: Seq(rawValue: 0), transcript: rows,
            pendingApprovals: [],
            stateCore: StateCore(phase: .idle, queueDepth: 0, pendingApprovals: 0, harness: nil),
            at: at(10))
    }

    @Test("a snapshot's rows keep the provenance the server gave them")
    func snapshotIsAdoptedWhole() {
        let projection = Projection(from: snapshot(rows()))
        #expect(projection.state.transcript == rows())
        #expect(projection.state.transcript.map(\.origin) == [.spoken, nil, nil])
        #expect(projection.state.transcript.map(\.createdAt) == [at(1), at(3), at(8)])
    }

    @Test("the snapshot that replays a restored conversation is recognised as those rows")
    func restoreKeepsTheRowIDs() {
        let ids = [UUID(), UUID(), UUID()]
        var projection = Projection(restored: rows(), rowIDs: ids)
        let change = projection.apply(.snapshot(snapshot(rows())))
        #expect(!change.contains(.transcript) && !change.contains(.rows),
                "the rows are the ones already held, so the view has nothing to redraw")
        #expect(projection.rowIDs == ids, "the same rows come back with the ids the store has for them")
    }

    @Test("a snapshot whose rows were stamped differently is not the restored conversation")
    func aDifferentStampIsADifferentRow() {
        let ids = [UUID(), UUID(), UUID()]
        var projection = Projection(restored: rows(), rowIDs: ids)
        var other = rows()
        other[1] = TranscriptEntry(
            role: .assistant, text: "hello", isComplete: true, createdAt: at(4))
        projection.apply(.snapshot(snapshot(other)))
        #expect(projection.rowIDs != ids)
        #expect(projection.state.transcript[1].createdAt == at(4))
    }

    // MARK: through the codec

    /// What the strict client/server comparison and the restore check both rely
    /// on: the time the server stamps a row with (`ChatTurn.createdAt`, from the
    /// reading it appended with) and the time the fold stamps it with (from the
    /// envelope, after the codec) are one value. With readings a real clock
    /// produces — not the whole seconds every other test here uses.
    @Test("a row stamped from a real-clock reading is stamped alike on the server and in the fold")
    func serverAndFoldAgreeThroughTheCodec() throws {
        let link = InProcessLink.synchronous()
        var projection = Projection()
        var server: [ChatTurn] = []
        for index in 0..<200 {
            let now = Date(timeIntervalSinceReferenceDate: 780_000_000.3 + Double(index) * 0.137_001)
            server.append(ChatTurn(
                id: UUID(), role: .notice, text: "line \(index)", isComplete: true, createdAt: now))
            try link.deliverToClient(ServerEnvelope(
                seq: Seq(rawValue: UInt64(index + 1)), conversationID: Self.conversationID, at: now,
                body: .notice(Notice(exchangeID: nil, kind: .info, text: "line \(index)"))))
        }
        for envelope in link.takeToClient() { projection.apply(envelope) }
        #expect(projection.state.transcript == server.map(TranscriptEntry.init))
    }

    @Test("a restored conversation is still recognised when the snapshot that replays it crosses the codec")
    func restoreSurvivesTheCodec() throws {
        let link = InProcessLink.synchronous()
        let restored = (0..<200).map { index in
            TranscriptEntry(
                role: .notice, text: "line \(index)", isComplete: true,
                createdAt: Date(timeIntervalSinceReferenceDate: 780_000_000.3 + Double(index) * 0.137_001))
        }
        let ids = restored.map { _ in UUID() }
        var projection = Projection(restored: restored, rowIDs: ids)
        try link.deliverToClient(ServerEnvelope(
            conversationID: Self.conversationID, at: at(10), body: .snapshot(snapshot(restored))))
        for envelope in link.takeToClient() { projection.apply(envelope) }
        #expect(projection.rowIDs == ids)
    }
}

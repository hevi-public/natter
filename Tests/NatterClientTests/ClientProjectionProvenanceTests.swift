import Foundation
import NatterClient
import NatterProtocol
import Testing

/// natter#243 and natter#245 on the client: the origin and time `Projection`
/// stamps on a row reach the `ChatTurn`s the app shows, stores and restores — and
/// the strict divergence report knows both, so a wire that drops one is named
/// instead of silently becoming a missing label.
///
/// Each envelope is a different second; see `ProjectionProvenanceTests` for why.
struct ClientProjectionProvenanceTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let conversationID = ConversationID(
        rawValue: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!)
    static let exchangeID = ExchangeID(
        rawValue: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!)

    private func at(_ seconds: TimeInterval) -> Date { Self.t0.addingTimeInterval(seconds) }

    private func envelope(_ seq: UInt64, at seconds: TimeInterval, _ body: ServerMessage) -> ServerEnvelope {
        ServerEnvelope(
            seq: Seq(rawValue: seq), conversationID: Self.conversationID, at: at(seconds),
            body: body)
    }

    /// A spoken question and a two-line reply, with a tool line between the halves.
    private func conversation(_ view: ClientProjection) {
        view.apply(envelope(1, at: 0, .exchangeAccepted(ExchangeAccepted(
            exchangeID: Self.exchangeID, input: "read the notes", queuePosition: 0,
            acceptedAt: at(0), origin: .spoken))))
        view.apply(envelope(2, at: 3, .replyDelta(ReplyDelta(
            exchangeID: Self.exchangeID, blockIndex: 0, text: "Let me look."))))
        view.apply(envelope(3, at: 8, .replyBlockDone(Self.exchangeID, blockIndex: 0)))
        view.apply(envelope(4, at: 9, .toolActivity(ToolActivity(
            exchangeID: Self.exchangeID, toolName: "Read", friendlyName: "Read",
            summary: "read notes.md", phase: .started))))
        view.apply(envelope(5, at: 15, .replyDelta(ReplyDelta(
            exchangeID: Self.exchangeID, blockIndex: 2, text: "It says Tuesday."))))
    }

    @Test("the turns the app is given carry each row's origin and the time it was appended")
    func turnsCarryProvenance() {
        let view = ClientProjection()
        conversation(view)
        #expect(view.turns.map(\.role) == [.user, .assistant, .notice, .assistant])
        #expect(view.turns.map(\.origin) == [.spoken, nil, nil, nil])
        #expect(view.turns.map(\.createdAt) == [0, 3, 9, 15].map(at))
    }

    @Test("later frames do not move what an earlier row was stamped with")
    func laterFramesLeaveTheStamps() {
        let view = ClientProjection()
        conversation(view)
        let before = view.turns.map(\.createdAt)
        view.apply(envelope(6, at: 40, .replyDelta(ReplyDelta(
            exchangeID: Self.exchangeID, blockIndex: 2, text: " Every week."))))
        view.apply(envelope(7, at: 50, .turnState(TurnStateChange(
            exchangeID: Self.exchangeID, state: .done(.ok), at: at(50)))))
        #expect(view.turns[3].text == "It says Tuesday. Every week.")
        #expect(view.turns[3].isComplete)
        #expect(view.turns.map(\.createdAt) == before)
    }

    @Test("a restored conversation keeps its stored provenance when the snapshot replays it")
    func restoreKeepsProvenance() {
        let restored = [
            ChatTurn(id: UUID(), role: .user, text: "hello", isComplete: true,
                     origin: .typed, createdAt: at(-100)),
            ChatTurn(id: UUID(), role: .assistant, text: "hi", isComplete: true),
            ChatTurn(id: UUID(), role: .notice, text: "[interrupted]", isComplete: true,
                     createdAt: at(-90)),
        ]
        let view = ClientProjection(restored: restored)
        #expect(view.turns == restored)
        view.apply(ServerEnvelope(
            conversationID: Self.conversationID, at: at(0), body: .snapshot(ConversationSnapshot(
                conversationID: Self.conversationID, seq: Seq(rawValue: 0),
                transcript: restored.map(TranscriptEntry.init), pendingApprovals: [],
                stateCore: StateCore(phase: .idle, queueDepth: 0, pendingApprovals: 0, harness: nil),
                at: at(0)))))
        #expect(view.turns == restored, "same rows, same ids, nothing filled in for the one stored without")
        #expect(view.turns.map(\.createdAt) == [at(-100), nil, at(-90)])
    }

    // MARK: the view model

    @MainActor
    @Test("the view model the app binds to holds the same origins and times")
    func viewModelCarriesProvenance() {
        let view = ClientProjection()
        conversation(view)
        let viewModel = ConversationViewModel(seed: ConversationViewModelApplyTests.frame(seq: 0))
        viewModel.apply(ConversationViewModelApplyTests.frame(
            seq: 1, transcript: view.turns, revision: view.transcriptRevision,
            structureRevision: view.structureRevision), via: .pump)
        #expect(viewModel.transcript.map(\.origin) == [.spoken, nil, nil, nil])
        #expect(viewModel.transcript.map(\.createdAt) == [0, 3, 9, 15].map(at))
        #expect(viewModel.transcript == view.turns)
    }

    // MARK: the strict divergence report

    /// The server's rows for `conversation(_:)`, as `ConversationState` leaves them.
    private func serverRows() -> [ChatTurn] {
        [
            ChatTurn(id: UUID(), role: .user, text: "read the notes", isComplete: true,
                     origin: .spoken, createdAt: at(0)),
            ChatTurn(id: UUID(), role: .assistant, text: "Let me look.", isComplete: true,
                     createdAt: at(3)),
            ChatTurn(id: UUID(), role: .notice, text: "[read notes.md…]", isComplete: true,
                     createdAt: at(9)),
            ChatTurn(id: UUID(), role: .assistant, text: "It says Tuesday.", isComplete: false,
                     createdAt: at(15)),
        ]
    }

    @Test("when the wire and the server hold the same origins and times, nothing is reported")
    func agreementIsSilent() {
        let view = ClientProjection()
        conversation(view)
        #expect(view.divergence(transcript: serverRows(), pendingApprovals: []) == nil)
    }

    @Test("a row whose origin differs is named as an origin difference, with both sides")
    func originDifferenceIsNamed() throws {
        let view = ClientProjection()
        conversation(view)
        var server = serverRows()
        server[0] = ChatTurn(
            id: UUID(), role: .user, text: "read the notes", isComplete: true,
            origin: .typed, createdAt: at(0))
        let line = try #require(view.divergence(transcript: server, pendingApprovals: []))
        #expect(line.hasPrefix("app projection mismatch transcript[0] origin"))
        #expect(line.contains("wire=user/done/\"read the notes\" origin=spoken at=1000000"))
        #expect(line.contains("legacy=user/done/\"read the notes\" origin=typed at=1000000"))
    }

    @Test("a row stamped differently is named as a time difference, with both sides")
    func timeDifferenceIsNamed() throws {
        let view = ClientProjection()
        conversation(view)
        var server = serverRows()
        server[2] = ChatTurn(
            id: UUID(), role: .notice, text: "[read notes.md…]", isComplete: true,
            createdAt: at(10))
        let line = try #require(view.divergence(transcript: server, pendingApprovals: []))
        #expect(line.hasPrefix("app projection mismatch transcript[2] created"))
        #expect(line.contains("at=1000009"))
        #expect(line.contains("at=1000010"))
    }

    @Test("a wire that dropped a label the server holds is a difference, not a missing nicety")
    func aDroppedLabelIsReported() {
        let view = ClientProjection()
        // The same conversation, but the message said nothing about origin.
        view.apply(envelope(1, at: 0, .exchangeAccepted(ExchangeAccepted(
            exchangeID: Self.exchangeID, input: "read the notes", queuePosition: 0,
            acceptedAt: at(0)))))
        var server = serverRows()
        server.removeSubrange(1...)
        #expect(view.divergence(transcript: server, pendingApprovals: []) != nil)
    }
}

import Foundation
import NatterProtocol
import NatterSpeech
import Testing
@testable import NatterClient

/// natter#135: which row and raw range each queued reply sentence lights, and
/// when the highlight moves and goes. `ReadAlong` is pure; `VoiceClient` calls it
/// from the reply path and the pipeline's hooks (`VoiceSessionReadAlongTests`
/// runs it through the real pipeline).
struct ReadAlongTests {
    private let row = UUID()

    private func prose(_ raw: Range<Int>) -> SpokenSentence {
        SpokenSentence(text: "x", rawRange: raw, source: .prose)
    }

    /// A read-along with one block's text fed into `row`, and a sentence per range
    /// queued under the returned ids.
    private func queued(_ ranges: [Range<Int>], fed: Int = 100) -> (ReadAlong, [SpeechID]) {
        var readAlong = ReadAlong()
        readAlong.delta(String(repeating: "a", count: fed), openRow: row)
        let ids = ranges.map { _ in SpeechID() }
        for (range, id) in zip(ranges, ids) { readAlong.queue(prose(range), id: id) }
        return (readAlong, ids)
    }

    @Test("a sentence that starts lights its own range in its row, and the next one moves it")
    func startMovesTheHighlight() {
        var (readAlong, ids) = queued([0..<10, 11..<20])
        #expect(readAlong.current == nil, "nothing is lit until a sentence plays")
        readAlong.started(ids[0])
        #expect(readAlong.current == SpeakingChunk(turnID: row, range: 0..<10))
        readAlong.ended(ids[0], cancelled: false, turnOver: false)
        #expect(readAlong.current == SpeakingChunk(turnID: row, range: 0..<10), "no flicker between sentences")
        readAlong.started(ids[1])
        #expect(readAlong.current == SpeakingChunk(turnID: row, range: 11..<20))
    }

    @Test("the highlight goes once the reply has finished playing: the turn is over and nothing is queued")
    func clearsWhenTheReplyFinishes() {
        var (readAlong, ids) = queued([0..<10, 11..<20])
        readAlong.started(ids[0])
        readAlong.ended(ids[0], cancelled: false, turnOver: true)
        #expect(readAlong.current != nil, "a sentence is still queued")
        readAlong.started(ids[1])
        readAlong.ended(ids[1], cancelled: false, turnOver: true)
        #expect(readAlong.current == nil)
    }

    @Test("a turn that ends after its last sentence has played clears it; one that ends mid-playback does not")
    func turnEnd() {
        var (readAlong, ids) = queued([0..<10, 11..<20])
        readAlong.started(ids[0])
        readAlong.turnEnded()
        #expect(readAlong.current == SpeakingChunk(turnID: row, range: 0..<10), "still playing")
        readAlong.ended(ids[0], cancelled: false, turnOver: false)
        readAlong.started(ids[1])
        readAlong.ended(ids[1], cancelled: false, turnOver: false)
        #expect(readAlong.current != nil, "the agent is still working")
        readAlong.turnEnded()
        #expect(readAlong.current == nil)
    }

    @Test("a sentence cut off leaves the highlight where speech stopped, through the turn's end, until the next send")
    func cancelledStays() {
        var (readAlong, ids) = queued([0..<10, 11..<20])
        readAlong.started(ids[0])
        readAlong.ended(ids[0], cancelled: true, turnOver: true)
        #expect(readAlong.current == SpeakingChunk(turnID: row, range: 0..<10))
        readAlong.dropped(ids[1], turnOver: true)
        readAlong.turnEnded()
        #expect(readAlong.current == SpeakingChunk(turnID: row, range: 0..<10))
        readAlong.sent()
        #expect(readAlong.current == nil)
    }

    @Test("a late end of an earlier sentence does not touch the one lit now")
    func lateEndIsGuardedById() {
        var (readAlong, ids) = queued([0..<10, 11..<20])
        readAlong.started(ids[0])
        readAlong.started(ids[1])
        readAlong.ended(ids[0], cancelled: false, turnOver: true)
        #expect(readAlong.current == SpeakingChunk(turnID: row, range: 11..<20))
        // Nor does it count as this one finishing: cut off, it stays through the turn's end.
        readAlong.ended(ids[1], cancelled: true, turnOver: true)
        readAlong.turnEnded()
        #expect(readAlong.current == SpeakingChunk(turnID: row, range: 11..<20))
    }

    @Test("a dropped last sentence lets a finished reply's highlight go")
    func droppedLastSentence() {
        var (readAlong, ids) = queued([0..<10, 11..<20])
        readAlong.started(ids[0])
        readAlong.ended(ids[0], cancelled: false, turnOver: true)
        #expect(readAlong.current != nil)
        readAlong.dropped(ids[1], turnOver: true)
        #expect(readAlong.current == nil)
    }

    @Test("speech that is not a reply sentence (an announcement, a present step) is never lit, and unlights")
    func otherSpeechUnlights() {
        var (readAlong, ids) = queued([0..<10])
        readAlong.started(ids[0])
        readAlong.started(SpeechID())
        #expect(readAlong.current == nil)
    }

    @Test("narration lights the block it narrates, and narration of nothing on screen lights nothing")
    func narration() {
        var readAlong = ReadAlong()
        readAlong.delta(String(repeating: "a", count: 60), openRow: row)
        let narrating = SpeechID(), alone = SpeechID()
        readAlong.queue(SpokenSentence(text: "It does x.", rawRange: 40..<50, source: .say(narrates: 6..<30)), id: narrating)
        readAlong.queue(SpokenSentence(text: "Hello.", rawRange: 52..<58, source: .say(narrates: nil)), id: alone)
        readAlong.started(narrating)
        #expect(readAlong.current == SpeakingChunk(turnID: row, range: 6..<30))
        readAlong.started(alone)
        #expect(readAlong.current == nil)
    }

    @Test("offsets are the row's: a row that opens mid-block counts from where it opened, and a block end starts over")
    func rowOffsets() {
        var readAlong = ReadAlong()
        let first = UUID(), second = UUID()
        readAlong.delta("0123456789", openRow: first)
        readAlong.delta("abcdefghij", openRow: second)      // a seal mid-block: offsets 10..<20 are row two's 0..<10
        let straddling = SpeechID(), inside = SpeechID()
        readAlong.queue(prose(5..<15), id: straddling)
        readAlong.queue(prose(12..<18), id: inside)
        readAlong.started(straddling)
        #expect(readAlong.current == SpeakingChunk(turnID: second, range: 0..<5), "its part in the row it ends in")
        readAlong.started(inside)
        #expect(readAlong.current == SpeakingChunk(turnID: second, range: 2..<8))

        readAlong.blockEnded()
        readAlong.delta("next block", openRow: first)
        let next = SpeechID()
        readAlong.queue(prose(0..<4), id: next)
        readAlong.started(next)
        #expect(readAlong.current == SpeakingChunk(turnID: first, range: 0..<4))
    }

    @Test("a sentence with no open row to land in lights nothing")
    func noRow() {
        var readAlong = ReadAlong()
        readAlong.delta("text", openRow: nil)
        let id = SpeechID()
        readAlong.queue(prose(0..<4), id: id)
        readAlong.started(id)
        #expect(readAlong.current == nil)
    }
}

/// The chunk reaches the app the way every device fact does: on the frame, into
/// the view model, published only when it moves.
@MainActor
struct ConversationViewModelSpeakingChunkTests {
    private func frame(seq: UInt64, _ chunk: SpeakingChunk?) -> ClientViewState {
        ClientViewState(
            status: .speaking, transcript: [], transcriptRevision: 0, structureRevision: 0,
            partialText: "", micOpen: true, bargeIn: .full, claudeSessionID: nil, activeModel: nil,
            pendingApprovals: [], pendingSpeechText: nil, speakingChunk: chunk,
            seq: seq, emittedAt: Date(timeIntervalSince1970: 1_000_000))
    }

    @Test("the view model publishes the chunk a frame carries, and only when it moves")
    func publishesTheChunk() {
        let viewModel = ConversationViewModel(seed: frame(seq: 0, nil))
        var published: [SpeakingChunk?] = []
        let token = viewModel.$speakingChunk.dropFirst().sink { published.append($0) }
        let lit = SpeakingChunk(turnID: UUID(), range: 3..<9)
        viewModel.apply(frame(seq: 1, lit), via: .pump)
        viewModel.apply(frame(seq: 2, lit), via: .pump)
        viewModel.apply(frame(seq: 3, nil), via: .pump)
        #expect(published == [lit, nil])
        #expect(viewModel.speakingChunk == nil)
        token.cancel()
    }
}

/// `ClientProjection.openReplyRowID`: the row reply deltas are landing in.
struct ClientProjectionOpenReplyRowTests {
    private let exchange = ExchangeID(rawValue: UUID())

    private func envelope(_ seq: UInt64, _ body: ServerMessage) -> ServerEnvelope {
        ServerEnvelope(
            seq: Seq(rawValue: seq), conversationID: ConversationID(rawValue: UUID()),
            at: Date(timeIntervalSince1970: 1_000_000), body: body)
    }

    @Test("the open assistant row while deltas land in it, and nothing for a user row or once it is sealed")
    func openRow() {
        let view = ClientProjection()
        #expect(view.openReplyRowID == nil)
        view.apply(envelope(1, .exchangeAccepted(ExchangeAccepted(
            exchangeID: exchange, input: "hello", queuePosition: 0, acceptedAt: Date(timeIntervalSince1970: 0)))))
        #expect(view.openReplyRowID == nil, "the last row is the user's")
        view.apply(envelope(2, .replyDelta(ReplyDelta(exchangeID: exchange, blockIndex: 0, text: "Hi."))))
        #expect(view.openReplyRowID == view.turns.last?.id)
        #expect(view.turns.last?.role == .assistant)
        view.apply(envelope(3, .replyBlockDone(exchange, blockIndex: 0)))
        #expect(view.openReplyRowID == nil, "sealed")
    }
}

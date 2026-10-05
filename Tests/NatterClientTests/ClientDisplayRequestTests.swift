import Combine
import Foundation
import NatterClient
import NatterProtocol
import Testing

/// The client's half of ADR 0018 (natter#202 phase B): the display request
/// reaches the view model through its own revision counter, bumped only when
/// a new one arrives — mirrors `ClientFileEditTests`, the same shape for
/// `fileEdits`.
@MainActor
struct ClientDisplayRequestTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let conversationID = ConversationID(
        rawValue: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!)

    private func envelope(_ seq: UInt64, _ body: ServerMessage) -> ServerEnvelope {
        ServerEnvelope(
            seq: Seq(rawValue: seq), conversationID: Self.conversationID, at: Self.t0, body: body)
    }

    private func display(_ path: String?) -> ServerMessage {
        .display(.changes, .showDiff(path: path))
    }

    @Test("the display revision moves on every display message, replacing not accumulating")
    func revisionMovesOnEachDisplay() {
        let view = ClientProjection()
        #expect(view.displayRequestRevision == 0)
        view.apply(envelope(1, display("a.swift")))
        #expect(view.displayRequestRevision == 1)
        #expect(view.displayRequest == DisplayRequest(panel: .changes, command: .showDiff(path: "a.swift")))
        view.apply(envelope(2, display("b.swift")))
        #expect(view.displayRequestRevision == 2)
        #expect(view.displayRequest == DisplayRequest(panel: .changes, command: .showDiff(path: "b.swift")))
    }

    @Test("a reset clears the request and moves the revision, so a view model drops the old one")
    func resetClears() {
        let view = ClientProjection()
        view.apply(envelope(1, display(nil)))
        let before = view.displayRequestRevision
        view.reset()
        #expect(view.displayRequest == nil)
        #expect(view.displayRequestRevision != before)
    }

    private func frame(
        seq: UInt64, request: DisplayRequest?, revision: UInt64
    ) -> ClientViewState {
        ClientViewState(
            status: .listening, transcript: [], transcriptRevision: 0, structureRevision: 0,
            partialText: "", micOpen: true, bargeIn: .full, claudeSessionID: nil,
            activeModel: nil, pendingApprovals: [], pendingSpeechText: nil,
            displayRequest: request, displayRequestRevision: revision, seq: seq, emittedAt: Self.t0)
    }

    @Test("the view model publishes displayRequest only when its revision moves")
    func publishedOnRevision() {
        let model = ConversationViewModel(seed: frame(seq: 0, request: nil, revision: 0))
        var publications = 0
        let sink = model.$displayRequest.dropFirst().sink { _ in publications += 1 }
        defer { sink.cancel() }
        let request = DisplayRequest(panel: .changes, command: .showDiff(path: "a.swift"))
        model.apply(frame(seq: 1, request: request, revision: 1), via: .pump)
        model.apply(frame(seq: 2, request: request, revision: 1), via: .pump)
        #expect(publications == 1)
        #expect(model.displayRequest == request)
    }
}

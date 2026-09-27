import Combine
import Foundation
import NatterClient
import NatterProtocol
import Testing

/// The client's half of ADR 0017: the Changes window's list reaches the view
/// model through its own revision counter, bumped only when an edit is added,
/// and the view model publishes it only when that counter moves (H7's rule).
@MainActor
struct ClientFileEditTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let conversationID = ConversationID(
        rawValue: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!)
    static let exchangeID = ExchangeID(
        rawValue: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!)

    private func envelope(_ seq: UInt64, _ body: ServerMessage) -> ServerEnvelope {
        ServerEnvelope(
            seq: Seq(rawValue: seq), conversationID: Self.conversationID, at: Self.t0, body: body)
    }

    private func edit(_ id: String) -> FileEdit {
        FileEdit(
            id: id, toolName: "Edit", kind: .edit, filePath: "/tmp/x",
            replacements: [FileEdit.Replacement(oldText: "a", newText: "b")])
    }

    private func tool(_ edit: FileEdit?) -> ServerMessage {
        .toolActivity(ToolActivity(
            exchangeID: Self.exchangeID, toolName: "Edit", friendlyName: "Edit",
            summary: "edit x", phase: .started, fileEdit: edit))
    }

    @Test("the edit revision moves when an edit is added and at no other tool call")
    func revisionMovesOnlyOnAnEdit() {
        let view = ClientProjection()
        view.apply(envelope(1, tool(nil)))
        #expect(view.fileEditRevision == 0)
        view.apply(envelope(2, tool(edit("one"))))
        #expect(view.fileEditRevision == 1)
        #expect(view.fileEdits.map(\.id) == ["one"])
        view.apply(envelope(3, tool(edit("one"))))
        #expect(view.fileEditRevision == 1, "a repeated id adds nothing")
    }

    @Test("a reset empties the list and moves the revision, so a view model drops the old edits")
    func resetClears() {
        let view = ClientProjection()
        view.apply(envelope(1, tool(edit("one"))))
        let before = view.fileEditRevision
        view.reset()
        #expect(view.fileEdits.isEmpty)
        #expect(view.fileEditRevision != before)
    }

    private func frame(seq: UInt64, edits: [FileEdit], revision: UInt64) -> ClientViewState {
        ClientViewState(
            status: .listening, transcript: [], transcriptRevision: 0, structureRevision: 0,
            partialText: "", micOpen: true, bargeIn: .full, claudeSessionID: nil,
            activeModel: nil, pendingApprovals: [], pendingSpeechText: nil,
            fileEdits: edits, fileEditRevision: revision, seq: seq, emittedAt: Self.t0)
    }

    @Test("the view model publishes the edit list only when its revision moves")
    func publishedOnRevision() {
        let model = ConversationViewModel(seed: frame(seq: 0, edits: [], revision: 0))
        var publications = 0
        let sink = model.$fileEdits.dropFirst().sink { _ in publications += 1 }
        defer { sink.cancel() }
        model.apply(frame(seq: 1, edits: [edit("one")], revision: 1), via: .pump)
        model.apply(frame(seq: 2, edits: [edit("one")], revision: 1), via: .pump)
        #expect(publications == 1)
        #expect(model.fileEdits.map(\.id) == ["one"])
    }
}

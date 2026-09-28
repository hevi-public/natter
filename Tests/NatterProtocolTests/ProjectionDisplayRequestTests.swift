import Foundation
import NatterProtocol
import Testing

/// The client fold's half of ADR 0018 (natter#202 phase B):
/// `Projection.displayRequest` collects the latest `ServerMessage.display`,
/// outside the `State` two clients must agree on — mirrors
/// `ProjectionFileEditTests`, the same shape for `fileEdits`.
struct ProjectionDisplayRequestTests {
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

    @Test("a display message sets displayRequest and reports the change")
    func setsDisplayRequest() {
        var projection = Projection()
        #expect(projection.displayRequest == nil)
        let change = projection.apply(envelope(1, display(nil)))
        #expect(projection.displayRequest == DisplayRequest(panel: .changes, command: .showDiff(path: nil)))
        #expect(change.contains(.displayRequest))
    }

    @Test("a second display message REPLACES the first — this is the latest, not a log")
    func replacesNotAccumulates() {
        var projection = Projection()
        projection.apply(envelope(1, display("a.swift")))
        let change = projection.apply(envelope(2, display("b.swift")))
        #expect(projection.displayRequest == DisplayRequest(panel: .changes, command: .showDiff(path: "b.swift")))
        #expect(change.contains(.displayRequest))
    }

    @Test("a display request does not enter the state two clients must agree on")
    func outsideState() {
        var with = Projection()
        var without = Projection()
        with.apply(envelope(1, display(nil)))
        #expect(with.state == without.state)
    }

    @Test("a display message appends no transcript row")
    func noTranscriptRow() {
        var projection = Projection()
        let before = projection.state.transcript.count
        projection.apply(envelope(1, display(nil)))
        #expect(projection.state.transcript.count == before)
    }
}

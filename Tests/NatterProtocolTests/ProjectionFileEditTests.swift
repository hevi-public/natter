import Foundation
import NatterProtocol
import Testing

/// The client fold's half of ADR 0017: `Projection.fileEdits` collects the edits
/// carried on `toolActivity`, once per call id, outside the `State` two clients
/// must agree on.
struct ProjectionFileEditTests {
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
            id: id, toolName: "Edit", kind: .edit, filePath: "/tmp/\(id).txt",
            replacements: [FileEdit.Replacement(oldText: "a", newText: "b")])
    }

    private func tool(_ edit: FileEdit?) -> ServerMessage {
        .toolActivity(ToolActivity(
            exchangeID: Self.exchangeID, toolName: "Edit", friendlyName: "Edit",
            summary: "edit x", phase: .started, fileEdit: edit))
    }

    @Test("edits are collected oldest first, and a tool call without one adds none")
    func collected() {
        var projection = Projection()
        let first = projection.apply(envelope(1, tool(edit("one"))))
        let none = projection.apply(envelope(2, tool(nil)))
        projection.apply(envelope(3, tool(edit("two"))))
        #expect(projection.fileEdits.map(\.id) == ["one", "two"])
        #expect(first.contains(.fileEdits))
        #expect(!none.contains(.fileEdits))
    }

    @Test("the same call id folded twice is one edit")
    func deduplicatedByID() {
        var projection = Projection()
        projection.apply(envelope(1, tool(edit("one"))))
        let again = projection.apply(envelope(2, tool(edit("one"))))
        #expect(projection.fileEdits.count == 1)
        #expect(!again.contains(.fileEdits))
    }

    @Test("an edit does not enter the state two clients must agree on")
    func outsideState() {
        var with = Projection()
        var without = Projection()
        with.apply(envelope(1, tool(edit("one"))))
        without.apply(envelope(1, tool(nil)))
        #expect(with.state == without.state)
    }

    @Test("a tool activity with an edit round-trips through JSON; one without encodes no key")
    func codable() throws {
        let message = ToolActivity(
            exchangeID: Self.exchangeID, toolName: "Write", friendlyName: "Write",
            summary: "write x", phase: .started,
            fileEdit: FileEdit(
                id: "w", toolName: "Write", kind: .write, filePath: "/tmp/x",
                replacements: [FileEdit.Replacement(oldText: "", newText: "hi\n")]))
        let decoded = try JSONDecoder().decode(
            ToolActivity.self, from: JSONEncoder().encode(message))
        #expect(decoded == message)
        let bare = ToolActivity(
            exchangeID: Self.exchangeID, toolName: "Bash", friendlyName: "Bash",
            summary: "run ls", phase: .started)
        let json = try #require(String(data: JSONEncoder().encode(bare), encoding: .utf8))
        #expect(!json.contains("fileEdit"))
    }
}

import NatterAgent
import NatterConversation
import NatterProtocol
import Testing

/// The reducer's half of ADR 0017: a file-editing tool call's `FileEdit` rides
/// the `toolActivity` it already emits, and changes nothing else about it.
struct ConversationFileEditTests {
    typealias T = ConversationTransitionTests

    private let edit = FileEdit(
        id: "toolu_edit_1", toolName: "Edit", kind: .edit, filePath: "/Users/hevi/notes.md",
        replacements: [FileEdit.Replacement(oldText: "a", newText: "b")])

    private func activities(_ effects: [ConversationEffect]) -> [ToolActivity] {
        effects.compactMap { effect in
            if case .emit(.toolActivity(let activity)) = effect { return activity }
            return nil
        }
    }

    @Test("a tool call's file edit is carried on the tool activity the reducer emits")
    func editIsCarried() {
        var state = T.state(after: T.sent)
        let effects = T.reduce(&state, .harness(.toolUse(
            name: "Edit", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false,
            fileEdit: edit), speech: T.live))
        #expect(activities(effects).map(\.fileEdit) == [edit])
    }

    @Test("the transcript row for an edit is the same one-line notice as without it")
    func rowUnchanged() {
        var with = T.state(after: T.sent)
        var without = T.state(after: T.sent)
        T.reduce(&with, .harness(.toolUse(
            name: "Edit", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false,
            fileEdit: edit), speech: T.live))
        T.reduce(&without, .harness(.toolUse(
            name: "Edit", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false),
            speech: T.live))
        #expect(with.transcript.turns.map(\.text) == without.transcript.turns.map(\.text))
    }
}

import Foundation
import NatterPersistence
import NatterProtocol
import Testing

/// `Conversation.titlingSlice` since #103, where one reply is several complete
/// assistant bubbles (one per content block) with tool notices between them.
///
/// The join only changes what the manual Regenerate Name gesture (and a
/// restored chat whose titling failed in an earlier run) summarizes: the
/// automatic trigger fires as soon as the slice is non-nil — the first sealed
/// bubble — and is then blocked by `.generated`/`titlingFailed` (accepted
/// 2026-09-01 on PR #112). Test 4 pins that early, one-bubble slice.
@Suite
struct ConversationTitlingSliceTests {

    private static func user(_ text: String) -> ChatTurn {
        ChatTurn(id: UUID(), role: .user, text: text, isComplete: true)
    }

    private static func bubble(_ text: String, complete: Bool = true) -> ChatTurn {
        ChatTurn(id: UUID(), role: .assistant, text: text, isComplete: complete)
    }

    private static func notice(_ text: String) -> ChatTurn {
        ChatTurn(id: UUID(), role: .notice, text: text, isComplete: true)
    }

    private static func slice(_ turns: [ChatTurn]) -> (user: String, assistant: String)? {
        Conversation(turns: turns).titlingSlice
    }

    @Test("a single-bubble reply titles from that bubble")
    func singleBubble() throws {
        let slice = try #require(Self.slice([
            Self.user("  how do I descale the kettle?\n"),
            Self.bubble(" Fill it with vinegar and water. "),
        ]))
        #expect(slice.user == "how do I descale the kettle?")
        #expect(slice.assistant == "Fill it with vinegar and water.")
    }

    @Test("a reply split by a tool call joins its complete bubbles with a blank line and skips the notice")
    func splitReplyJoins() throws {
        let slice = try #require(Self.slice([
            Self.user("read notes"),
            Self.bubble("I'll read the notes file."),
            Self.notice("[Read…]"),
            Self.bubble("It says the kettle gets descaled every Tuesday."),
        ]))
        #expect(slice.assistant
            == "I'll read the notes file.\n\nIt says the kettle gets descaled every Tuesday.")
    }

    @Test("the join stops at the next user turn")
    func joinStopsAtNextUser() throws {
        let slice = try #require(Self.slice([
            Self.user("first"),
            Self.bubble("A"),
            Self.user("second"),
            Self.bubble("C"),
        ]))
        #expect(slice.user == "first")
        #expect(slice.assistant == "A")
    }

    @Test("while the second bubble is still open only the first is used")
    func openSecondBubbleIsLeftOut() throws {
        // This is the slice the AUTOMATIC titler sees: it fires once the first
        // bubble is sealed, before the tool call returns, and is then blocked
        // for good — the accepted early title (owner decision 2026-09-01).
        let slice = try #require(Self.slice([
            Self.user("read notes"),
            Self.bubble("A"),
            Self.notice("[Read…]"),
            Self.bubble("B, half", complete: false),
        ]))
        #expect(slice.assistant == "A")
    }

    @Test("empty sealed bubbles and notices are skipped")
    func emptyBubblesAndNoticesSkipped() throws {
        let slice = try #require(Self.slice([
            Self.user("hello"),
            Self.bubble("  "),
            Self.notice("[interrupted]"),
            Self.bubble("A"),
        ]))
        #expect(slice.assistant == "A")
    }

    @Test("nothing is nameable before the first complete non-empty bubble")
    func nothingBeforeFirstSealedBubble() {
        #expect(Self.slice([Self.user("hello"), Self.bubble("A", complete: false)]) == nil)
        #expect(Self.slice([Self.user("hello"), Self.bubble("", complete: true)]) == nil)
        #expect(Self.slice([Self.bubble("A")]) == nil)
    }
}

import Foundation
import NatterProtocol
import Testing
@testable import NatterApp

/// What copying one message gives (natter#242): the turn's raw text, so a reply
/// copies with its Markdown in it, and a notice copies nothing.
struct TranscriptCopyTextTests {
    @Test("a user's message copies exactly as it was typed")
    func user() {
        #expect(TranscriptCopy.text(of: turn(.user, "  hello\nthere  ")) == "  hello\nthere  ")
    }

    @Test("an assistant reply copies its Markdown as written, whitespace and all")
    func assistant() {
        let reply = "\n**Bold** and a [link](https://example.com/a_b)\n\n- one\n- two\n"
        #expect(TranscriptCopy.text(of: turn(.assistant, reply)) == reply)
    }

    @Test("a notice copies nothing")
    func notice() {
        #expect(TranscriptCopy.text(of: turn(.notice, "Session restarted")) == nil)
    }

    @Test("a turn with no text has nothing to copy: a reply that has not started yet")
    func noText() {
        #expect(TranscriptCopy.text(of: turn(.assistant, "")) == nil)
        #expect(TranscriptCopy.text(of: turn(.user, "")) == nil)
    }
}

/// The whole conversation as Markdown (natter#242): labelled by speaker, in
/// order, one blank line between turns, notices left out.
struct TranscriptCopyMarkdownTests {
    @Test("each turn is labelled by its speaker, in order, one blank line apart")
    func labelsAndOrder() {
        let turns = [turn(.user, "hi"), turn(.assistant, "hello"), turn(.user, "bye")]
        #expect(TranscriptCopy.markdown(turns) == "**You:** hi\n\n**Natter:** hello\n\n**You:** bye")
    }

    @Test("a notice is left out, and the turns either side of it stay together")
    func noticesLeftOut() {
        let turns = [
            turn(.user, "a"), turn(.notice, "Barge-in on"), turn(.assistant, "b"), turn(.notice, "Ended"),
        ]
        #expect(TranscriptCopy.markdown(turns) == "**You:** a\n\n**Natter:** b")
    }

    @Test("an empty conversation copies as an empty string")
    func empty() {
        #expect(TranscriptCopy.markdown([]) == "")
    }

    @Test("a conversation of notices alone copies as an empty string")
    func noticesOnly() {
        #expect(TranscriptCopy.markdown([turn(.notice, "Ready")]) == "")
    }

    @Test("a turn keeps its own line breaks and Markdown, and its edges are not trimmed")
    func internalNewlines() {
        let reply = "  First line\n\n- item\n  continued\n\n```\ncode\n```\n"
        let turns = [turn(.user, "q1\nq2"), turn(.assistant, reply)]
        #expect(TranscriptCopy.markdown(turns) == "**You:** q1\nq2\n\n**Natter:** \(reply)")
    }

    @Test("a reply is copied as its Markdown source, not as the text it renders to")
    func markdownSource() {
        let reply = "**Bold** and `code`"
        #expect(TranscriptCopy.markdown([turn(.assistant, reply)]) == "**Natter:** \(reply)")
    }

    @Test("a turn with no text is left out, so no label is left with nothing after it")
    func noTextLeftOut() {
        let turns = [turn(.user, "a"), turn(.assistant, ""), turn(.user, "b")]
        #expect(TranscriptCopy.markdown(turns) == "**You:** a\n\n**You:** b")
    }

    @Test("a reply that has not started yet leaves the question alone, and nothing else")
    func replyNotStarted() {
        #expect(TranscriptCopy.markdown([turn(.user, "hi"), turn(.assistant, "")]) == "**You:** hi")
        #expect(TranscriptCopy.markdown([turn(.assistant, "")]) == "")
    }
}

/// Copy Conversation's enablement (natter#242): the menu item is enabled exactly
/// when there is something to copy, which is when the copy is not empty.
struct TranscriptCopyEnablementTests {
    @Test("Copy Conversation has something to copy only with a user's or an assistant's turn that has text")
    func onlySpokenTurnsEnable() {
        #expect(TranscriptCopy.canCopy([]) == false)
        #expect(TranscriptCopy.canCopy([turn(.notice, "Ready")]) == false)
        #expect(TranscriptCopy.canCopy([turn(.assistant, "")]) == false)
        #expect(TranscriptCopy.canCopy([turn(.user, "hi")]) == true)
        #expect(TranscriptCopy.canCopy([turn(.assistant, "reply")]) == true)
    }

    @Test("the item is enabled exactly when the copy is not empty")
    func agreesWithMarkdown() {
        let fixtures: [[ChatTurn]] = [
            [],
            [turn(.notice, "Ready")],
            [turn(.notice, "Ready"), turn(.assistant, "")],
            [turn(.user, "")],
            [turn(.user, "hi"), turn(.notice, "Ended")],
            [turn(.assistant, ""), turn(.user, "hi")],
        ]
        for turns in fixtures {
            #expect(TranscriptCopy.canCopy(turns) == !TranscriptCopy.markdown(turns).isEmpty)
        }
    }
}

private func turn(_ role: ChatTurn.Role, _ text: String) -> ChatTurn {
    ChatTurn(id: UUID(), role: role, text: text, isComplete: true)
}

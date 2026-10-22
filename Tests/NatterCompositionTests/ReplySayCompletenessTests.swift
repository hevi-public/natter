import Foundation
import NatterProtocol
import NatterSpeech
import Testing
@testable import NatterApp

/// A finished reply that ends in a `<`, `<s`, `<sa` or `<say` where a line's content
/// starts: the speech filter speaks it as text once its block ends, so the bubble,
/// told the reply is complete, shows it (natter#269). While the reply may still grow,
/// it is held back as before (`ReplySayStreamingTests.heldBack`).
struct ReplySayCompletenessTests {
    private func spoken(_ reply: String) -> String {
        var filter = SpokenReplyFilter()
        return (filter.feed(reply) + filter.flush()).map(\.text).joined()
    }

    @Test("a complete reply that ends in a begun tag where a line's content starts shows it, as the speech filter speaks it",
          arguments: ["<", "<s", "<sa", "<say"])
    func shownOnceComplete(start: String) {
        for reply in ["Done.\n\(start)", start, "- \(start)", "> \(start)", "A\n<say>x</say>\nB\n  \(start)"] {
            let shown = ReplySay(reply, isComplete: true).shown
            #expect(shown.hasSuffix(start), "\(reply.debugDescription)")
            #expect(spoken(reply).hasSuffix(start), "the filter speaks it: \(reply.debugDescription)")
            #expect(ReplySay(reply).shown.hasSuffix(start) == false, "still held while arriving: \(reply.debugDescription)")
        }
    }

    @Test("completeness changes nothing else: an unclosed say is still hidden, and so is a closing tag begun inside one",
          arguments: [
              ("Here it is.\n<say>This sel", "Here it is.\n"), ("<say>", ""), ("<say>abc</sa", ""), ("<say>abc<", ""),
              ("A\n<say>one</say>\nB", "A\n\nB"), ("```\n<sa", "```\n<sa"), ("Done. <sa", "Done. <sa"), ("<sax", "<sax"),
          ])
    func nothingElse(reply: String, shown: String) {
        #expect(ReplySay(reply, isComplete: true).shown == shown, "\(reply.debugDescription)")
    }

    @Test("a complete reply that is only a begun tag gets a bubble; while it may grow it gets none")
    func bubble() {
        for reply in ["<", "<sa", "\n<say"] {
            #expect(ReplyMarkdown.segments(for: reply).isEmpty, "\(reply.debugDescription)")
            #expect(!ReplyMarkdown.segments(for: reply, isComplete: true).isEmpty, "\(reply.debugDescription)")
            #expect(ReplyMarkdown.blocks(for: reply, isComplete: true) != ReplyMarkdown.blocks(for: reply), "\(reply.debugDescription)")
        }
    }

    @Test("a reply is copied as its bubble shows it: a finished reply's last begun tag is copied, a growing reply's is not")
    func copy() {
        let finished = ChatTurn(id: UUID(), role: .assistant, text: "Use it like:\n<sa", isComplete: true)
        #expect(TranscriptCopy.text(of: finished) == "Use it like:\n<sa")
        var growing = finished
        growing.isComplete = false
        #expect(TranscriptCopy.text(of: growing) == "Use it like:\n")
    }
}

/// The bubble's cache and view carry completeness, so a reply is read again when it
/// completes and drawn again with what that changed.
@MainActor
struct ReplyCompletenessCacheTests {
    @Test("the cache keeps a growing and a complete reading of a text apart, and reads each once")
    func keyedByCompleteness() {
        var reads: [String] = []
        let cache = ReplyMarkdownCache { text, isComplete in
            reads.append("\(text)|\(isComplete)")
            return ReplyMarkdown.rendering(for: text, isComplete: isComplete)
        }
        #expect(cache.segments(for: "<sa").isEmpty)
        #expect(!cache.segments(for: "<sa", isComplete: true).isEmpty)
        _ = cache.segments(for: "<sa", isComplete: true)
        _ = cache.segments(for: "<sa")
        #expect(reads == ["<sa|false", "<sa|true"])
    }

    @Test("a view of a complete reply is not equal to one of the same text still arriving, so SwiftUI draws it again")
    func viewEquality() {
        #expect(AssistantReplyView(text: "<sa", isComplete: true) != AssistantReplyView(text: "<sa"))
        #expect(AssistantReplyView(text: "<sa", isComplete: true) == AssistantReplyView(text: "<sa", isComplete: true))
    }

    @Test("a view draws a complete reply's reading: a reply that is only a begun tag has something to draw once complete")
    func viewReadsCompleteness() {
        #expect(AssistantReplyView(text: "Look:\n<sa").rendering.segments == ReplyMarkdown.segments(for: "Look:\n"))
        #expect(AssistantReplyView(text: "Look:\n<sa", isComplete: true).rendering.segments
            == ReplyMarkdown.segments(for: "Look:\n<sa", isComplete: true))
        #expect(AssistantReplyView(text: "Look:\n<sa", isComplete: true).rendering.segments
            != AssistantReplyView(text: "Look:\n<sa").rendering.segments)
    }
}

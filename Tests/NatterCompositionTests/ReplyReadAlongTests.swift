import Foundation
import NatterSpeech
import SwiftUI
import Testing
@testable import NatterApp

/// natter#135: a raw range of a reply, as the speech filter gives it, lights the
/// part of the bubble it was read from.
enum ReadAlongLighting {
    /// What each segment shows lit while `raw` is spoken: the lit run of a text
    /// segment, or a code block's whole text; nil for a segment with nothing lit.
    static func lit(_ reply: String, _ raw: Range<Int>) -> [String?] {
        let rendering = ReplyMarkdown.rendering(for: reply)
        return rendering.segments.enumerated().map { index, segment in
            switch segment {
            case .text(let text):
                guard let lit = rendering.sources.lit(segment: index, raw: raw) else { return nil }
                let scalars = Array(String(text.characters).unicodeScalars)[lit]
                var view = String.UnicodeScalarView()
                view.append(contentsOf: scalars)
                return String(view)
            case .code(let code):
                return rendering.isLit(segment: index, speaking: raw) ? code : nil
            case .rule:
                return nil
            }
        }
    }

    /// Everything lit, in order.
    static func litText(_ reply: String, _ raw: Range<Int>) -> [String] {
        lit(reply, raw).compactMap { $0 }
    }

    /// The UTF-16 range of `part` in `reply`, the first occurrence.
    static func range(of part: String, in reply: String) -> Range<Int> {
        guard let found = reply.range(of: part) else { return 0..<0 }
        let start = reply.utf16.distance(from: reply.startIndex, to: found.lowerBound)
        return start..<(start + part.utf16.count)
    }

    /// The reply through the real reply path: the speech filter and the sentence
    /// buffer, then what each sentence lights (its range, or for narration the
    /// block it narrates).
    static func spoken(_ reply: String) -> [(sentence: SpokenSentence, lights: Range<Int>?)] {
        var filter = SpokenReplyFilter()
        var buffer = SpokenSentenceBuffer()
        buffer.append(filter.feed(reply))
        buffer.append(filter.flush())
        var sentences = buffer.takeSentences()
        if let rest = buffer.takeRest() { sentences.append(rest) }
        return sentences.map { sentence in
            switch sentence.source {
            case .prose: (sentence, sentence.rawRange)
            case .say(let narrates): (sentence, narrates)
            }
        }
    }
}

struct ReplyReadAlongTests {
    private func expectLit(
        _ reply: String, _ spoken: String, _ shown: [String], sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let raw = ReadAlongLighting.range(of: spoken, in: reply)
        #expect(!raw.isEmpty, "\(spoken.debugDescription) is not in the reply", sourceLocation: sourceLocation)
        #expect(ReadAlongLighting.litText(reply, raw) == shown, sourceLocation: sourceLocation)
    }

    @Test("a sentence of plain prose lights exactly itself")
    func plainProse() {
        expectLit("First one. Second one.", "First one.", ["First one."])
        expectLit("First one. Second one.", "Second one.", ["Second one."])
    }

    @Test("markup the bubble does not show is skipped: emphasis, code spans, a heading's marks, a list's marker, a quote's")
    func markupIsSkipped() {
        expectLit("**Bold** start. Then `code` here.", "**Bold** start.", ["Bold start."])
        expectLit("**Bold** start. Then `code` here.", "Then `code` here.", ["Then code here."])
        expectLit("# Title\nBody text.", "Title", ["Title"])
        expectLit("- one item.\n- two item.", "two item.", ["two item."])
        expectLit("1. one item.\n2. two item.", "one item.", ["one item."])
        expectLit("> quoted line. More.", "quoted line.", ["quoted line."])
    }

    @Test("a link lights its label and the note after it, not where it goes")
    func linkAndNote() {
        expectLit("See [the docs](https://example.com/a). Next.", "See [the docs](https://example.com/a).",
                  ["See the docs (example.com)."])
        expectLit("See [the docs](https://example.com/a). Next.", "Next.", ["Next."])
        expectLit("Go to https://github.com/x now. Next.", "Go to https://github.com/x now.",
                  ["Go to https://github.com/x now."])
    }

    @Test("text the parser decodes is still found: an entity, an escape, an underscore kept as text")
    func decoded() {
        expectLit("Tom &amp; Jerry. Next.", "Tom &amp; Jerry.", ["Tom & Jerry."])
        expectLit("Use \\*stars\\* here. Next.", "Use \\*stars\\* here.", ["Use *stars* here."])
        expectLit("Use snake_case here. Done.", "Use snake_case here.", ["Use snake_case here."])
        expectLit("Use snake_case here. Done.", "Done.", ["Done."])
    }

    @Test("offsets are the raw reply's: after a <say> the bubble leaves out, and across an emoji")
    func rawOffsets() {
        expectLit("<say>Said, not shown.</say>\nShown text. More.", "Shown text.", ["Shown text."])
        // The same words said and then shown: what is shown is found where it is shown.
        let twice = "<say>Same words.</say>\nSame words."
        let shownAt = ReadAlongLighting.range(of: "</say>\nSame words.", in: twice)
        #expect(ReadAlongLighting.litText(twice, (shownAt.lowerBound + 7)..<shownAt.upperBound) == ["Same words."])
        expectLit("\u{1F600} one. two \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} three.", "two \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} three.",
                  ["two \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} three."])
    }

    @Test("a character decoded from an entity is lit where it stands, and the same character further on does not pull the rest after it")
    func entityFoundNowhereNear() {
        let filler = String(repeating: "Some words in between. ", count: 4)
        let reply = "Tom &copy; Jerry. " + filler + "Then \u{00A9} here."
        expectLit(reply, "Tom &copy; Jerry.", ["Tom \u{00A9} Jerry."])
        expectLit(reply, "Then \u{00A9} here.", ["Then \u{00A9} here."])
    }

    @Test("nothing drawn carries the marks the map reads")
    func marksAreOff() {
        let reply = "- item [a](https://example.com/x).\n\n> quote\n\n| a | b |\n|---|---|\n| 1 | 2 |"
        for segment in ReplyMarkdown.rendering(for: reply).segments {
            guard case .text(let text) = segment else { continue }
            #expect(text.runs.allSatisfy { $0[ReplyAddedText.self] == nil })
        }
    }

    @Test("narration of a fence lights the code box, and narration of a table lights its rows whole")
    func blocks() {
        let fence = "Look:\n```sql\nSELECT 1;\n```\n<say>This selects one row.</say>\nAfter."
        #expect(ReadAlongLighting.lit(fence, ReadAlongLighting.range(of: "```sql\nSELECT 1;\n```", in: fence))
                == [nil, "SELECT 1;", nil])
        let table = "Totals:\n\n| a | b |\n|---|---|\n| 1 | 2 |\n<say>Two columns.</say>\n"
        expectLit(table, "| a | b |\n|---|---|\n| 1 | 2 |", ["a | b\n1 | 2"])
    }

    @Test("nothing is lit for a range the bubble does not show, or an empty one")
    func nothingLit() {
        let reply = "<say>Said, not shown.</say>\nShown."
        #expect(ReadAlongLighting.litText(reply, ReadAlongLighting.range(of: "Said, not shown.", in: reply)).isEmpty)
        #expect(ReadAlongLighting.litText(reply, 3..<3).isEmpty)
    }

    @Test("lighting changes the background of the lit text and nothing else")
    func onlyTheBackground() {
        let reply = "**Bold** start. Then [a link](https://example.com/x) here."
        let rendering = ReplyMarkdown.rendering(for: reply)
        guard case .text(let text) = rendering.segments[0] else { Issue.record("no text segment"); return }
        let raw = ReadAlongLighting.range(of: "Then [a link](https://example.com/x) here.", in: reply)
        let lit = rendering.text(text, segment: 0, speaking: raw)
        #expect(String(lit.characters) == String(text.characters))
        var unlit = lit
        unlit.backgroundColor = nil
        #expect(unlit == text, "an attribute other than the background changed")
        let litRuns = lit.runs.filter { $0.backgroundColor != nil }.map { String(lit[$0.range].characters) }
        #expect(litRuns.joined() == "Then a link (example.com) here.")
        #expect(rendering.text(text, segment: 0, speaking: nil) == text)
    }

    @Test("a cached reply is read once, however often the highlight moves")
    @MainActor
    func highlightDoesNotReparse() {
        var reads = 0
        let cache = ReplyMarkdownCache { text in
            reads += 1
            return ReplyMarkdown.rendering(for: text)
        }
        let reply = "One. Two. Three."
        for range in [0..<4, 5..<9, 10..<16, 0..<4] {
            let rendering = cache.rendering(for: reply)
            guard case .text(let text) = rendering.segments[0] else { continue }
            _ = rendering.text(text, segment: 0, speaking: range)
        }
        #expect(reads == 1)
    }

    @Test("a view that lights a different range is a different view; one that lights nothing is the plain one")
    func viewEquality() {
        #expect(AssistantReplyView(text: "a. b.", speaking: nil) == AssistantReplyView(text: "a. b."))
        #expect(AssistantReplyView(text: "a. b.", speaking: 0..<2) != AssistantReplyView(text: "a. b."))
        #expect(AssistantReplyView(text: "a. b.", speaking: 0..<2) != AssistantReplyView(text: "a. b.", speaking: 3..<5))
    }

    /// Replies built from parts that each hold a marker word where the bubble
    /// shows it, through the real speech filter and sentence buffer. Each sentence
    /// must light exactly the markers of the raw text it lights, and every one of
    /// them: none of another sentence's, none missing.
    @Test("through the real speech path, every sentence lights its own markers and no other's", arguments: 0..<60)
    func generated(seed: Int) {
        var random = SeededGenerator(seed: UInt64(seed) &+ 135)
        var counter = 0
        func marker() -> String {
            counter += 1
            return "Qm\(counter)z"
        }
        var lines: [String] = []
        for _ in 0..<Int.random(in: 2...7, using: &random) {
            let m = marker(), n = marker()
            let line: String
            switch Int.random(in: 0..<12, using: &random) {
            case 0: line = "Plain \(m) words. And \(n) more."
            case 1: line = "**Bold \(m)** start. Then `code \(n)` here."
            case 2: line = "See [the \(m) docs](https://example.com/a/b). Then \(n)."
            case 3: line = "- item \(m) one.\n- item \(n) two."
            case 4: line = "1. step \(m).\n2. step \(n)."
            case 5: line = "> quoted \(m). Also \(n)."
            case 6: line = "## Head \(m)\nBody \(n) text."
            case 7: line = "Use snake_\(m) and _\(n)_ here."
            case 8: line = "```\ncode \(m)\n```\n<say>That is \(n) code.</say>"
            case 9: line = "| h \(m) | x |\n|---|---|\n| c | y |\n<say>A \(n) table.</say>"
            case 10: line = "Go to https://\(m).example.com/x now. Then \(n)."
            default: line = "Tom &amp; \(m) Jerry. \(n) \u{1F600} end."
            }
            lines.append(line)
        }
        let reply = lines.joined(separator: Bool.random(using: &random) ? "\n" : "\n\n")
        let markerPattern = /Qm\d+z/
        func markers(_ text: String) -> Set<String> { Set(text.matches(of: markerPattern).map { String($0.output) }) }

        for (sentence, lights) in ReadAlongLighting.spoken(reply) {
            guard let lights else { continue }
            let rawSlice = String(decoding: Array(reply.utf16)[lights], as: UTF16.self)
            let lit = ReadAlongLighting.litText(reply, lights).joined(separator: "\n")
            #expect(markers(lit) == markers(rawSlice),
                    "\(sentence.text.debugDescription) lit \(lit.debugDescription) for \(rawSlice.debugDescription) in \(reply.debugDescription)")
        }
    }
}

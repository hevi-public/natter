import Foundation
import SwiftUI
import Testing
@testable import NatterApp

/// How an assistant reply's Markdown is read into blocks (natter#188).
struct ReplyBlockStructureTests {
    /// One line per block: its kind, and its text.
    private func outline(_ reply: String) -> [String] {
        ReplyMarkdown.blocks(for: reply).map { block in
            let text = String(block.text.characters)
            switch block.kind {
            case .paragraph: return "p: \(text)"
            case .heading(let level): return "h\(level): \(text)"
            case .listItem(let depth, let marker): return "li\(depth) \(marker): \(text)"
            case .quote: return "q: \(text)"
            case .tableRow: return "row: \(text)"
            case .code: return "code: \(text)"
            case .rule: return "rule"
            }
        }
    }

    @Test("paragraphs are split at blank lines, and a single newline stays a newline")
    func paragraphs() {
        #expect(outline("First line\nsecond line\n\nNext paragraph") == ["p: First line\nsecond line", "p: Next paragraph"])
        #expect(outline("hard  \nbreak") == ["p: hard\nbreak"])
    }

    @Test("a heading carries its level and its own font, and a paragraph has none")
    func headings() throws {
        #expect(outline("# One\n## Two\n###### Six\ntext") == ["h1: One", "h2: Two", "h6: Six", "p: text"])
        let blocks = ReplyMarkdown.blocks(for: "# Title\n\nbody")
        #expect(try #require(blocks.first).text.runs.allSatisfy { $0.font != nil })
        #expect(try #require(blocks.last).text.runs.allSatisfy { $0.font == nil })
    }

    @Test("bullets follow the nesting, and a different marker starts a new list")
    func bullets() {
        #expect(outline("- a\n- b\n  - c\n    - d\n* e") == ["li0 •: a", "li0 •: b", "li1 ◦: c", "li2 ▪: d", "li0 •: e"])
    }

    @Test("a numbered item keeps the number it has: the list's own start, then counting")
    func numbers() {
        #expect(outline("1. one\n2. two\n3. three") == ["li0 1.: one", "li0 2.: two", "li0 3.: three"])
        #expect(outline("3. three\n4. four") == ["li0 3.: three", "li0 4.: four"])
    }

    @Test("a numbered list that a code block interrupts carries on from the number it had")
    func numbersAfterCode() {
        #expect(outline("1. one\n\n   ```bash\n   cmd\n   ```\n\n2. two") == ["li0 1.: one", "code: cmd", "li0 2.: two"])
    }

    @Test("a second paragraph in a list item is a paragraph, with no bullet of its own")
    func listItemContinued() {
        #expect(outline("- item\n\n  more of the item\n- next") == ["li0 •: item", "p: more of the item", "li0 •: next"])
    }

    @Test("a fenced block is its code verbatim, without the newline that ends it")
    func fencedCode() {
        #expect(outline("```swift\nlet a = 1\n\n    indented\n```") == ["code: let a = 1\n\n    indented"])
        #expect(outline("~~~\nplain\n~~~") == ["code: plain"])
        #expect(outline("````\n```\ninner\n```\n````") == ["code: ```\ninner\n```"])
    }

    @Test("a fence that is never closed makes everything after it code")
    func unclosedFence() {
        #expect(outline("intro\n\n```swift\nlet a = 1\nlet b = 2") == ["p: intro", "code: let a = 1\nlet b = 2"])
    }

    @Test("markup inside a code span is not read, and its URL is not a link")
    func codeSpan() {
        let reply = "`https://example.com` and `**not bold**`"
        #expect(ReplyReading.shown(reply) == "https://example.com and **not bold**")
        #expect(ReplyReading.links(reply).isEmpty)
        #expect(ReplyReading.textRuns(reply).filter { $0.intent == .code }.map(\.text) == ["https://example.com", "**not bold**"])
    }

    @Test("a thematic break is a rule, a quote is a quote, a table row is its cells in a line")
    func otherBlocks() {
        #expect(outline("above\n\n---\n\nbelow") == ["p: above", "rule", "p: below"])
        #expect(outline("> quoted line\n> second") == ["q: quoted line\nsecond"])
        #expect(outline("| a | b |\n|---|---|\n| 1 | 2 |") == ["row: a | b", "row: 1 | 2"])
    }

    @Test("an HTML block next to ordinary paragraphs is shown as written, between them")
    func htmlBlock() {
        // The parser gives such a run no block at all: it must not be dropped, and
        // another paragraph beside it must not hide that it was.
        #expect(outline("para\n\n<div>hi</div>\n\nafter") == ["p: para", "p: <div>hi</div>", "p: after"])
    }

    @Test("inline HTML and angle brackets are text")
    func inlineHtml() {
        #expect(outline("Use Array<String> and <b>bold</b> or a <T, Error> b") == ["p: Use Array<String> and <b>bold</b> or a <T, Error> b"])
    }

    @Test("escapes and entities are read, and nothing else is changed")
    func escapes() {
        #expect(outline("a &amp; b \\* c") == ["p: a & b * c"])
    }

    @Test("a reply with nothing in it has no blocks")
    func blank() {
        for reply in ["", "   ", "\n\n", "\t \n"] {
            #expect(ReplyMarkdown.blocks(for: reply).isEmpty, "\(reply.debugDescription)")
            #expect(ReplyMarkdown.segments(for: reply).isEmpty, "\(reply.debugDescription)")
        }
    }
}

/// The inline styles a reply keeps.
struct ReplyInlineStyleTests {
    @Test("bold, italic, code, strikethrough and bold italic come through as styles")
    func styles() {
        let runs = ReplyReading.textRuns("**b** *i* `c` ~~s~~ ***bi***").filter { $0.intent != nil }
        #expect(runs.map(\.text) == ["b", "i", "c", "s", "bi"])
        #expect(runs.map { $0.intent ?? [] } == [.stronglyEmphasized, .emphasized, .code, .strikethrough, [.emphasized, .stronglyEmphasized]])
    }

    @Test("a soft line break is kept as a newline, not turned into a space")
    func softBreak() {
        #expect(ReplyReading.shown("one\ntwo\nthree") == "one\ntwo\nthree")
        #expect(ReplyReading.shown("- item one\n  continues here") == "\u{2022}\u{00A0}item one\ncontinues here")
    }

    @Test("markup that is never closed stays as typed")
    func unclosedMarkup() {
        #expect(ReplyReading.shown("text **bold") == "text **bold")
        #expect(ReplyReading.textRuns("text **bold").allSatisfy { $0.intent == nil })
    }
}

/// A reply arrives token by token: whatever prefix of it is on screen, the
/// bubble shows it, and shows all of it.
struct ReplyStreamingTests {
    /// Covers every block and inline kind the reply reads, with no link
    /// destination and no fence language: the two things a parser consumes.
    static let sample = """
    # Plan for today

    Some **bold** and *italic* words with `inline code` and ~~struck~~ text.

    - first item
    - second item
      - nested item

    1. step one
    2. step two

    ```
    let value = 1
    print(value)
    ```

    > a quoted line

    ---

    | name | role |
    |------|------|
    | Ann  | dev  |

    Closing words.
    """

    private func letters(_ text: String) -> String { text.filter(\.isLetter) }

    @Test("at every point of a reply's arrival, every letter written so far is shown, in order")
    func noLetterIsLost() {
        let characters = Array(Self.sample)
        for end in 0...characters.count {
            let prefix = String(characters[..<end])
            #expect(letters(ReplyReading.shown(prefix)) == letters(prefix), "after \(prefix.debugDescription)")
        }
    }

    @Test("a reply that has only begun a code block shows what it has, then the code")
    func codeBlockBegins() {
        #expect(ReplyReading.shown("```") == "```")
        #expect(ReplyReading.shown("```swift") == "```swift")
        #expect(ReplyReading.shown("Here:\n```swift\nlet a") == "Here:\nlet a")
        #expect(ReplyMarkdown.segments(for: "Here:\n```swift\nlet a").last == .code("let a"))
    }

    @Test("text the parser reads to nothing is shown as it was written", arguments: [
        "```", "```swift", "~~~", "```\n```", String(repeating: ">", count: 50),
    ])
    func unreadableText(reply: String) {
        #expect(ReplyReading.shown(reply) == reply, "\(reply.debugDescription)")
    }

    @Test("a reply with a link reference definition is shown as written, whether or not a link refers to it", arguments: [
        "See the docs.\n\n[1]: https://docs.example.com",
        "Text [1].\n\n[1]: https://example.com \"Title\"",
        "[Note]: please\n\nok",
        "**bold**\n\n  [a]: <https://x.example>\nnext line",
    ])
    func linkDefinition(reply: String) {
        // The parser consumes a definition and its URL with it.
        #expect(ReplyReading.shown(reply) == reply, "\(reply.debugDescription)")
    }

    @Test("a ']:' that does not start a line leaves the reply's Markdown alone")
    func notADefinition() {
        #expect(ReplyReading.shown("see [a](https://x.example): done **b**") == "see a (x.example): done b")
    }

    @Test("a construct that has been opened and not yet closed shows as typed", arguments: [
        "**bold", "*it", "`code", "[label](", "[label](https://exa", "[label](https://example.com", "# ", "- ", "> ",
        "1.", "<a href=\"x", "![alt](http",
    ])
    func partialConstruct(reply: String) {
        #expect(ReplyReading.shown(reply) == reply, "\(reply.debugDescription)")
    }

    @Test("any text at all renders, and renders something when it has something to show")
    func anyText() {
        var generator = SeededGenerator(seed: 2026_10_09)
        let tokens = [
            "#", "##", "*", "**", "_", "__", "`", "```", "~~~", "~~", "[", "]", "(", ")", "<", ">", "!", "|", "-", "+", "---",
            "1.", "2)", "\n", "\n\n", " ", "    ", "\t", "\r\n", "http://", "https://a.b/c", "www.", "@", ":", "\\", "&amp;", "&#x41;",
            "a", "Z", "é", "日本", "😀", "\u{0}", "\u{202E}", "\u{200B}", "[a](b)", "[a][b]", "[b]: c", "<a>", "</a>", "<!--", "-->",
        ]
        // A "<" at the very end may be the start of a `<say>` and is held back (`ReplySay`), so a
        // reply that is nothing else has nothing to show: these are the edge of that, then 2,000 random ones.
        var replies = ["<", " <", "\n<", "<<", "a<", "<\n", "<a"]
        for _ in 0..<2000 {
            var reply = ""
            for _ in 0..<Int.random(in: 1...60, using: &generator) {
                reply += tokens.randomElement(using: &generator) ?? ""
            }
            replies.append(reply)
        }
        for reply in replies {
            let segments = ReplyMarkdown.segments(for: reply)
            // What has something to show is read off the reply here, not off the strip under test.
            let body = reply.hasSuffix("<") ? String(reply.dropLast()) : reply
            if body.contains(where: { !$0.isWhitespace }) {
                let nothingShown = ReplyReading.shown(reply).allSatisfy { $0.isWhitespace }
                #expect(!segments.isEmpty, "\(reply.debugDescription)")
                #expect(!nothingShown, "\(reply.debugDescription)")
            }
        }
    }
}

/// How blocks are put together for the bubble.
struct ReplySegmentTests {
    @Test("consecutive paragraphs, headings, list items and quotes are one text, so one drag selects them all")
    func oneTextToSelect() {
        let reply = "# Title\n\nA paragraph.\n\n- item\n\n> quote\n\nLast."
        let segments = ReplyMarkdown.segments(for: reply)
        #expect(segments.count == 1)
        #expect(ReplyReading.shown(reply) == "Title\nA paragraph.\n\u{2022}\u{00A0}item\n\n> quote\n\nLast.")
    }

    @Test("a code block and a rule stand apart, and the text around them is a text each side")
    func codeAndRuleStandApart() {
        let segments = ReplyMarkdown.segments(for: "before\n\n- b\n\n```\ncode\n```\n\n---\n\nafter")
        #expect(segments.count == 4)
        guard segments.count == 4 else { return }
        #expect(segments[1] == .code("code"))
        #expect(segments[2] == .rule)
        #expect(ReplyReading.textSegments("before\n\n- b\n\n```\ncode\n```\n\n---\n\nafter").map { String($0.characters) }
            == ["before\n\u{2022}\u{00A0}b", "after"])
    }

    @Test("a nested item is indented by its depth and a numbered item shows its number")
    func listPrefixes() {
        #expect(ReplyReading.shown("- a\n  - b\n    - c") == "\u{2022}\u{00A0}a\n\u{2003}\u{25E6}\u{00A0}b\n\u{2003}\u{2003}\u{25AA}\u{00A0}c")
        #expect(ReplyReading.shown("3. c\n4. d") == "3.\u{00A0}c\n4.\u{00A0}d")
    }

    @Test("a quote is marked with a '>' in the secondary colour")
    func quoteMark() {
        let runs = ReplyReading.textRuns("> said")
        #expect(runs == [
            ShownRun(text: "> ", link: nil, intent: nil, isSecondary: true),
            ShownRun(text: "said", link: nil, intent: nil, isSecondary: false),
        ])
    }

    @Test("paragraphs are a blank line apart, and a heading or a list sits close to what it introduces")
    func spacing() {
        #expect(ReplyReading.shown("one\n\ntwo") == "one\n\ntwo")
        #expect(ReplyReading.shown("# H\n\nbody") == "H\nbody")
        #expect(ReplyReading.shown("Steps:\n\n- a\n- b\n\nAfter") == "Steps:\n\u{2022}\u{00A0}a\n\u{2022}\u{00A0}b\n\nAfter")
        #expect(ReplyReading.shown("| a | b |\n|---|---|\n| 1 | 2 |") == "a | b\n1 | 2")
    }
}

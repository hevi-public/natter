import Foundation
import Testing
@testable import NatterApp

/// An underscore is text and never emphasis (natter#188): the agent is told to
/// write plain text, and `__init__`, `snake_case` and `_private` turn up in plain
/// replies. `*` still emphasises.
struct ReplyUnderscoreTests {
    private func underscores(_ text: String) -> Int { text.filter { $0 == "_" }.count }

    @Test("an underscore makes no emphasis, and every one of them is shown", arguments: [
        "call __init__ now", "a snake_case name", "an _x_ here", "also __x__ and ___y___ and ____z____",
        "_private and trailing_ and _", "mixed_case_names and a_b_c", "__main__.py runs _a_ __b__ ___c___",
    ])
    func literal(reply: String) {
        #expect(ReplyReading.shown(reply) == reply, "\(reply.debugDescription)")
        #expect(ReplyReading.textRuns(reply).allSatisfy { $0.intent == nil }, "\(reply.debugDescription)")
    }

    @Test("a line of underscores is text and not a rule")
    func underscoreLine() {
        #expect(ReplyMarkdown.blocks(for: "___").map(\.kind) == [.paragraph])
        #expect(ReplyReading.shown("above\n\n___\n\nbelow") == "above\n\n___\n\nbelow")
    }

    @Test("a star still emphasises around underscores, and keeps them")
    func starsStay() {
        let runs = ReplyReading.textRuns("an *snake_case* and **__init__** and a*b_c*d word").filter { $0.intent != nil }
        #expect(runs.map(\.text) == ["snake_case", "__init__", "b_c"])
        #expect(runs.map { $0.intent ?? [] } == [.emphasized, .stronglyEmphasized, .emphasized])
    }

    @Test("underscores in code spans and fences are verbatim")
    func inCode() {
        let spans = ReplyReading.textRuns("use `__init__` and `a_b` and ``c_`d_``")
        #expect(spans.filter { $0.intent == .code }.map(\.text) == ["__init__", "a_b", "c_`d_"])
        #expect(ReplyMarkdown.segments(for: "```\n__init__\n_x_ _y_\n```") == [.code("__init__\n_x_ _y_")])
        #expect(ReplyMarkdown.segments(for: "~~~swift\nlet _a_ = __b__\n~~~") == [.code("let _a_ = __b__")])
        #expect(ReplyMarkdown.segments(for: "text\n\n```\nunclosed _x_ __y__") == [.text(AttributedString("text")), .code("unclosed _x_ __y__")])
    }

    @Test("underscores in a link's label and URL, a bare URL, an angle autolink and an address come out whole", arguments: [
        ("[snake_case](https://example.com/a_b)", "snake_case", "https://example.com/a_b"),
        ("see https://example.com/my_file_name.swift now", "https://example.com/my_file_name.swift", "https://example.com/my_file_name.swift"),
        ("see https://example.com/_private_/x here", "https://example.com/_private_/x", "https://example.com/_private_/x"),
        ("<https://example.com/_x_/y>", "https://example.com/_x_/y", "https://example.com/_x_/y"),
        ("mail first_last@example.com now", "first_last@example.com", "mailto:first_last@example.com"),
        ("go https://my_bucket.s3.example.com/x now", "https://my_bucket.s3.example.com/x", "https://my_bucket.s3.example.com/x"),
        ("see https://example.com/__init__.py is a file", "https://example.com/__init__.py", "https://example.com/__init__.py"),
    ])
    func linksKeepTheirUnderscores(reply: String, label: String, url: String) {
        let links = ReplyReading.links(reply)
        #expect(links.map(\.label) == [label], "\(reply.debugDescription)")
        #expect(links.map(\.url.absoluteString) == [url], "\(reply.debugDescription)")
        #expect(ReplyReading.shown(reply).contains(label), "\(reply.debugDescription)")
    }

    @Test("a backslash before an underscore is shown with it")
    func backslashIsShown() {
        #expect(ReplyReading.shown("snake\\_case and \\_x\\_") == "snake\\_case and \\_x\\_")
    }

    @Test("underscores in headings, lists, quotes and table cells are kept")
    func inBlocks() {
        let reply = "# __init__ heading\n\n- item_one\n- _item_two_\n\n> quote_with__underscores\n\n| a_b | c_d |\n|-----|-----|\n| _x_ | y__ |"
        #expect(ReplyReading.shown(reply).filter { $0 == "_" }.count == underscores(reply))
        let kinds = ReplyMarkdown.blocks(for: reply).map(\.kind)
        #expect(kinds == [.heading(level: 1), .listItem(depth: 0, marker: "•"), .listItem(depth: 0, marker: "•"), .quote, .tableRow, .tableRow])
    }

    /// Underscores in prose, emphasis, a heading, lists, a quote, table cells, a code
    /// span and a fence; no link destination and no fence language.
    static let sample = """
    # __init__ heading

    Use snake_case, _private and __dunder__ names with *emphasis_inside* and **bold__too**, or `code_span_`.

    - item_one
    - _item_two_

    > quote_with__underscores

    | a_b | c_d |
    |-----|-----|
    | _x_ | y__ |

    ```
    code_block __init__
    ```

    End_.
    """

    @Test("at every point of a reply's arrival, every underscore written so far is shown")
    func noUnderscoreIsLost() {
        let characters = Array(Self.sample)
        for end in 0...characters.count {
            let prefix = String(characters[..<end])
            #expect(ReplyReading.shown(prefix).filter { $0 == "_" }.count == underscores(prefix), "after \(prefix.debugDescription)")
        }
    }

    @Test("a reply that holds a stand-in for an underscore still shows every underscore; one that holds them all is shown as written")
    func standInInUse() {
        let first = ReplyUnderscores.standIns[0]
        let reply = "a \(first) b __init__ c *d_e*"
        #expect(ReplyReading.shown(reply) == "a \(first) b __init__ c d_e")
        let all = ReplyUnderscores.standIns.joined(separator: " ") + " and _x_ and *y*"
        #expect(ReplyReading.shown(all) == all)
    }

    @Test("a reply with no underscore is handed to the parser as it is")
    func noUnderscore() throws {
        let text = "plain **words** with no mark"
        let swapped = try #require(ReplyUnderscores(of: text))
        #expect(swapped.parsed == text)
        #expect(swapped.restoring("anything") == "anything")
    }
}

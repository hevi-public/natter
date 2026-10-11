import NatterSpeech
import Testing

/// Replies assembled from parts whose spoken form is known, in seeded random order.
/// What the filter should say is then the parts' spoken forms joined, which tests
/// the grammar where the neighbours of a fence, a table or a `<say>` are anything
/// at all. Fixed seeds: a failure here names its seed and fails the same way again.
enum ReplyParts {
    struct Part {
        var raw: String
        var spoken: String
    }

    private static let sentences = [
        "The build passes now.", "Here is the plan", "That took about a minute.", "Right", "caf\u{E9} \u{1F44D} \u{65E5}\u{672C}\u{8A9E}",
        "It costs 5 dollars, roughly.", "Okay then", "e.g. Tuesday works",
    ]
    private static let codeLines = [
        "let x = 1", "SELECT * FROM users;", "<say>not narration</say>", "| a | b |", "**not bold**", "```js",
        "[not](a link)", "    indented", "", "# not a heading", "- not a bullet", "https://example.com/x", "~~~", "`",
    ]

    private static func pick(_ items: [String], _ random: inout SeededGenerator) -> String {
        items[Int.random(in: 0..<items.count, using: &random)]
    }

    static func part(using random: inout SeededGenerator) -> Part {
        let words = pick(sentences, &random)
        switch Int.random(in: 0..<17, using: &random) {
        case 0, 1, 2: return Part(raw: words + "\n", spoken: words + "\n")
        case 3: return Part(raw: "## " + words + "\n", spoken: words + "\n")
        case 4: return Part(raw: "- " + words + "\n", spoken: words + "\n")
        case 5: return Part(raw: "  \(Int.random(in: 1...30, using: &random)). " + words + "\n", spoken: words + "\n")
        case 6: return Part(raw: "> " + words + "\n", spoken: words + "\n")
        case 7: return Part(raw: "---\n", spoken: "\n")
        case 8: return Part(raw: "\n", spoken: "\n")
        case 9: return fence(using: &random)
        case 10: return table(using: &random)
        case 11: return Part(raw: "<say>" + words + "</say>\n", spoken: words + "\n\n")
        case 12: return Part(raw: "<say>\n" + words + "\nSecond line.\n</say>\n", spoken: "\n" + words + "\nSecond line.\n\n")
        case 13: return Part(raw: "See [a label](https://example.com/p) for **more** on `x_y`.\n", spoken: "See a label for more on x_y.\n")
        case 14: return Part(raw: "Visit https://host.example/path?q=1, or www.example.org.\n", spoken: "Visit host.example, or www.example.org.\n")
        case 15: return Part(raw: "A *light* and __heavy__ touch with 2 * 3 and snake_case.\n", spoken: "A light and heavy touch with 2 * 3 and snake_case.\n")
        default: return Part(raw: "\(words) \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\r\n", spoken: "\(words) \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\r\n")
        }
    }

    /// A fence of either character and any length from three, around lines that must
    /// not be spoken or end it: none is a closer.
    static func fence(using random: inout SeededGenerator) -> Part {
        let marker = Bool.random(using: &random) ? "`" : "~"
        let opener = String(repeating: marker, count: Int.random(in: 3...5, using: &random))
        let info = Bool.random(using: &random) ? "swift" : ""
        let indent = Bool.random(using: &random) ? "   " : ""
        var lines = [indent + opener + info]
        for _ in 0..<Int.random(in: 0...4, using: &random) {
            var line = pick(codeLines, &random)
            // A line that would close this fence is not part of the fixture.
            if line.hasPrefix(String(repeating: marker, count: 3)) { line = "// " + line }
            lines.append(line)
        }
        lines.append(indent + opener)
        return Part(raw: lines.joined(separator: "\n") + "\n", spoken: "")
    }

    static func table(using random: inout SeededGenerator) -> Part {
        var lines = ["| name | note |", Bool.random(using: &random) ? "|:--|--:|" : "|---|---|"]
        for _ in 0..<Int.random(in: 0...3, using: &random) {
            lines.append("| \(pick(sentences, &random)) | `x` |")
        }
        return Part(raw: lines.joined(separator: "\n") + "\n", spoken: "")
    }

    static func reply(using random: inout SeededGenerator) -> Part {
        let parts = (0..<Int.random(in: 1...8, using: &random)).map { _ in part(using: &random) }
        return Part(raw: parts.map(\.raw).joined(), spoken: parts.map(\.spoken).joined())
    }
}

struct SpokenReplyFilterFuzzTests {
    @Test("a reply made of known parts is spoken as those parts are, at any cut", arguments: Array(0..<250))
    func knownParts(seed: Int) {
        var random = SeededGenerator(seed: UInt64(seed) &+ 1_000)
        let reply = ReplyParts.reply(using: &random)
        let whole = FilterHarness.run(reply.raw)
        #expect(FilterHarness.spoken(whole) == reply.spoken, Comment(rawValue: "seed \(seed): \(reply.raw.debugDescription)"))
        let ranges = FilterHarness.rangeProblems(whole, in: reply.raw)
        #expect(ranges.isEmpty, Comment(rawValue: "seed \(seed): \(ranges.prefix(2))"))
        let splits = FilterHarness.splitProblems(reply.raw, whole: whole)
        #expect(splits.isEmpty, Comment(rawValue: "seed \(seed): \(splits.prefix(1))"))
    }

    /// Text built from the characters Markdown means something by, so almost every
    /// line is malformed or half a construct. There is no spoken form to compare
    /// with; what must hold is everything that holds of any reply.
    @Test("any text at all gets sound ranges and the same speech at every cut", arguments: Array(0..<600))
    func anyText(seed: Int) {
        let alphabet = Array("`~|<>[]()*_#-+.!:\"\\/ \t\n\r\n abchtps1229é\u{1F44D}\u{200D}\u{301}") + Array("http") + Array("say")
        var random = SeededGenerator(seed: UInt64(seed) &+ 50_000)
        let fragments = ["```", "~~~", "<say>", "</say>", "https://a.b/c", "[x](y)", "| a |", "|---|", "\n", "\n", "**", "`", "1. ", "- ", "> ", "# "]
        var text = ""
        for _ in 0..<Int.random(in: 0..<40, using: &random) {
            if Int.random(in: 0..<3, using: &random) == 0 {
                text += fragments[Int.random(in: 0..<fragments.count, using: &random)]
            } else {
                text.append(alphabet[Int.random(in: 0..<alphabet.count, using: &random)])
            }
        }
        let whole = FilterHarness.run(text)
        let ranges = FilterHarness.rangeProblems(whole, in: text)
        #expect(ranges.isEmpty, Comment(rawValue: "seed \(seed): \(text.debugDescription): \(ranges.prefix(2))"))
        let splits = FilterHarness.splitProblems(text, whole: whole)
        #expect(splits.isEmpty, Comment(rawValue: "seed \(seed): \(text.debugDescription): \(splits.prefix(1))"))
    }
}

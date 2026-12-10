import NatterSpeech
import Testing

/// Random replies dense in `<say>` grammar, from the differential fuzz that checked
/// part B against part A (2026-10-10, not kept then; NatterApp's README), committed
/// for natter#269. Half are a soup of tokens, half are lines from templates that put
/// a tag behind markers, in a fence, in a code span, in a link's label or destination
/// or mid-line. A marker word (`WRD0001`) stands between tokens, so where each word
/// went can be asked of both sides.
enum SayFuzz {
    enum Item {
        case token(String)
        case word(Int)
    }

    static let tokens: [String] = [
        "<say>", "<say>", "<say>", "</say>", "</say>", "<sa", "<", "\n", "\n", "\n", "\n\n", " ", "  ", "    ", "\t", "\r\n",
        "```", "```", "````", "~~~", "``", "`", "`", "- ", "* ", "+ ", "1. ", "10) ", "> ", ">", "# ", "|", "| a |", "|---|",
        "---", "***", "**", "_", "[a](b)", "[x", "](y)", "<b>", "\\", "\u{E9}", "\u{1F600}", "\u{1F468}\u{200D}\u{1F469}",
    ]

    static let lines: [String] = [
        "text {W}", "{W}", "", "", "```", "```sql", "````", "~~~", "~~~~", "``", "   ```", "    ```", "- ```", "1. ```bash", "> ```", "  ```  ",
        "<say>{W}</say>", "<say>{W}", "{W}</say>", "<say>", "</say>", "<say></say>", "  <say>{W}</say>", "    <say>{W}</say>",
        "- <say>{W}</say>", "* <say>{W}", "1. <say>{W}</say>", "> <say>{W}</say>", "> - <say>{W}</say>", "-<say>{W}</say>",
        "# {W} <say>x</say>", "# <say>{W}</say>", "text <say>{W}</say>", "text <say>{W}", "<say>{W}</say> after", "<say>a</say> <say>{W}</say>",
        "| a | b |", "|---|---|", "| 1 | {W} |", "{W} | x", "---", "***", "- {W}", "1. {W}", "> {W}", "`code {W}`", "``unbalanced `{W}",
        "<say>Use the `foo {W}</say> then more.", "<say>a ``` b {W}</say>", "<say>```", "```</say>", "<say>{W}\n```\ncode\n```\n</say>",
        "<say>see [docs](a</say>b) {W}</say> after", "<say>see [docs](a</say> {W}", "<say>[x]({W}</say>)", "<say>https://x.y/</say>{W}",
        "<say><https://x.y/</say>{W}>", "<say>Close with `</say>` like {W}.</say> after", "<say>a `b` c </say>` {W}",
        "<say>``x `</say>` y`` {W}</say> z", "<say>[a {W}</say> b](c) d {W}", "<say>![alt {W}</say> x](u) y {W}",
        "<say>![alt](u</say>) {W}", "<say>[a [b {W}</say> c](d) e {W}", "<say>[a](</say>) {W}", "- <say>[a {W}</say> b](c) {W}",
        "> <say>![alt {W}</say> x](u) {W}", "[a {W}](b) c", "[a {W}</say> b](c) d", "![alt {W}](u</say>) d", "<say>[a</say>{W}",
        "<say>[{W}](http://x.y/</say>) {W}", "`<say>{W}</say>`", "``<say>{W}</say>``", "\\`<say>{W}</say>`", "<sa", "<say", "<say {W}>",
        "<SAY>{W}</SAY>", "<say >{W}</say >", "- <sa", "> <s", "   <", "1. <say",
        "caf\u{E9} {W} \u{1F44D}", "<say>\u{65E5}\u{672C} {W}</say> \u{1F600}", "- <say>\u{1F468}\u{200D}\u{1F469} {W}",
    ]

    static func soup(using random: inout SeededGenerator) -> [Item] {
        var items: [Item] = []
        var counter = 0
        for _ in 0..<Int.random(in: 1...24, using: &random) {
            if Int.random(in: 0..<10, using: &random) < 3 {
                counter += 1
                items.append(.word(counter))
            } else {
                items.append(.token(tokens[Int.random(in: 0..<tokens.count, using: &random)]))
            }
        }
        return items
    }

    static func lineReply(using random: inout SeededGenerator) -> [Item] {
        var items: [Item] = []
        var counter = 0
        let count = Int.random(in: 1...12, using: &random)
        for index in 0..<count {
            var rest = Substring(lines[Int.random(in: 0..<lines.count, using: &random)])
            while let at = rest.range(of: "{W}") {
                items.append(.token(String(rest[..<at.lowerBound])))
                counter += 1
                items.append(.word(counter))
                rest = rest[at.upperBound...]
            }
            items.append(.token(String(rest)))
            if index < count - 1 { items.append(.token(Bool.random(using: &random) ? "\n" : "\r\n")) }
        }
        return items
    }

    static func render(_ items: [Item]) -> (text: String, words: [String]) {
        var text = ""
        var words: [String] = []
        for item in items {
            switch item {
            case .token(let token):
                text += token
            case .word(let id):
                let word = "WRD" + String(1000 + id)
                words.append(word)
                text += " " + word + " "
            }
        }
        return (text, words)
    }

    /// The reference's reading of `text`: what it removes, and what it shows.
    static func reference(_ text: String) -> (removed: [Range<Int>], shown: String) {
        let bytes = Array(text.utf8)
        let removed = ReplySayReference.removedSpans(in: bytes)
        var kept: [UInt8] = []
        var cursor = 0
        for span in removed {
            kept += bytes[cursor..<span.lowerBound]
            cursor = span.upperBound
        }
        kept += bytes[cursor...]
        return (removed, String(decoding: kept, as: UTF8.self))
    }

    /// Where `ReplySay` reads `text` differently from what it must, as sentences.
    ///
    /// - While a reply arrives, it is the reference byte for byte, its removed spans
    ///   included.
    /// - Once it is complete, it is the reference less one thing: a span that is only
    ///   a `<`, `<s`, `<sa` or `<say` at the very end, which the reference held back
    ///   because it could not know the reply was over (natter#269).
    /// - Once it is complete, every marker word is where the speech filter put it:
    ///   one it narrates is hidden, one it speaks as prose or does not speak at all (a
    ///   fence, a table, markup) is shown.
    static func problems(_ items: [Item]) -> [String] {
        let (text, words) = render(items)
        var found: [String] = []
        let reference = reference(text)
        let streaming = ReplySay(text)
        if streaming.removedUTF8 != reference.removed || streaming.shown != reference.shown {
            found.append("arriving: removed \(streaming.removedUTF8) shown \(streaming.shown.debugDescription), "
                + "reference removed \(reference.removed) shown \(reference.shown.debugDescription)")
        }
        var finished = reference.removed
        if let last = finished.last, last.upperBound == text.utf8.count,
           ["<", "<s", "<sa", "<say"].contains(String(decoding: Array(text.utf8)[last], as: UTF8.self)) {
            finished.removeLast()
        }
        let complete = ReplySay(text, isComplete: true)
        if complete.removedUTF8 != finished {
            found.append("complete: removed \(complete.removedUTF8), expected \(finished)")
        }
        var filter = SpokenReplyFilter()
        let pieces = filter.feed(text) + filter.flush()
        var narrated = ""
        var prose = ""
        for piece in pieces {
            switch piece.source {
            case .say: narrated += piece.text + "\u{1}"
            case .prose: prose += piece.text + "\u{1}"
            }
        }
        for word in words {
            let visible = complete.shown.contains(word)
            if narrated.contains(word) && visible { found.append("\(word): narrated and shown") }
            if prose.contains(word) && !visible { found.append("\(word): spoken as prose and hidden") }
            if !narrated.contains(word) && !prose.contains(word) && !visible { found.append("\(word): not spoken and hidden") }
        }
        return found
    }

    /// The fewest items that still go wrong, for a failure message a person can read.
    static func shrink(_ items: [Item]) -> [Item] {
        var current = items
        var changed = true
        while changed {
            changed = false
            for index in current.indices.reversed() {
                var candidate = current
                candidate.remove(at: index)
                if !problems(candidate).isEmpty {
                    current = candidate
                    changed = true
                    break
                }
            }
        }
        return current
    }
}

/// `ReplySay` is derived from the speech filter since natter#269, so the bubble and
/// the voice read one grammar. These hold it to the reading it had before, written
/// independently (`ReplySayReference`), and to the filter's own pieces, over
/// seeded random replies. A failure names its seed and the smallest reply that
/// still fails, and fails the same way again.
struct ReplySayReferenceFuzzTests {
    @Test("over random replies the bubble's reading is its old one byte for byte while a reply arrives, differs only at a finished reply's last begun tag, and hides exactly what is narrated",
          arguments: Array(0..<8))
    func againstTheReference(seed: Int) {
        var random = SeededGenerator(seed: 2026_10_11 &+ UInt64(seed))
        var failures: [String] = []
        for round in 0..<1_500 {
            let items = round.isMultiple(of: 2) ? SayFuzz.soup(using: &random) : SayFuzz.lineReply(using: &random)
            guard !SayFuzz.problems(items).isEmpty else { continue }
            let small = SayFuzz.shrink(items)
            failures.append("\(SayFuzz.render(small).text.debugDescription): \(SayFuzz.problems(small).prefix(2))")
            if failures.count == 3 { break }
        }
        #expect(failures.isEmpty, Comment(rawValue: "seed \(seed): \(failures)"))
    }

    @Test("at every point of a random reply's arrival the bubble's reading is its old one, byte for byte", arguments: Array(0..<4))
    func everyPrefix(seed: Int) {
        var random = SeededGenerator(seed: 2026_10_12 &+ UInt64(seed))
        var failures: [String] = []
        for round in 0..<40 {
            let items = round.isMultiple(of: 2) ? SayFuzz.soup(using: &random) : SayFuzz.lineReply(using: &random)
            let scalars = Array(SayFuzz.render(items).text.unicodeScalars)
            for end in 0...scalars.count {
                let prefix = String(String.UnicodeScalarView(scalars[..<end]))
                let reference = SayFuzz.reference(prefix)
                let say = ReplySay(prefix)
                if say.removedUTF8 != reference.removed || say.shown != reference.shown {
                    failures.append(prefix.debugDescription)
                    break
                }
            }
            if failures.count == 3 { break }
        }
        #expect(failures.isEmpty, Comment(rawValue: "seed \(seed): \(failures)"))
    }
}

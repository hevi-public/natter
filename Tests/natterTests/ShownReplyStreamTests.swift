import NatterSpeech
import Testing
@testable import natter

/// What `natter chat` prints of a reply as it streams (natter#251): the reply as
/// the app's bubble shows it, `<say>…</say>` left out, and only ever added to,
/// since a terminal cannot take back what it printed.
struct ShownReplyStreamTests {
    /// Prose, a fence with a say after it, a say inside a paragraph, a say over
    /// several lines, a say in a list item, a say left open at the end. The words
    /// in the says occur nowhere else.
    private static let reply = """
        Here is the query.

        ```
        SELECT name FROM users;
        ```
        <say>ZEBRA this selects every name.</say>
        It reads the users table.
        <say>QUOKKA that is all of it.</say>
        Anything else?
        <say>
        MARMOT over two lines
        </say>
        - first point
        - <say>WOMBAT an aside.</say>
        Bye. Code like `<say>` stays.
        <say>NARWHAL never closed
        """
    private static let spokenWords = ["ZEBRA", "QUOKKA", "MARMOT", "WOMBAT", "NARWHAL"]

    /// Feeds the text one prefix at a time, as deltas arrive, and returns what
    /// was printed and whether the stream ever had to start again.
    private func stream(_ prefixes: [String]) -> (printed: String, restarted: Bool) {
        var stream = ShownReplyStream()
        var printed = ""
        var restarted = false
        for prefix in prefixes {
            switch stream.update(prefix) {
            case .append(let added): printed += added
            case .restart(let shown):
                restarted = true
                printed = shown
            }
        }
        return (printed, restarted)
    }

    private func everyScalarPrefix(of text: String) -> [String] {
        let scalars = Array(text.unicodeScalars)
        return (0...scalars.count).map { String(String.UnicodeScalarView(scalars[..<$0])) }
    }

    @Test("at every point of a reply's arrival, what is printed is what the bubble shows, and no spoken word or tag")
    func everyPrefix() {
        var stream = ShownReplyStream()
        var printed = ""
        for prefix in everyScalarPrefix(of: Self.reply) {
            guard case .append(let added) = stream.update(prefix) else {
                Issue.record("the stream started again after \(prefix.suffix(24).debugDescription)")
                return
            }
            printed += added
            #expect(printed == ReplySay(prefix).shown, "after \(prefix.suffix(24).debugDescription)")
            for word in Self.spokenWords {
                #expect(!printed.contains(word), "\(word) after \(prefix.suffix(24).debugDescription)")
            }
        }
        #expect(printed.contains("Code like `<say>` stays."), "a tag in the middle of a line is text, and printed")
        #expect(!printed.contains("<say>\n") && !printed.contains("</say>"))
    }

    @Test("a reply that streams in deltas of any size prints the same text as one that arrives whole")
    func anyDeltas() {
        var generator = SeededGenerator(seed: 2026_10_11)
        let scalars = Array(Self.reply.unicodeScalars)
        for _ in 0..<200 {
            var cuts: [Int] = []
            var end = 0
            while end < scalars.count {
                end = min(scalars.count, end + Int.random(in: 1...12, using: &generator))
                cuts.append(end)
            }
            let prefixes = cuts.map { String(String.UnicodeScalarView(scalars[..<$0])) }
            let (printed, restarted) = stream(prefixes)
            #expect(!restarted)
            #expect(printed == ReplySay(Self.reply).shown)
        }
    }

    @Test("over random text, what is shown of a longer text always starts with what was shown of a shorter one")
    func neverRestarts() {
        var generator = SeededGenerator(seed: 251)
        let tokens = [
            "<say>", "</say>", "<say", "<sa", "<s", "<", ">", "say", "\n", "\n\n", "\r\n", " ", "\t", "x", "é", "😀",
            "`", "```", "~~~", "- ", "1. ", "> ", "# ", "[a](b)", "*",
        ]
        for _ in 0..<500 {
            var text = ""
            for _ in 0..<Int.random(in: 1...30, using: &generator) {
                text += tokens.randomElement(using: &generator) ?? ""
            }
            let (printed, restarted) = stream(everyScalarPrefix(of: text))
            #expect(!restarted, "\(text.debugDescription)")
            #expect(printed == ReplySay(text).shown, "\(text.debugDescription)")
        }
    }

    @Test("a combining mark that arrives in a delta of its own is printed")
    func combiningMark() {
        var stream = ShownReplyStream()
        #expect(stream.update("cafe") == .append("cafe"))
        #expect(stream.update("cafe\u{301}") == .append("\u{301}"))
        #expect(stream.update("cafe\u{301}!") == .append("!"))
    }

    @Test("the start of a tag where a line starts is held back, and printed once it is not one")
    func heldBack() {
        var stream = ShownReplyStream()
        #expect(stream.update("Done.\n") == .append("Done.\n"))
        #expect(stream.update("Done.\n<s") == .append(""))
        #expect(stream.update("Done.\n<sa") == .append(""))
        #expect(stream.update("Done.\n<sax") == .append("<sax"))
    }

    @Test("a text read again unchanged prints nothing")
    func unchanged() {
        var stream = ShownReplyStream()
        #expect(stream.update("Hello") == .append("Hello"))
        #expect(stream.update("Hello") == .append(""))
    }

    @Test("a shown text that no longer starts with what was printed is printed again whole")
    func restart() {
        var stream = ShownReplyStream()
        #expect(stream.update("Hello there") == .append("Hello there"))
        #expect(stream.update("Goodbye") == .restart("Goodbye"))
        #expect(stream.update("Goodbye!") == .append("!"))
    }
}

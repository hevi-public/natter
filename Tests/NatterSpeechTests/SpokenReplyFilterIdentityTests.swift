import Foundation
import NatterSpeech
import Testing

/// What the reply path does with deltas, without the speaking: sentences are taken
/// out of the buffer as text arrives, and what is left is spoken at the block end.
/// `filtered: false` is the path before the filter existed.
enum ReplyPath {
    static func sentences(of deltas: [String], filtered: Bool) -> [String] {
        var filter = SpokenReplyFilter()
        var buffer = ""
        var spoken: [String] = []
        for delta in deltas {
            buffer += filtered ? FilterHarness.spoken(filter.feed(delta)) : delta
            spoken += SentenceChunker.extractSentences(from: &buffer)
        }
        if filtered {
            buffer += FilterHarness.spoken(filter.flush())
            spoken += SentenceChunker.extractSentences(from: &buffer)
        }
        let rest = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? spoken : spoken + [rest]
    }
}

/// The owner's requirement (ADR 0021 decision 1): for prose with no Markdown, what
/// is spoken is what is shown. The unit that owns it is the filter, so the claim is
/// tested on the filter's output, and again through the sentence chunker.
///
/// The corpus is not kept clear of `#`, `*` or `_`: a reply says "issue #135" and
/// "2 * 3" and `snake_case` without meaning Markdown, and the filter has to leave
/// them alone.
struct SpokenReplyFilterIdentityTests {
    static let replies: [String] = [
        "Sure. I'll take a look at that now. It should only take a moment.",
        "It is half past four. You have a meeting at five, so there's time for a coffee first.",
        "Here's what I found.\n\nThe build has four targets. The first one is the core library, and the second is the app.\n\nWant me to go through them one by one?",
        "Pi is about 3.14, and the speed of light is roughly 299,792 kilometres per second. Dr. Smith said 5 p.m. works, but e.g. Tuesday is better.",
        "It's fine \u{2014} really. She said, \"I don't mind,\" and left. (That was a surprise.) Isn't it?",
        "Nice work \u{1F44D} \u{2014} that's caf\u{E9}-quality. The \u{65E5}\u{672C}\u{8A9E} text is fine too. Family: \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} and a flag \u{1F1F3}\u{1F1F4}. Cafe\u{301} with a combining accent.",
        "I opened issue #135 for it. Support for C# is on the list, as is the #wishlist tag. It costs $5 & change.",
        "Call the function my_function_name with 2 * 3 as the argument, or use snake_case everywhere. Even a_b_c is fine here.",
        "Use array[0] or the (zero-based) index; a | b means either, and 5 < 6 > 4. It takes about ~5 minutes [citation needed].",
        "The http protocol is older than httpd, and www.example.com is a domain. Nothing to see at http: or https:/ either.",
        "First line.\r\nSecond line.\r\n",
        "  indented start\n\tand a tab\n   \nlast",
        "2026-10-09 was a Friday.\n3.5 million people.\n10 apples, 12 pears.\n-5 degrees outside.\n+1 for that.",
        "Which would you like: the quick fix or the proper one? Either way I'll run the tests first!",
        "",
        "\n",
        "ok",
    ]

    @Test("a reply with no Markdown in it is spoken exactly as written", arguments: SpokenReplyFilterIdentityTests.replies)
    func identity(reply: String) {
        expectSpoken(reply, reply)
    }

    @Test("such a reply makes the same sentences as the chunker alone did, however the deltas fall",
          arguments: SpokenReplyFilterIdentityTests.replies)
    func sameSentencesAsBefore(reply: String) {
        let before = ReplyPath.sentences(of: [reply], filtered: false)
        var cuts: [[Int]] = [[]]
        let count = reply.unicodeScalars.count
        cuts.append(Array(0..<count))
        var random = SeededGenerator(seed: stableSeed(of: reply))
        for _ in 0..<6 { cuts.append((0..<5).map { _ in Int.random(in: 0...max(0, count), using: &random) }) }
        for cut in cuts {
            let after = ReplyPath.sentences(of: FilterHarness.deltas(of: reply, cuts: cut), filtered: true)
            #expect(after == before, Comment(rawValue: "cut at \(cut.prefix(8))"))
        }
    }

    @Test("generated prose is spoken exactly as written, at any cut", arguments: Array(0..<40))
    func generatedProse(seed: Int) {
        var random = SeededGenerator(seed: UInt64(seed))
        let reply = PlainProse.reply(using: &random)
        expectSpoken(reply, reply)
    }

    @Test("known gap: the cleanForSpeech that runs after the filter still strips # from prose")
    func cleanForSpeechStillStripsHash() {
        // Not the filter's doing, and not changed here: `speak` runs `cleanForSpeech`
        // on every line, announcements and `present` steps included, so it cannot
        // be loosened for replies from this side (ADR 0021, consequences).
        let spoken = FilterHarness.spoken("I opened issue #135 for C# support.")
        #expect(spoken == "I opened issue #135 for C# support.")
        #expect(SentenceChunker.cleanForSpeech(spoken) == "I opened issue 135 for C support.")
    }
}

/// Plain replies from a seeded generator: lines of words, numbers and the
/// punctuation prose uses, with the characters that mean something in Markdown
/// placed only where they do not (`#` and `*` inside a line, between spaces; `_`
/// inside a word; brackets with a space after them).
enum PlainProse {
    static let words = [
        "the", "build", "passes", "now", "and", "it", "took", "about", "a", "minute", "Okay", "Right",
        "caf\u{E9}", "\u{65E5}\u{672C}\u{8A9E}", "don't", "it's", "well-known", "snake_case", "my_var_2",
        "3.14", "2026-10-09", "1st", "$5", "50%", "R&D", "http", "httpd", "C#", "issue", "#135", "2",
        "(aside)", "~5", "a/b", "e.g.", "\u{1F44D}", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}",
        "e\u{301}", "\"quoted\"", "x=y", "-5", "+1",
    ]
    /// Characters that are prose between spaces and something else beside a
    /// sentence's punctuation, so no ending follows them.
    static let symbols = ["*", "|", "<", ">", "[1]"]
    static let endings = [".", ".", ".", "!", "?", ":", ";", ","]
    /// A line starts with one of these: plain words that cannot be taken for a marker.
    static let openers = ["The", "Then", "Okay", "Sure", "Right", "Here", "So", "And", "But", "caf\u{E9}", "\u{65E5}\u{672C}\u{8A9E}"]

    static func line(using random: inout SeededGenerator) -> String {
        var line = openers[Int.random(in: 0..<openers.count, using: &random)]
        var lastWasSymbol = false
        for _ in 0..<Int.random(in: 0..<14, using: &random) {
            lastWasSymbol = Int.random(in: 0..<6, using: &random) == 0
            line += " " + (lastWasSymbol ? symbols[Int.random(in: 0..<symbols.count, using: &random)]
                                         : words[Int.random(in: 0..<words.count, using: &random)])
            if !lastWasSymbol, Int.random(in: 0..<7, using: &random) == 0 {
                line += endings[Int.random(in: 0..<endings.count, using: &random)]
            }
        }
        // A sentence does not end on a symbol standing alone.
        return line + (lastWasSymbol ? " done" : "") + endings[Int.random(in: 0..<endings.count, using: &random)]
    }

    static func reply(using random: inout SeededGenerator) -> String {
        var reply = ""
        for _ in 0..<Int.random(in: 1...6, using: &random) {
            reply += line(using: &random)
            reply += ["\n", "\n", "\n\n", "\r\n", " ", "  "][Int.random(in: 0..<6, using: &random)]
        }
        return reply
    }
}

import Foundation
import NatterSpeech
import Testing
@testable import NatterApp

/// `<say>…</say>` in an assistant reply is spoken and never shown (ADR 0021,
/// part B). What the bubble leaves out, and what it must not. A `<say>` is an
/// element where it opens a line (decision 3: block-level in v1), the way the
/// speech filter reads it; anywhere else it is text.
struct ReplySayStrippingTests {
    private func shown(_ reply: String) -> String { ReplySay(reply).shown }

    /// The text of each range the strip took out.
    private func removed(_ reply: String) -> [String] {
        ReplySay(reply).removed.map { String(reply.unicodeScalars[$0]) }
    }

    @Test("a say after a fenced block is left out, and the block and the prose around it stay")
    func afterAFence() {
        let reply = "Here is the query.\n\n```\nSELECT 1;\n```\n<say>This selects the number one.</say>\n\nAnything else?"
        #expect(shown(reply) == "Here is the query.\n\n```\nSELECT 1;\n```\n\n\nAnything else?")
        #expect(removed(reply) == ["<say>This selects the number one.</say>"])
    }

    @Test("a say on a line of its own in the middle of a paragraph is left out, and the lines around it stay")
    func insideAParagraph() {
        let reply = "The query reads the users table.\n<say>It lists everyone who joined this week.</say>\nThen it sorts them."
        #expect(shown(reply) == "The query reads the users table.\n\nThen it sorts them.")
        #expect(removed(reply) == ["<say>It lists everyone who joined this week.</say>"])
    }

    @Test("a say that is not the first thing on its line is text, as the speech filter reads it", arguments: [
        "The query <say>which is long</say> returns users.", "a<say>x</say>", "text <say>x", "Done. <say>", "# Heading <say>x</say>",
        "-<say>x</say>", "1.<say>x</say>", "12345678901. <say>x</say>", "--- <say>x</say>", "**bold** <say>x</say>",
        "| a | <say>x</say> |", "`<say>x</say>` is the tag", "Use `<say>text</say>` to speak.", "Use ``<say>a`b</say>`` here.",
    ])
    func midLineIsText(reply: String) {
        #expect(shown(reply) == reply, "\(reply.debugDescription)")
        #expect(removed(reply).isEmpty, "\(reply.debugDescription)")
    }

    @Test("a second say on the line a say closed on is text too, and so is the closing tag it brings")
    func secondOnTheLine() {
        #expect(shown("<say>a</say> <say>b</say>") == " <say>b</say>")
        #expect(shown("<say>a\nb</say> <say>c</say>") == " <say>c</say>")
    }

    @Test("a say is left out behind an indent and any quote or list markers", arguments: [
        ("- <say>x</say>", "- "), ("> <say>x</say>", "> "), ("1. <say>x</say>", "1. "), ("10) <say>x</say>", "10) "),
        ("   * <say>x</say>", "   * "), ("+ <say>x</say>", "+ "), ("- - <say>x</say>", "- - "), ("> - <say>x</say>", "> - "),
        (">>> <say>x</say>", ">>> "), ("\t <say>x</say>", "\t "), ("    <say>x</say>", "    "), ("-\t<say>x</say>", "-\t"),
    ])
    func behindMarkers(reply: String, shown shownText: String) {
        #expect(shown(reply) == shownText, "\(reply.debugDescription)")
        #expect(removed(reply) == ["<say>x</say>"], "\(reply.debugDescription)")
    }

    @Test("every say that opens a line is left out, however many there are")
    func several() {
        #expect(shown("A\n<say>one</say>\nB\n<say>two</say>\nC") == "A\n\nB\n\nC")
        #expect(removed("A\n<say>one</say>\nB\n<say>two</say>\nC") == ["<say>one</say>", "<say>two</say>"])
    }

    @Test("an empty say is left out too")
    func empty() {
        #expect(shown("A\n<say></say>\nB") == "A\n\nB")
        #expect(shown("<say></say>") == "")
    }

    @Test("what follows the closing tag on its line stays, the blank after the tag with it")
    func afterTheClosingTag() {
        #expect(shown("<say>x</say> More prose.") == " More prose.")
        #expect(shown("- <say>x</say> more") == "-  more")
    }

    @Test("a reply that is only a say has nothing to show, and no bubble")
    func onlyASay() {
        for reply in ["<say>All done.</say>", "\n<say>All done.</say>\n", "<say>All done", "<sa", "<"] {
            #expect(ReplyMarkdown.blocks(for: reply).isEmpty, "\(reply.debugDescription)")
            #expect(ReplyMarkdown.segments(for: reply).isEmpty, "\(reply.debugDescription)")
        }
    }

    @Test("everything inside a say goes with it, markup and blank lines included, up to the first closing tag")
    func insideASay() {
        #expect(shown("<say>one\n\n```\nnot a fence\n```\n*bold* `code`</say>after") == "after")
        #expect(shown("<say>a <say>b</say> c</say>") == " c</say>", "a say inside a say does not nest")
    }

    @Test("a tag is exactly <say> and </say>: any other spelling is text", arguments: [
        "<SAY>x</SAY>", "<Say>x</Say>", "<say >x</say >", "<say/>x", "<say id=\"1\">x</say>", "< say>x</ say>",
        "<saying>x</saying>", "<sayings> and <says>", "text </say> more", "x </say>", "</say>",
    ])
    func otherSpellings(reply: String) {
        // A stray closing tag is text as well: it opens nothing.
        #expect(shown(reply) == reply, "\(reply.debugDescription)")
        #expect(removed(reply).isEmpty, "\(reply.debugDescription)")
    }

    @Test("text with no say in it comes back as it was, angle brackets and all", arguments: [
        "", " ", "plain words", "a < b and c > d", "x<y", "Array<String> and Dictionary<String, Int>", "5 <= 6",
        "<a href=\"x\">link</a>", "<div>hi</div>", "<!-- note -->", "<b>bold</b> <i>it</i>", "e<sup>2</sup>",
    ])
    func noSay(reply: String) {
        #expect(shown(reply) == reply, "\(reply.debugDescription)")
        #expect(removed(reply).isEmpty, "\(reply.debugDescription)")
    }

    @Test("a Windows line ending ends a line: a say after one opens its line, and a fence behind one is read as anywhere")
    func carriageReturns() {
        #expect(shown("text\r\n<say>x</say>\r\nmore") == "text\r\n\r\nmore")
        let reply = "```\r\n<say>code</say>\r\n```\r\n<say>spoken</say>\r\nafter"
        #expect(shown(reply) == "```\r\n<say>code</say>\r\n```\r\n\r\nafter")
    }
}

/// A say written as code is code.
struct ReplySayCodeTests {
    private func shown(_ reply: String) -> String { ReplySay(reply).shown }

    @Test("a say inside a fenced block is code and stays, whichever fence opens it", arguments: [
        ("```", "```"), ("~~~", "~~~"), ("````", "````"), ("```swift", "```"), ("   ```", "   ```"), ("~~~~ x", "~~~~~"),
        ("   ```", "   ````"),
    ])
    func insideAFence(opening: String, closing: String) {
        let reply = "before\n\(opening)\n\n<say>literal</say>\n\(closing)\nafter"
        #expect(shown(reply) == reply, "\(opening.debugDescription)")
    }

    @Test("a fence a list item or a quote holds protects what it holds, and the say after it is a say again")
    func fencesBehindMarkers() {
        let item = "1. ```bash\n   <say>literal</say>\n   ```\n<say>spoken</say>"
        #expect(shown(item) == "1. ```bash\n   <say>literal</say>\n   ```\n")
        let quoted = "> ```\n> <say>literal</say>\n> ```\n<say>spoken</say>"
        #expect(shown(quoted) == "> ```\n> <say>literal</say>\n> ```\n")
    }

    @Test("a fence is closed only by its own mark, at least as long, with nothing after it")
    func whatClosesAFence() {
        for reply in [
            "````\n<say>a</say>\n```\n<say>b</say>\n````",
            "```\n<say>a</say>\n~~~\n<say>b</say>\n```",
            "```\n<say>a</say>\n``` text\n<say>b</say>\n```",
            "```\n<say>a</say>\n``\n<say>b</say>\n```",
        ] {
            #expect(shown(reply) == reply, "\(reply.debugDescription)")
        }
    }

    @Test("a fence that is never closed runs to the end of the reply")
    func unclosedFence() {
        let reply = "intro\n```\ncode\n<say>literal</say>\nmore code\n<sa"
        #expect(shown(reply) == reply)
    }

    @Test("a say after the fence has closed is a say again")
    func afterTheFenceCloses() {
        #expect(shown("```\n<say>code</say>\n```\n<say>spoken</say>") == "```\n<say>code</say>\n```\n")
        #expect(shown("~~~\n<say>code</say>\n~~~ \n<say>spoken</say>") == "~~~\n<say>code</say>\n~~~ \n", "trailing blanks do not stop a fence closing")
    }

    @Test("a fence inside a list item protects what it holds, and the say after the list is still a say")
    func fenceInAListItem() {
        let reply = "1. Run it:\n\n   ```bash\n\n   <say>literal</say>\n   ```\n\n<say>spoken</say>"
        #expect(shown(reply) == "1. Run it:\n\n   ```bash\n\n   <say>literal</say>\n   ```\n\n")
    }

    @Test("a fence marker that does not start its line's content is no fence, so the say below it is a say")
    func notAFence() {
        #expect(shown("text ```\n<say>spoken</say>") == "text ```\n")
        #expect(shown("<say>x</say>```\n<say>spoken</say>\n````") == "```\n\n````", "the second line opens a fence, the first does not")
        #expect(shown("# ```\n<say>spoken</say>") == "# ```\n")
        #expect(shown("``\n<say>spoken</say>") == "``\n", "two are no fence")
        #expect(shown("~~\n<say>spoken</say>") == "~~\n", "two are no fence")
    }

    @Test("a line of three backticks with more on it is a code span, not a fence, so the say below it is a say")
    func tripleBacktickSpan() {
        #expect(shown("```ls``` lists files.\n<say>spoken</say>") == "```ls``` lists files.\n")
    }

    @Test("a code span is read within its line, as the speech filter reads it: a say that opens a line is a say")
    func spansAreOneLine() {
        #expect(shown("Use `foo\n<say>x</say>` here") == "Use `foo\n` here")
    }
}

/// A `</say>` inside a link's or an image's label or destination (part A's final
/// commit, 9befddc, 2026-10-10). While it narrates, the speech filter ends the
/// narration at the tag there too, and the link the tag cuts is no link: what is
/// before the tag is narration as written, what is after it is prose as written. The
/// strip never read links, so it has always ended the say at the first tag wherever it
/// stands; these say what the bubble then shows, and that none of it is a link. The
/// filter's differential fuzz cannot see this, because the text a cut link loses is
/// brackets and a destination, which carry no marker word.
struct ReplySayLinkTests {
    @Test("a closing tag inside a link's or an image's label or destination ends the say; what follows it is shown as written, and the link it cuts is no link", arguments: [
        ("<say>[a </say> b](c) d", " b](c) d", "b](c) d"),
        ("<say>![alt </say> x](u) y", " x](u) y", "x](u) y"),
        ("<say>[x]( word </say>)", ")", ")"),
        ("<say>![alt](u </say>)", ")", ")"),
        ("<say>[a [b](c) </say> d](e)", " d](e)", "d](e)"),
        ("<say>see [docs](a</say>b) word</say> after", "b) word</say> after", "b) word</say> after"),
    ])
    func aCutLinkIsText(reply: String, stripped: String, bubble: String) {
        #expect(ReplySay(reply).shown == stripped, "\(reply.debugDescription)")
        #expect(ReplyReading.shown(reply) == bubble, "\(reply.debugDescription)")
        #expect(ReplyReading.links(reply).isEmpty, "\(reply.debugDescription)")
    }

    @Test("a say is left out whole when its link closes before the tag, or the tag in it is not </say>")
    func aLinkInsideASay() {
        #expect(ReplySay("<say>see [docs](http://x.y) now</say> after\n").shown == " after\n")
        #expect(ReplySay("<say>[x](a</sa>b) c</say>").shown == "")
        #expect(ReplySay("<say>[a<b](c) d</say>").shown == "")
    }

    @Test("with no say open, a closing tag in a link or an image is text there, and the strip leaves the reply as it was")
    func noSayOpen() {
        for reply in ["[a](b</say>c) d\n", "![alt](u</say>) d\n", "[a </say> b](c)"] {
            #expect(ReplySay(reply).shown == reply, "\(reply.debugDescription)")
            #expect(ReplySay(reply).removed.isEmpty, "\(reply.debugDescription)")
        }
    }
}

/// A reply arrives token by token. Whatever prefix of it is on screen, the
/// start of a say is not, and nothing else is missing.
struct ReplySayStreamingTests {
    private enum Part {
        case shown(String)
        /// A whole element, its tags included.
        case spoken(String)
    }

    /// Prose, a fence, a say after it, a say between two lines of a paragraph, a
    /// second fence, a say over several lines, a say in a list item and in a quote,
    /// and a say that ends inside a link's label (part A's 9befddc: the tag cuts the
    /// link, and the rest of it is shown as written). The words in the says occur
    /// nowhere else.
    private static let parts: [Part] = [
        .shown("Here is the query.\n\n```\nSELECT name FROM users WHERE joined > lastweek;\n```\n"),
        .spoken("<say>ZEBRA this selects every user who joined this week.</say>"),
        .shown("\n\nIt reads from `users` and sorts by date.\n"),
        .spoken("<say>QUOKKA that is the whole story.</say>"),
        .shown("\nAnything else?\n\n```\necho done\n```\n\n"),
        .spoken("<say>\nMulti-line\nMARMOT narration\n</say>"),
        .shown("\n- first point\n- "),
        .spoken("<say>WOMBAT a bulleted aside.</say>"),
        .shown("\n> a quote\n> "),
        .spoken("<say>NARWHAL quoted narration</say>"),
        .shown("\n"),
        .spoken("<say>LLAMA the notes [here </say>"),
        .shown(" and the rest](there)\n\nBye."),
    ]

    private static let reply = parts.map { part -> String in
        switch part {
        case .shown(let text), .spoken(let text): text
        }
    }.joined()

    private static let spokenWords = ["ZEBRA", "QUOKKA", "MARMOT", "WOMBAT", "NARWHAL", "LLAMA"]

    private func letters(_ text: String) -> String { text.filter(\.isLetter) }

    /// The letters of the first `count` scalars of the reply that are not in a say.
    private func expectedLetters(upTo count: Int) -> String {
        var remaining = count
        var kept = ""
        for part in Self.parts {
            switch part {
            case .shown(let text):
                let taken = text.unicodeScalars.prefix(remaining)
                kept += letters(String(String.UnicodeScalarView(taken)))
                remaining -= taken.count
            case .spoken(let text):
                remaining -= min(remaining, text.unicodeScalars.count)
            }
        }
        return kept
    }

    @Test("at every point of a reply's arrival the strip shows every letter written outside a say, and no tag")
    func everyPrefix() {
        let scalars = Array(Self.reply.unicodeScalars)
        let final = letters(ReplySay(Self.reply).shown)
        for end in 0...scalars.count {
            let prefix = String(String.UnicodeScalarView(scalars[..<end]))
            let shown = ReplySay(prefix).shown
            #expect(letters(shown) == expectedLetters(upTo: end), "after \(prefix.suffix(24).debugDescription)")
            #expect(final.hasPrefix(letters(shown)), "what is shown only grows: after \(prefix.suffix(24).debugDescription)")
            #expect(!shown.contains("<"), "no tag, whole or begun, after \(prefix.suffix(24).debugDescription)")
        }
    }

    @Test("at every point of a reply's arrival the bubble shows no word that was spoken, and every letter that was not")
    func everyPrefixInTheBubble() {
        let scalars = Array(Self.reply.unicodeScalars)
        let finalLetters = letters(ReplyReading.shown(Self.reply))
        for end in 0...scalars.count {
            let prefix = String(String.UnicodeScalarView(scalars[..<end]))
            let bubble = ReplyReading.shown(prefix)
            for word in Self.spokenWords {
                #expect(!bubble.contains(word), "\(word) after \(prefix.suffix(24).debugDescription)")
            }
            #expect(!bubble.contains("<"), "after \(prefix.suffix(24).debugDescription)")
            #expect(!bubble.contains("say"), "after \(prefix.suffix(24).debugDescription)")
            #expect(letters(bubble) == expectedLetters(upTo: end), "after \(prefix.suffix(24).debugDescription)")
            #expect(finalLetters.hasPrefix(letters(bubble)), "after \(prefix.suffix(24).debugDescription)")
        }
    }

    @Test("a say written in a fence is on screen from the first token, as code")
    func fencedSayEveryPrefix() {
        let reply = "Look:\n```\n<say>literal</say>\n```\nDone."
        let scalars = Array(reply.unicodeScalars)
        for end in 0...scalars.count {
            let prefix = String(String.UnicodeScalarView(scalars[..<end]))
            #expect(ReplySay(prefix).shown == prefix, "after \(prefix.suffix(24).debugDescription)")
        }
    }

    @Test("a say that is not closed yet hides the rest of the reply", arguments: [
        ("Here it is.\n<say>This sel", "Here it is.\n"),
        ("<say>", ""),
        ("Intro\n\n<say>First part.\n\nSecond part, still the say", "Intro\n\n"),
        ("A\n<say>one</say>\nB\n<say>two", "A\n\nB\n"),
        ("- <say>one", "- "),
        // Not where a line's content starts: the tag is text, and is shown.
        ("Here it is. <say>", "Here it is. <say>"),
    ])
    func unclosed(reply: String, shown: String) {
        #expect(ReplySay(reply).shown == shown, "\(reply.debugDescription)")
    }

    @Test("the start of a tag where a line's content starts is held back, whole or in part", arguments: ["<", "<s", "<sa", "<say"])
    func heldBack(start: String) {
        #expect(ReplySay("Done.\n\(start)").shown == "Done.\n")
        #expect(ReplySay(start).shown == "")
        #expect(ReplySay("A\n<say>x</say>\nB\n\(start)").shown == "A\n\nB\n")
        #expect(ReplySay("- \(start)").shown == "- ")
        #expect(ReplySay("> \(start)").shown == "> ")
    }

    @Test("the start of a tag anywhere else is shown at once: it cannot open a say", arguments: ["<", "<s", "<sa", "<say"])
    func notHeldBack(start: String) {
        #expect(ReplySay("Done. \(start)").shown == "Done. \(start)")
        #expect(ReplySay("# \(start)").shown == "# \(start)")
        #expect(ReplySay("x\(start)").shown == "x\(start)")
    }

    @Test("what turns out not to be a tag is shown as soon as it is known", arguments: [
        "<sax", "<s ", "<sa y", "<say ", "<a", "< ", "<sai",
    ])
    func released(reply: String) {
        #expect(ReplySay("Done.\n\(reply)").shown == "Done.\n\(reply)", "\(reply.debugDescription)")
        #expect(ReplySay("<say>x</say>\n<sai").shown == "\n<sai", "a say before it changes nothing")
    }

    @Test("the end of a say arriving shows what follows it, and not before", arguments: [
        ("<say>abc", ""), ("<say>abc<", ""), ("<say>abc</", ""), ("<say>abc</sa", ""), ("<say>abc</say", ""),
        ("<say>abc</say>", ""), ("<say>abc</say>d", "d"),
    ])
    func closing(reply: String, shown: String) {
        #expect(ReplySay(reply).shown == shown, "\(reply.debugDescription)")
    }
}

/// Replies built from words and well-formed says, so that what the bubble should show is known
/// from how the reply was built, not from how the strip reads it.
struct ReplySayGeneratedTests {
    private static let words = ["alpha", "beta", "gamma", "x1", "é", "日本", "😀"]
    private static let gaps = [" ", "  ", "\n", "\n\n", "\r\n", "\t", ", "]
    /// What a say may hold: anything but its own closing tag.
    private static let spoken = [
        "spoken words", "two\nlines", "a\n\nparagraph", "*em* and `code`", "```\nnot code\n```", "# head", "- item", "<b>bold</b>",
        "a < b", "&amp;", "",
    ]
    /// What a say that does not open its line holds: it is shown, and it must not close early.
    private static let decoys = ["x", "two words", "<b>b</b>", "a < b"]

    @Test("a reply of words and says shows exactly its words, at every point of its arrival, wherever the says stand")
    func wordsAndSays() {
        var generator = SeededGenerator(seed: 2026_10_09)
        for count in 0..<400 {
            var reply = String.UnicodeScalarView()
            var visibleAt: [Bool] = []  // for each scalar of the reply: is it outside every element?
            func add(_ text: String, visible: Bool) {
                for scalar in text.unicodeScalars {
                    reply.append(scalar)
                    visibleAt.append(visible)
                }
            }
            for _ in 0..<Int.random(in: 1...10, using: &generator) {
                switch Int.random(in: 0..<5, using: &generator) {
                case 0: add(Self.words.randomElement(using: &generator) ?? "", visible: true)
                case 1: add(Self.gaps.randomElement(using: &generator) ?? "", visible: true)
                case 2:
                    // Text, then a tag pair that does not open the line: all of it is shown.
                    add(Self.words.randomElement(using: &generator) ?? "", visible: true)
                    add("<say>" + (Self.decoys.randomElement(using: &generator) ?? "") + "</say>", visible: true)
                default:
                    // An element opens a line, so a line feed comes first unless one just did.
                    if !visibleAt.isEmpty, reply.last != "\n" { add("\n", visible: true) }
                    add("<say>" + (Self.spoken.randomElement(using: &generator) ?? "") + "</say>", visible: false)
                }
            }
            let scalars = Array(reply)
            // Every point of arrival for the first replies, the whole of the rest.
            for end in count < 60 ? Array(0...scalars.count) : [scalars.count] {
                let prefix = String(String.UnicodeScalarView(scalars[..<end]))
                let expected = String(String.UnicodeScalarView(zip(scalars[..<end], visibleAt[..<end]).compactMap { $1 ? $0 : nil }))
                let shown = ReplySay(prefix).shown
                #expect(shown.filter { !$0.isWhitespace } == expected.filter { !$0.isWhitespace },
                        "after \(prefix.suffix(30).debugDescription) of \(String(reply).debugDescription)")
            }
        }
    }
}

/// The ranges the strip reports, and what it must be true of any text.
struct ReplySayRangeTests {
    @Test("what is shown is the text without the ranges removed, which are in order and apart")
    func rangesAgreeWithShown() {
        let replies = [
            "Here is the query.\n\n```\nSELECT 1;\n```\n<say>This selects one.</say>\n\nDone <say>x</say> <say>y</say> really.\n<sa",
            "<say>unclosed",
            "`code <say>stays</say>` and\n<say>goes</say>",
        ]
        for reply in replies {
            let say = ReplySay(reply)
            var rest = reply.unicodeScalars
            for range in say.removed.reversed() { rest.removeSubrange(range) }
            #expect(String(rest) == say.shown, "\(reply.debugDescription)")
            for (earlier, later) in zip(say.removed, say.removed.dropFirst()) {
                #expect(earlier.upperBound <= later.lowerBound, "ranges overlap in \(reply.debugDescription)")
            }
        }
    }

    @Test("any text at all is read, only ever by leaving scalars out, and text without an angle bracket is left alone")
    func anyText() {
        var generator = SeededGenerator(seed: 2026_10_09)
        let tokens = [
            "<say>", "</say>", "<say", "<sa", "<", ">", "say", "s", "a", "y", "`", "``", "```", "~~~", "~", "\\", "\n", "\n\n", "\r\n",
            " ", "   ", "\t", "x", "é", "日本", "😀", "<b>", "</b>", "- ", "1. ", "> ", "# ", "[a](b)", "*", "_",
        ]
        for _ in 0..<3000 {
            var reply = ""
            for _ in 0..<Int.random(in: 1...40, using: &generator) {
                reply += tokens.randomElement(using: &generator) ?? ""
            }
            let say = ReplySay(reply)
            #expect(Self.isSubsequence(say.shown.unicodeScalars, of: reply.unicodeScalars), "\(reply.debugDescription)")
            #expect(ReplySay(reply) == say, "the same text is read the same way")
            if !reply.contains("<") { #expect(say.shown == reply, "\(reply.debugDescription)") }
            var rest = reply.unicodeScalars
            for range in say.removed.reversed() { rest.removeSubrange(range) }
            #expect(String(rest) == say.shown, "\(reply.debugDescription)")
        }
    }

    private static func isSubsequence(_ small: String.UnicodeScalarView, of big: String.UnicodeScalarView) -> Bool {
        var wanted = small.makeIterator()
        var next = wanted.next()
        for scalar in big where scalar == next { next = wanted.next() }
        return next == nil
    }
}

/// How the bubble's reading of a reply uses it (`ReplyMarkdown`).
struct ReplySayBubbleTests {
    @Test("the bubble reads the reply without its says, so it reads what the reply would be if they were never written")
    func readsWhatIsShown() {
        let pairs = [
            ("A\n<say>x</say>\nB", "A\n\nB"),
            ("# Title\n\nbody\n\n<say>spoken</say>\n\n- a\n- b", "# Title\n\nbody\n\n\n\n- a\n- b"),
            ("```\ncode\n```\n<say>Now what it does.</say>", "```\ncode\n```\n"),
            // The line that looks like a link definition is the say's, so the reply has none.
            ("Intro **bold**\n<say>\n[1]: spoken\n</say>\nOutro", "Intro **bold**\n\nOutro"),
        ]
        for (with, without) in pairs {
            #expect(ReplyMarkdown.blocks(for: with) == ReplyMarkdown.blocks(for: without), "\(with.debugDescription)")
            #expect(ReplyMarkdown.segments(for: with) == ReplyMarkdown.segments(for: without), "\(with.debugDescription)")
        }
    }

    @Test("a say in the middle of a line is shown as written: it is no say")
    func midLineIsShown() {
        #expect(ReplyReading.shown("The query <say>which is long</say> returns users.") == "The query <say>which is long</say> returns users.")
    }

    @Test("the fallbacks read the shown text too: a say never comes back through them", arguments: [
        // A link reference definition shows the reply as written.
        ("See the docs.\n\n[1]: https://docs.example.com\n<say>HIDDEN words</say>\nAfter.", "After."),
        // A lone fence and a run of '>' parse to nothing.
        ("<say>HIDDEN words</say>```", "```"),
        (String(repeating: ">", count: 50) + " <say>HIDDEN words</say>", ">>>>>"),
        ("<say>HIDDEN words</say>\n>>>>>>>>>>", ">>>>>"),
        // A reply that holds every stand-in for an underscore is shown as written (`ReplyUnderscores`).
        ("Qz9UnDrScR7 Kx4NdRsCrE2 Wv8UsCoRnD5 Hy2SkRnDcT6 snake_case\n<say>HIDDEN words</say>", "snake_case"),
    ])
    func fallbacksDoNotLeak(reply: String, stillShown: String) {
        let bubble = ReplyReading.shown(reply)
        #expect(!bubble.contains("HIDDEN"), "\(reply.debugDescription)")
        #expect(bubble.contains(stillShown), "what is left is shown: \(reply.debugDescription)")
    }

    @Test("a say in a code box is shown there, verbatim")
    func codeBox() {
        let segments = ReplyMarkdown.segments(for: "```\nuse <say>like this</say>\n```\n<say>spoken</say>")
        #expect(segments == [.code("use <say>like this</say>")])
    }
}

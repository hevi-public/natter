import NatterSpeech
import Testing

/// How much the filter holds back, and for how long. What it holds is what
/// `SentenceChunker` and the TTS pipeline are kept waiting for, so a hold that
/// outlasts its reason is a delay in the voice (and in the replay goldens' `play
/// start` stamps), not just a style point.
struct SpokenReplyFilterHoldBackTests {
    private func spoken(_ deltas: [String]) -> [String] {
        var filter = SpokenReplyFilter()
        return deltas.map { FilterHarness.spoken(filter.feed($0)) }
    }

    @Test("prose is spoken as it arrives, with nothing held back")
    func proseIsNotHeld() {
        #expect(spoken(["Hello", " there", ". How", " are you?"]) == ["Hello", " there", ". How", " are you?"])
    }

    @Test("a newline is never held, so a sentence ends when its line does")
    func newlineIsNotHeld() {
        #expect(spoken(["Sentence.\n", "Next."]) == ["Sentence.\n", "Next."])
        #expect(spoken(["Sentence.", "\n"]) == ["Sentence.", "\n"])
    }

    @Test("only the start of the next line is held, and only until its first character")
    func lineStartHold() {
        #expect(spoken(["A.\n   ", "text"]) == ["A.\n", "   text"])
        #expect(spoken(["A.\n1", "00 users"]) == ["A.\n", "100 users"])
        #expect(spoken(["A.\n-", "5 degrees"]) == ["A.\n", "-5 degrees"])
    }

    @Test("a URL is held until it ends, then spoken as its host")
    func urlHold() {
        #expect(spoken(["see https://example.com/long/pa", "th more"]) == ["see ", "example.com more"])
    }

    @Test("a bracket is held until its link is known, and at the latest until its line ends")
    func bracketHold() {
        #expect(spoken(["a [the doc", "s](http://x.y) b"]) == ["a ", "the docs b"])
        #expect(spoken(["a [1", "] b"]) == ["a ", "[1] b"])
    }

    @Test("emphasis and backticks wait only for the character after them")
    func markHold() {
        #expect(spoken(["so **", "bold** x"]) == ["so ", "bold x"])
        #expect(spoken(["use `", "code` now"]) == ["use ", "code now"])
    }

    @Test("a < is held only until it is clear it opens nothing")
    func angleHold() {
        #expect(spoken(["a <", " b"]) == ["a ", "< b"])
        #expect(spoken(["a <ht", "tp and"]) == ["a ", "<http and"])
    }

    @Test("a ! waits for the character after it, and an image for its link")
    func bangHold() {
        // The chunker ends a sentence at whitespace after the mark, so the wait costs nothing.
        #expect(spoken(["Great!", " Next."]) == ["Great", "! Next."])
        #expect(spoken(["![a", "](u) x"]) == ["", "a x"])
        #expect(spoken(["wow!", "[note] x"]) == ["wow", "![note] x"])
    }

    @Test("a </say> cut in two inside a code span is still the end of the narration")
    func sayEndInSpanIsHeld() {
        #expect(spoken(["<say>`x</s", "ay> y"]) == ["x", "\n y"])
    }

    @Test("a </say> cut in two inside a link is still the end of the narration, and the link is released as written")
    func sayEndInLinkIsHeld() {
        #expect(spoken(["<say>[x](a</s", "ay>b)"]) == ["", "[x](a\nb)"])
        #expect(spoken(["<say>see [docs](a", "</say>b) word"]) == ["see ", "[docs](a\nb) word"])
        #expect(spoken(["<say>see [docs](a</say", ">b) word"]) == ["see ", "[docs](a\nb) word"])
    }

    @Test("a code span is spoken as it arrives")
    func codeSpanIsNotHeld() {
        #expect(spoken(["a `co", "de more", " and more\n"]) == ["a co", "de more", " and more\n"])
    }

    @Test("narration is spoken as it arrives, not at its closing tag")
    func sayIsNotHeld() {
        #expect(spoken(["<say>This selects", " every user.", "</say>"]) == ["This selects", " every user.", "\n"])
    }

    @Test("a fence opener is held to the end of its line, a table header to the line after it")
    func blockHold() {
        #expect(spoken(["```sq", "l\nSELECT 1;\n```\nDone"]) == ["", "Done"])
        #expect(spoken(["| a | b |\n", "|---|---|\n", "| 1 | 2 |\nAfter"]) == ["", "", "After"])
        #expect(spoken(["| not a table\n", "so prose\n"]) == ["", "| not a table\nso prose\n"])
    }

    @Test("feeding nothing speaks nothing")
    func emptyDelta() {
        var filter = SpokenReplyFilter()
        #expect(filter.feed("").isEmpty)
        #expect(filter.flush().isEmpty)
    }

    @Test("an unclosed bracket, backtick or URL on one line does not reach into the next")
    func holdsEndWithTheLine() {
        expectSpoken("a [b and c\nnext **line**\n", "a [b and c\nnext line\n")
        expectSpoken("a `b and c\nnext **line**\n", "a b and c\nnext line\n")
        expectSpoken("a <say and c\nnext\n", "a <say and c\nnext\n")
    }
}

/// ADR 0021 decision 6, and the reset at either end of a block.
struct SpokenReplyFilterBlockEndTests {
    @Test("a fence still open at the end of the block speaks nothing, and the next block starts clean")
    func unclosedFenceAtBlockEnd() {
        var filter = SpokenReplyFilter()
        #expect(filter.feed("Before.\n```\ncode").map(\.text).joined() == "Before.\n")
        #expect(filter.flush().isEmpty)
        let next = filter.feed("Plain.") + filter.flush()
        #expect(next.map(\.text).joined() == "Plain.")
        #expect(next.first?.rawRange == 0..<6, "offsets start again at the next block")
    }

    @Test("a <say> still open at the end of the block is spoken, and is not open in the next")
    func unclosedSayAtBlockEnd() {
        var filter = SpokenReplyFilter()
        let narration = filter.feed("<say>The explanation") + filter.flush()
        #expect(narration.map(\.text).joined() == "The explanation")
        #expect(narration.allSatisfy { $0.source == .say(narrates: nil) })
        let next = filter.feed("Prose.") + filter.flush()
        #expect(next.map(\.source) == [.prose])
    }

    /// Each of these is still undecided when the block is open. At its end nothing
    /// more is coming, so the end of the text counts as the end of the line: a
    /// reply must not lose its last words to a hold-back that was never settled.
    @Test("what is held back at the end of the block is decided by it", arguments: [
        ("| a | b |", "| a | b |"),
        ("see [a](b", "see [a](b"),
        ("see https://example.com", "see example.com"),
        ("tail **", "tail **"),
        ("tail `", "tail "),
        ("<say", "<say"),
        ("3", "3"),
        ("-", ""),
        ("  ", "  "),
        ("# ", ""),
        ("> ", ""),
        ("1.", ""),
        ("<", "<"),
        ("wow!", "wow!"),
        ("!", "!"),
    ])
    func heldTextIsDecidedAtBlockEnd(tail: String, spoken: String) {
        var filter = SpokenReplyFilter()
        #expect(FilterHarness.spoken(filter.feed(tail)) != tail, "something is held while the block is open")
        expectSpoken(tail, spoken)
    }

    @Test("flushing twice, or flushing nothing, is harmless")
    func flushTwice() {
        var filter = SpokenReplyFilter()
        _ = filter.feed("Hello.")
        #expect(FilterHarness.spoken(filter.flush()).isEmpty)
        #expect(filter.flush().isEmpty)
    }

    @Test("discard drops what is held and starts the next block clean")
    func discardStartsOver() {
        var filter = SpokenReplyFilter()
        _ = filter.feed("Spoken. ```\nhalf a fence\n| a |\n<say>half a say")
        filter.discard()
        let next = filter.feed("Plain text.") + filter.flush()
        #expect(next.map(\.text).joined() == "Plain text.")
        #expect(next.first?.rawRange == 0..<11)
        #expect(next.first?.source == .prose)
    }

    @Test("discard in the middle of a fence does not leave the next block inside it")
    func discardInsideFence() {
        var filter = SpokenReplyFilter()
        _ = filter.feed("```\ncode\n")
        filter.discard()
        #expect(FilterHarness.spoken(filter.feed("Hello.\n") + filter.flush()) == "Hello.\n")
    }

    @Test("a block's pieces end where the block ends; the next block's offsets restart at zero")
    func offsetsRestartPerBlock() {
        var filter = SpokenReplyFilter()
        let first = filter.feed("One.") + filter.flush()
        let second = filter.feed("Two.") + filter.flush()
        #expect(first.map(\.rawRange) == [0..<4])
        #expect(second.map(\.rawRange) == [0..<4])
    }
}

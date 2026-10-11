import NatterSpeech
import Testing

/// natter#135: the reply path's sentence buffer keeps where each sentence came
/// from, and changes nothing about what is spoken.
enum SentenceBufferHarness {
    /// The reply path as `VoiceClient` runs it since natter#135: each delta through
    /// the filter into the buffer, the complete sentences taken after each, and at
    /// the block's end the filter flushed, its sentences taken and the rest.
    static func sentences(_ deltas: [String]) -> [SpokenSentence] {
        var filter = SpokenReplyFilter()
        var buffer = SpokenSentenceBuffer()
        var sentences: [SpokenSentence] = []
        for delta in deltas {
            buffer.append(filter.feed(delta))
            sentences += buffer.takeSentences()
        }
        buffer.append(filter.flush())
        sentences += buffer.takeSentences()
        if let rest = buffer.takeRest() { sentences.append(rest) }
        return sentences
    }

    /// The reply path as it was before natter#135, on a plain string: what was
    /// queued for speech.
    static func before(_ deltas: [String]) -> [String] {
        var filter = SpokenReplyFilter()
        var buffer = ""
        var sentences: [String] = []
        for delta in deltas {
            buffer += filter.feed(delta).map(\.text).joined()
            sentences += SentenceChunker.extractSentences(from: &buffer)
        }
        buffer += filter.flush().map(\.text).joined()
        sentences += SentenceChunker.extractSentences(from: &buffer)
        let rest = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { sentences.append(rest) }
        return sentences
    }

    /// Part A's own account of where each sentence comes from
    /// (`SpokenReplyFilterRangeTests`' `SentenceRanges`), in this type's shape.
    static func oracle(_ reply: String) -> [SentenceRanges.Located] {
        SentenceRanges.locate(FilterHarness.run(reply))
    }

    static func located(_ sentence: SpokenSentence) -> SentenceRanges.Located? {
        guard let raw = sentence.rawRange else { return nil }
        switch sentence.source {
        case .prose:
            return .init(sentence: sentence.text, raw: raw, narrates: nil, isNarration: false)
        case .say(let narrates):
            return .init(sentence: sentence.text, raw: raw, narrates: narrates, isNarration: true)
        }
    }

    /// Ways to cut `reply` into deltas: whole, at every scalar, one scalar at a
    /// time and a few seeded random sets.
    static func cuttings(of reply: String) -> [[String]] {
        let count = reply.unicodeScalars.count
        var cuttings: [[String]] = [[reply], FilterHarness.deltas(of: reply, cuts: Array(0..<count))]
        for cut in stride(from: 1, to: count, by: count > 120 ? 7 : 1) {
            cuttings.append(FilterHarness.deltas(of: reply, cuts: [cut]))
        }
        var random = SeededGenerator(seed: stableSeed(of: reply))
        for _ in 0..<6 {
            let cuts = (0..<Int.random(in: 1...max(1, count / 3), using: &random))
                .map { _ in Int.random(in: 0...max(0, count), using: &random) }
            cuttings.append(FilterHarness.deltas(of: reply, cuts: cuts))
        }
        return cuttings
    }

    /// Replies the range tests use, the filter's fuzz replies, and a few that
    /// put a sentence end next to markup the filter drops.
    static let corpus: [String] = {
        var replies = SpokenReplyFilterRangeTests.marked + [
            "See [the docs](https://example.com/a/b). Then run it. Done!",
            "**Bold start.** Plain end.\nNext *line*.",
            "Ends without a newline at all",
            "  Leading blanks. And\ttabs.  \n\n  ",
            "Emoji \u{1F600} first. Then \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} second.",
            "Intro.\n```\nlet x = 1. y\n```\n<say>It sets x. Then y.</say>\nAfter.",
            "<say>Narration with no block.</say> Prose after it.",
        ]
        var random = SeededGenerator(seed: 135)
        for _ in 0..<40 { replies.append(ReplyParts.reply(using: &random).raw) }
        return replies
    }()
}

struct SpokenSentenceBufferTests {
    @Test("the sentences are the ones the reply path spoke before natter#135, however the reply is cut",
          arguments: SentenceBufferHarness.corpus)
    func sameSentences(reply: String) {
        for deltas in SentenceBufferHarness.cuttings(of: reply) {
            let got = SentenceBufferHarness.sentences(deltas).map(\.text)
            let want = SentenceBufferHarness.before(deltas)
            #expect(got == want, "cut \(deltas.map(\.debugDescription))")
            if got != want { return }
        }
    }

    @Test("each sentence's raw range and source are what part A's pieces say, however the reply is cut",
          arguments: SentenceBufferHarness.corpus)
    func rangesFromThePieces(reply: String) {
        let want = SentenceBufferHarness.oracle(reply)
        for deltas in SentenceBufferHarness.cuttings(of: reply) {
            let got = SentenceBufferHarness.sentences(deltas).map(SentenceBufferHarness.located)
            #expect(got == want.map { Optional($0) }, "cut \(deltas.map(\.debugDescription))")
            if got != want.map({ Optional($0) }) { return }
        }
    }

    @Test("a sentence spans the markup between its words, and starts and ends on its own text")
    func spansTheMarkup() {
        let reply = "See [the docs](https://example.com/a/b). Then run it."
        let sentences = SentenceBufferHarness.sentences([reply])
        #expect(sentences.map(\.text) == ["See the docs.", "Then run it."])
        #expect(sentences.map(\.rawRange) == [0..<40, 41..<53])
        #expect(SpokenReplyFilterRangeTests.slice(reply, 0..<40) == "See [the docs](https://example.com/a/b).")
    }

    @Test("narration is its own sentence, carrying the block it narrates; prose around it is prose")
    func narrationIsItsOwnSentence() {
        let reply = "Look:\n```\ncode\n```\n<say>This is code.</say> Back to prose."
        let sentences = SentenceBufferHarness.sentences([reply])
        #expect(sentences.map(\.text) == ["Look:", "This is code.", "Back to prose."])
        #expect(sentences.map(\.source) == [.prose, .say(narrates: 6..<18), .prose])
        #expect(SpokenReplyFilterRangeTests.slice(reply, 6..<18) == "```\ncode\n```")
    }

    @Test("ranges are UTF-16, across an emoji")
    func utf16() {
        let reply = "\u{1F600} one. two"
        let sentences = SentenceBufferHarness.sentences([reply])
        #expect(sentences.map(\.text) == ["\u{1F600} one.", "two"])
        #expect(sentences.map(\.rawRange) == [0..<7, 8..<11])
    }

    @Test("the rest a block ends with is trimmed, and its range is its text")
    func restIsTrimmed() {
        var buffer = SpokenSentenceBuffer()
        buffer.append([SpokenPiece(text: "  tail end \n", rawRange: 10..<22, source: .prose)])
        #expect(buffer.takeSentences() == [SpokenSentence(text: "tail end", rawRange: 12..<20, source: .prose)])
        #expect(buffer.takeRest() == nil)
        buffer.append([SpokenPiece(text: " last bit ", rawRange: 30..<40, source: .prose)])
        #expect(buffer.takeRest() == SpokenSentence(text: "last bit", rawRange: 31..<39, source: .prose))
        #expect(buffer.text.isEmpty)
    }

    @Test("an added newline has no range of its own")
    func addedNewlineHasNoRange() {
        var buffer = SpokenSentenceBuffer()
        buffer.append([
            SpokenPiece(text: "\n", rawRange: 5..<5, source: .say(narrates: nil)),
            SpokenPiece(text: "said", rawRange: 10..<14, source: .say(narrates: nil)),
        ])
        #expect(buffer.takeRest() == SpokenSentence(text: "said", rawRange: 10..<14, source: .say(narrates: nil)))
    }
}

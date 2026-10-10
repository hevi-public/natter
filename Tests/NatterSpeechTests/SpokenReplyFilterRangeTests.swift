import NatterSpeech
import Testing

/// ADR 0021 decision 7: each spoken piece carries where it came from in the reply
/// row's text, and narration carries the block it follows. Offsets are UTF-16 code
/// units, so a raw range is what `NSRange` and `String.Index(utf16Offset:in:)` take.
/// What natter#135's registry will have to do with the pieces, done here as a test: take a
/// reply's pieces through the sentence chunker and give each sentence the raw range of the
/// pieces it covers, and the `narrates` of the narration it is part of. It shows the pieces
/// carry enough; the registry itself (SpeechIDs, the row) is #135's.
enum SentenceRanges {
    struct Located: Equatable {
        var sentence: String
        var raw: Range<Int>
        var narrates: Range<Int>?
        var isNarration: Bool
    }

    static func locate(_ pieces: [SpokenPiece]) -> [Located] {
        var stream = ""
        var origins: [Int?] = []                   // per UTF-16 unit of the stream: where it came from
        var sources: [SpokenPiece.Source] = []
        for piece in pieces {
            stream += piece.text
            for unit in 0..<piece.text.utf16.count {
                origins.append(piece.rawRange.isEmpty ? nil : piece.rawRange.lowerBound + unit)
                sources.append(piece.source)
            }
        }
        var remainder = stream
        var sentences = SentenceChunker.extractSentences(from: &remainder)
        let tail = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { sentences.append(tail) }
        let units = Array(stream.utf16)
        var cursor = 0
        return sentences.map { sentence in
            let wanted = Array(sentence.utf16)
            var start = cursor
            while !units[start...].starts(with: wanted) { start += 1 }
            cursor = start + wanted.count
            let covered = origins[start..<cursor].compactMap { $0 }
            var located = Located(
                sentence: sentence, raw: covered[0]..<(covered[covered.count - 1] + 1),
                narrates: nil, isNarration: false)
            if case .say(let block) = sources[start] {
                located.narrates = block
                located.isNarration = true
            }
            return located
        }
    }
}

struct SpokenReplyFilterRangeTests {
    /// Replies that use most of what the filter reads, for the properties every
    /// reply must have. (`SpokenReplyFilterFuzzTests` makes more of them.)
    static let marked: [String] = [
        "# Plan\n\nHere is the query:\n```sql\nSELECT id, name FROM users\nWHERE created_at > now() - interval '7 days';\n```\n"
            + "<say>This selects every user who signed up this week, newest first.</say>\n\nAnything else?\n",
        "Results:\n\n| name | age |\n|:-----|----:|\n| Ann | 30 |\n| Bo | 41 |\n<say>Two people, Ann and Bo.</say>\n",
        "- [Docs](https://example.com/docs)\n- **Bold** item with `code_here`\n  1. nested numbered\n> a quote with *emphasis*\n---\n"
            + "Visit https://github.com/hevi-public/natter. Thanks \u{1F44D}\n",
        "1. Install it:\n   ```bash\n   npm install\n   ```\n2. Run it with `npm start`.\n<say>That installs and then starts it.</say>\n",
        "Header\r\n```\r\ncode\r\n```\r\n<say>Narration.</say>\r\nEnd\r\n",
        "<say>\nMulti\nline\n</say>\ntext <say>not at line start</say> tail",
        "Look \u{1F440} here:\n```\ncode \u{1F600}\n```\n<say>ok \u{1F44D}</say>\n\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} done",
        "~~~\nunclosed fence\n<say>never narrated</say>",
        "[a [b] c](u) and [d](e",
        "![diagram](https://x.org/d.png)\n<say>Use the `foo</say> then more.\n```\ncode\n```\n",
        "<say>[x]( word </say>)\n<say>see [docs](a</say>b) word</say> after\n- <say>![alt </say> x](u) y\n```\ncode\n```\n",
    ]

    @Test("every spoken piece is the raw text at its range, however the reply is cut", arguments: SpokenReplyFilterRangeTests.marked)
    func rangesAreTheRawText(reply: String) {
        expectSound(reply)
    }

    static func slice(_ raw: String, _ range: Range<Int>) -> String {
        String(decoding: Array(raw.utf16)[range], as: UTF16.self)
    }

    private func sayPieces(_ raw: String) -> [SpokenPiece] {
        FilterHarness.run(raw).filter { if case .say = $0.source { true } else { false } }
    }

    /// The raw text each narration says it narrates. The pieces come out the same
    /// at every cut of the reply into deltas, `narrates` included (`expectSound`
    /// compares whole pieces), so what is checked here holds of a streamed reply.
    private func narrated(_ raw: String) -> [String?] {
        expectSound(raw)
        return sayPieces(raw).filter { !$0.rawRange.isEmpty }.map { piece in
            guard case .say(let range) = piece.source else { return nil }
            return range.map { Self.slice(raw, $0) }
        }
    }

    @Test("narration after a fence narrates the whole fence, opening line to closing line")
    func narratesAFence() {
        let raw = "Intro:\n```sql\nSELECT 1;\n```\n<say>This selects one row.</say>\nOutro."
        #expect(narrated(raw) == ["```sql\nSELECT 1;\n```"])
    }

    @Test("narration after a table narrates the table, header to last row")
    func narratesATable() {
        let raw = "Results:\n| a | b |\n|---|---|\n| 1 | 2 |\n<say>Two columns.</say>"
        #expect(narrated(raw) == ["| a | b |\n|---|---|\n| 1 | 2 |"])
    }

    @Test("a table's range ends at its last row's text, not at its trailing spaces")
    func tableRangeIgnoresTrailingSpaces() {
        let raw = "| a | b |  \n|---|---|  \n| 1 | 2 |   \n<say>Two columns.</say>"
        #expect(narrated(raw) == ["| a | b |  \n|---|---|  \n| 1 | 2 |"])
    }

    @Test("an indented fence is narrated with its indentation")
    func narratesAnIndentedFence() {
        let raw = "1. Run:\n   ```sh\n   ls\n   ```\n<say>Lists files.</say>"
        #expect(narrated(raw) == ["   ```sh\n   ls\n   ```"])
    }

    @Test("blank lines between a block and its narration do not break the link")
    func blankLinesBetween() {
        #expect(narrated("```\nx\n```\n\n\n<say>After blanks.</say>") == ["```\nx\n```"])
    }

    @Test("every narration after one block narrates that block")
    func severalNarrations() {
        let raw = "```\nx\n```\n<say>One.</say>\n<say>Two.</say>\n"
        #expect(narrated(raw) == ["```\nx\n```", "```\nx\n```"])
    }

    @Test("a <say> narrates the nearest block before it, not an earlier one")
    func nearestBlock() {
        let raw = "```\nfirst\n```\n<say>A.</say>\n| t |\n|---|\n| 1 |\n<say>B.</say>"
        #expect(narrated(raw) == ["```\nfirst\n```", "| t |\n|---|\n| 1 |"])
    }

    @Test("narration with prose between it and the block narrates nothing")
    func proseBetween() {
        #expect(narrated("```\nx\n```\nA remark.\n<say>Later.</say>\n") == [nil])
    }

    @Test("narration that follows no block narrates nothing")
    func nothingBefore() {
        #expect(narrated("<say>Hello.</say>") == [nil])
        #expect(narrated("Intro.\n<say>Hello.</say>") == [nil])
    }

    @Test("a block does not carry over to the next content block")
    func blockDoesNotCarryOver() {
        var filter = SpokenReplyFilter()
        _ = filter.feed("```\nx\n```\n")
        _ = filter.flush()
        let next = filter.feed("<say>Second.</say>") + filter.flush()
        #expect(next.first?.source == .say(narrates: nil))
        #expect(next.first?.rawRange == 5..<12)
    }

    @Test("ranges count UTF-16 code units: an emoji before a fence is two")
    func utf16Offsets() {
        let raw = "Look \u{1F440} here:\n```\ncode\n```\n<say>ok</say>"
        let pieces = sayPieces(raw)
        guard case .say(let block?) = pieces.first?.source else {
            Issue.record("no narration")
            return
        }
        #expect(block.lowerBound == "Look \u{1F440} here:\n".utf16.count)
        #expect(block.lowerBound == 14, "5 + 2 + 6 + 1 units, though 13 Characters")
        #expect(Self.slice(raw, block) == "```\ncode\n```")
    }

    @Test("a sentence's raw range is the span of the pieces it covers, markup included, and narration keeps its block")
    func sentenceRanges() {
        let raw = "Intro line. See [docs](https://a.b/c) now.\n```sql\nSELECT 1;\n```\n"
            + "<say>Explains it. Twice.</say>\nOutro \u{1F440} **bold**."
        let located = SentenceRanges.locate(FilterHarness.run(raw))
        #expect(located.map(\.sentence) == [
            "Intro line.", "See docs now.", "Explains it.", "Twice.", "Outro \u{1F440} bold.",
        ])
        #expect(located.map { Self.slice(raw, $0.raw) } == [
            "Intro line.", "See [docs](https://a.b/c) now.", "Explains it.", "Twice.", "Outro \u{1F440} **bold**.",
        ])
        #expect(located.map(\.isNarration) == [false, false, true, true, false])
        #expect(located.map { $0.narrates.map { Self.slice(raw, $0) } }
                == [nil, nil, "```sql\nSELECT 1;\n```", "```sql\nSELECT 1;\n```", nil])
        // However the reply arrived, the sentences get the same ranges.
        let streamed = FilterHarness.run(FilterHarness.deltas(of: raw, cuts: Array(0..<raw.unicodeScalars.count)))
        #expect(SentenceRanges.locate(streamed) == located)
    }

    @Test("a link is spoken from its label's range, and a URL from its host's")
    func linkAndHostRanges() {
        let raw = "[docs](https://a.b/c) and https://github.com/x"
        let pieces = FilterHarness.run(raw)
        #expect(pieces.map(\.text) == ["docs", " and ", "github.com"])
        #expect(pieces.map(\.rawRange) == [1..<5, 21..<26, 34..<44])
    }

    @Test("the newline made up at the edge of a <say> has an empty range at the closing tag")
    func separatorRange() {
        let pieces = FilterHarness.run("<say>Done.</say>")
        #expect(pieces == [
            SpokenPiece(text: "Done.", rawRange: 5..<10, source: .say(narrates: nil)),
            SpokenPiece(text: "\n", rawRange: 10..<10, source: .say(narrates: nil)),
        ])
    }

    @Test("an astral character in narration is two units in its range")
    func astralInNarration() {
        let pieces = FilterHarness.run("<say>Hi \u{1F44D}</say>")
        #expect(pieces.first?.text == "Hi \u{1F44D}")
        #expect(pieces.first?.rawRange == 5..<10)
    }

    @Test("prose around narration is prose, and narration is only the narration")
    func sourcesAroundNarration() {
        let pieces = FilterHarness.run("Before.\n<say>Mid.</say>\nAfter.")
        #expect(pieces.map(\.source) == [.prose, .say(narrates: nil), .say(narrates: nil), .prose])
        #expect(pieces.map(\.text) == ["Before.\n", "Mid.", "\n", "\nAfter."])
    }
}

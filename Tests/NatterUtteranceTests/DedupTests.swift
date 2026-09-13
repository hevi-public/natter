import Testing
@testable import NatterUtterance

/// Pins the utterance-assembly helpers on `UtteranceAssembler`: final-segment
/// dedup (the recognizer re-delivers audio it already finalized), its
/// normalisation, and the backchannel set. All static, no assembler
/// instance needed. Moved from `Tests/NatterCharacterizationTests/DedupTests.swift`
/// (which pinned the same behaviour on `ChatEngine`) in PR 3.2 — same
/// expectations, same examples, only the receiver changed.
struct DedupTests {
    // MARK: dedupMerge — the three outcomes, using the examples in the code comments

    @Test("a re-emission with 4+ identical leading words replaces the previous segment")
    func extendedReemissionReplaces() {
        let finals = ["Okay, now it seems"]
        let merged = UtteranceAssembler.dedupMerge(finals, appending: "Okay, now, uh, it seems like rain")
        #expect(merged == ["Okay, now, uh, it seems like rain"])
    }

    @Test("a filler inserted inside the first four words does not defeat the match")
    func fillerInsertionStillMatches() {
        // "Okay, now, uh, it seems" vs "Okay, now it seems" — the audited case.
        let merged = UtteranceAssembler.dedupMerge(["Okay, now it seems"], appending: "Okay, now, uh, it seems")
        #expect(merged == ["Okay, now, uh, it seems"])
    }

    @Test("re-recognition may diverge after the matching head and still replace")
    func divergingTailStillReplaces() {
        // "a qu text" vs "a context": 5 identical words, then a different tail.
        let merged = UtteranceAssembler.dedupMerge(
            ["I want to read a qu text"],
            appending: "I want to read a context of it"
        )
        #expect(merged == ["I want to read a context of it"])
    }

    @Test("a short previous segment matched whole is replaced by its extension")
    func wholeShortSegmentReplaces() {
        let merged = UtteranceAssembler.dedupMerge(["Hello there"], appending: "Hello there friend")
        #expect(merged == ["Hello there friend"])
    }

    @Test("a shorter re-emission of audio already covered is dropped")
    func shorterSubstantialReemissionDropped() {
        let merged = UtteranceAssembler.dedupMerge(["one two three four five"], appending: "one two three four")
        #expect(merged == ["one two three four five"])
    }

    @Test("a new final that is a suffix of the previous segment is dropped")
    func suffixReemissionDropped() {
        let merged = UtteranceAssembler.dedupMerge(["a context of the whole story"], appending: "the whole story")
        #expect(merged == ["a context of the whole story"])
    }

    @Test("unrelated speech is appended")
    func unrelatedAppends() {
        let merged = UtteranceAssembler.dedupMerge(["The weather is nice"], appending: "Let's go outside")
        #expect(merged == ["The weather is nice", "Let's go outside"])
    }

    @Test("the first final is appended as-is")
    func firstFinalAppends() {
        #expect(UtteranceAssembler.dedupMerge([], appending: "Hello") == ["Hello"])
    }

    @Test("fewer than four common words with different tails is new speech")
    func shortCommonPrefixAppends() {
        let merged = UtteranceAssembler.dedupMerge(["I think we should go"], appending: "I think not")
        #expect(merged == ["I think we should go", "I think not"])
    }

    // MARK: dedupNormalize / dedupWords

    @Test("normalisation keeps lowercase alphanumerics only", arguments: [
        ("Hello.text,", "hellotext"),
        ("hello text", "hellotext"),
        ("Mm-hmm.", "mmhmm"),
        ("3.5!", "35"),
        ("", ""),
    ])
    func normalize(input: String, expected: String) {
        #expect(UtteranceAssembler.dedupNormalize(input) == expected)
    }

    @Test("dedupWords lowercases, splits on non-alphanumerics and drops fillers")
    func words() {
        #expect(UtteranceAssembler.dedupWords("Okay, now, uh, it seems") == ["okay", "now", "it", "seems"])
        #expect(UtteranceAssembler.dedupWords("Um, ah, erm") == [])
    }

    // MARK: isBackchannel

    @Test("short acknowledgments are backchannels", arguments: [
        "Mm-hmm.", "mhm", "Okay!", "yeah", "Right.", "I see", "Got it", "Uh-huh", "Wow",
    ])
    func backchannels(text: String) {
        #expect(UtteranceAssembler.isBackchannel(text))
    }

    @Test("disagreement and content are not backchannels", arguments: [
        "no", "No.", "yes please", "okay but why", "stop", "",
    ])
    func notBackchannels(text: String) {
        // "no" is absent deliberately: disagreement is a legitimate barge-in.
        #expect(!UtteranceAssembler.isBackchannel(text))
    }
}

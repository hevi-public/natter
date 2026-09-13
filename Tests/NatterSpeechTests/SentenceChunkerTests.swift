import NatterSpeech
import Testing

/// Pins `SentenceChunker.extractSentences`/`.cleanForSpeech` — the sentence
/// chunker that decides what reaches TTS and when. Moved from
/// Tests/NatterCharacterizationTests/SupportTests.swift in PR 4.1 (plan §3
/// Phase 4), verbatim apart from the `SentenceChunker.` qualifier the move
/// to a namespace (rather than two bare free functions) requires.
struct SentenceChunkerTests {
    @Test("a sentence ends at a terminator followed by whitespace")
    func terminatorThenWhitespaceSplits() {
        var buffer = "Hello world. How are you? Fine!"
        let sentences = SentenceChunker.extractSentences(from: &buffer)
        #expect(sentences == ["Hello world.", "How are you?"])
        // "Fine!" has nothing after its terminator yet: it may still grow. The
        // whitespace that ended the previous sentence stays with it.
        #expect(buffer == " Fine!")
    }

    @Test("a decimal point is not a sentence end")
    func decimalSurvives() {
        var buffer = "Pi is about 3.5 today. ok"
        #expect(SentenceChunker.extractSentences(from: &buffer) == ["Pi is about 3.5 today."])
        #expect(buffer == " ok")
    }

    @Test("a newline ends a sentence without a terminator")
    func newlineEndsSentence() {
        var buffer = "First line\nsecond"
        #expect(SentenceChunker.extractSentences(from: &buffer) == ["First line"])
        #expect(buffer == "second")
    }

    @Test("text without a terminator stays in the buffer")
    func trailingTextRemains() {
        var buffer = "Still being typed"
        #expect(SentenceChunker.extractSentences(from: &buffer).isEmpty)
        #expect(buffer == "Still being typed")
    }

    @Test("the remainder after the last sentence is left untouched")
    func remainderKeepsItsLeadingSpace() {
        var buffer = "Done. Next"
        #expect(SentenceChunker.extractSentences(from: &buffer) == ["Done."])
        #expect(buffer == " Next")
    }

    @Test("a terminator followed by a newline yields one sentence and an empty buffer")
    func terminatorThenNewline() {
        var buffer = "Hi!\n"
        #expect(SentenceChunker.extractSentences(from: &buffer) == ["Hi!"])
        #expect(buffer.isEmpty)
    }

    @Test("blank lines produce no empty sentences")
    func blankLinesDropped() {
        var buffer = "\n\nA.\n\n"
        #expect(SentenceChunker.extractSentences(from: &buffer) == ["A."])
        #expect(buffer.isEmpty)
    }

    @Test("cleanForSpeech strips markdown emphasis, backticks and hashes", arguments: [
        ("**bold** and `code`", "bold and code"),
        ("# Heading", "Heading"),
        ("  *a*  ", "a"),
        ("plain", "plain"),
    ])
    func cleanForSpeechStrips(input: String, expected: String) {
        #expect(SentenceChunker.cleanForSpeech(input) == expected)
    }

    @Test("cleanForSpeech trims spaces but not newlines")
    func cleanForSpeechKeepsNewlines() {
        // `.whitespaces` excludes line breaks; the chunker has already split
        // on them by the time text gets here.
        #expect(SentenceChunker.cleanForSpeech("x\n") == "x\n")
    }
}

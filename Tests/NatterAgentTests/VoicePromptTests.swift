import Foundation
import Testing
@testable import NatterAgent

/// What the voice prompt tells the agent about a reply (ADR 0021, part B,
/// 2026-10-09). A reply is shown and spoken: its prose is both, word for word; a
/// fenced block or a table is only shown; `<say>…</say>` is only spoken. The
/// prompt used to ban markdown, lists and code blocks outright. These pin the
/// parts of the text that carry that, not its every word, so a rewording that
/// keeps the rules keeps passing.
struct VoicePromptTests {
    @Test("the prompt no longer bans markdown, lists or code blocks, and says light markdown is fine")
    func noBan() {
        for banned in ["No markdown", "no markdown", "no lists", "no code blocks", "plain conversational"] {
            #expect(!voiceSystemPrompt.contains(banned), "\(banned)")
        }
        #expect(voiceSystemPrompt.contains("light Markdown is fine"))
    }

    @Test("the prompt says the reply is shown as text and spoken aloud, and its prose is both, word for word")
    func shownAndSpoken() {
        #expect(voiceSystemPrompt.contains("shown as text and spoken aloud"))
        #expect(voiceSystemPrompt.contains("prose is both, word for word"))
        #expect(voiceSystemPrompt.contains("write it to be heard"))
    }

    @Test("code, commands, SQL and output go in a fenced block and tables in a table: shown, never spoken, and short")
    func blocksAreShownNotSpoken() {
        #expect(voiceSystemPrompt.contains("Put code, commands, SQL and command output in a fenced code block"))
        #expect(voiceSystemPrompt.contains("tabular data in a table"))
        #expect(voiceSystemPrompt.contains("shown and never spoken"))
        #expect(voiceSystemPrompt.contains("keep each one a short snippet"))
    }

    @Test("a say follows a block on its own line, tells the user what they are looking at, and is spoken and never shown")
    func sayFollowsABlock() {
        #expect(voiceSystemPrompt.contains("Right after one, on its own line, add <say>…</say>"))
        #expect(voiceSystemPrompt.contains("what they are looking at"))
        #expect(voiceSystemPrompt.contains("spoken and never shown"))
    }

    /// Added 2026-10-10, from the independent review of part B. Both halves read a
    /// `<say>` only where it opens a line, so one inside a sentence is shown and
    /// spoken as text (`SystemPromptCompositionTests.aTagInsideASentenceIsText`).
    @Test("the agent is told, after what the tag is, never to put it inside a sentence")
    func sayNeverInsideASentence() throws {
        let tag = try #require(voiceSystemPrompt.range(of: "<say>…</say>"), "the prompt shows the tag")
        let rule = try #require(voiceSystemPrompt.range(of: "Never put it inside a sentence."),
                                "the prompt says where the tag does not go")
        #expect(tag.upperBound <= rule.lowerBound, "'it' has to come after the tag it is about")
    }

    @Test("the agent is told never to read code aloud, by either prompt")
    func neverReadsCode() {
        #expect(voiceSystemPrompt.contains("Never read code aloud; say what it does"))
        #expect(voiceCodingAddendum.contains("Never read code, file contents, or command output aloud"))
    }

    @Test("a coder is pointed at a fenced excerpt and a say, and keeps its tool-work rules")
    func codingAddendum() {
        #expect(voiceCodingAddendum.contains("put a short excerpt in a fenced block with a <say> after it"))
        #expect(voiceCodingAddendum.contains("refer to files by name and summarize outcomes in plain words"))
        #expect(voiceCodingAddendum.contains("say in one short sentence what you are about to do"))
        #expect(voiceCodingAddendum.contains("say the essence of the error in one sentence, not the full text"))
    }

    @Test("the rules that stay: one to three short sentences of prose, and no emoji")
    func rulesThatStay() {
        #expect(voiceSystemPrompt.contains("one to three short sentences"))
        #expect(voiceSystemPrompt.contains("no emoji"))
    }

    @Test("the base prompt names no display tool and no Display window: it has to hold without a display channel")
    func baseHoldsWithoutADisplayChannel() {
        for prompt in [voiceSystemPrompt, voiceCodingAddendum] {
            #expect(!prompt.contains("mcp__"))
            #expect(!prompt.contains("Display window"))
            #expect(!prompt.contains("show_file"))
            #expect(!prompt.contains("ten lines"), "the size limit is the display channel's")
            #expect(!prompt.contains("After showing something"), "what to say after showing is the display channel's")
        }
    }

    @Test("each prompt is one line, and the base ends a sentence the coding addendum can follow")
    func shape() {
        #expect(!voiceSystemPrompt.contains("\n"))
        #expect(!voiceCodingAddendum.contains("\n"))
        #expect(voiceSystemPrompt.hasSuffix("."))
    }
}

import Testing
@testable import SpeechChatCore

/// Pins `PermissionVoiceAnswer.parse` (ToolPermission.swift): which spoken
/// utterances count as an answer to a parked approval, and — more
/// important — which do not, so a pending prompt never swallows a sentence.
struct PermissionVoiceAnswerTests {
    @Test("affirmatives parse as .yes", arguments: [
        "yes", "Yes.", "yeah", "yep", "okay", "OK", "sure", "allow", "allow it",
        "approve", "go ahead", "do it", "yes please", "Go for it!", "permit it",
    ])
    func affirmatives(text: String) {
        #expect(PermissionVoiceAnswer.parse(text) == .yes)
        #expect(PermissionVoiceAnswer.parse(text)?.decision == .allowOnce)
    }

    @Test("always-answers parse as .always", arguments: [
        "always", "Always allow", "allow always", "yes always", "always yes",
        "dont ask again", "stop asking",
    ])
    func always(text: String) {
        #expect(PermissionVoiceAnswer.parse(text) == .always)
        #expect(PermissionVoiceAnswer.parse(text)?.decision == .allowAlways)
    }

    @Test("negatives parse as .no", arguments: [
        "no", "Nope.", "nah", "deny", "denied", "dont", "do not", "no thanks",
        "cancel", "stop", "reject", "block it", "dont allow", "No way!",
    ])
    func negatives(text: String) {
        #expect(PermissionVoiceAnswer.parse(text) == .no)
        #expect(PermissionVoiceAnswer.parse(text)?.decision == .deny)
    }

    @Test("five or more words is conversation, never an answer", arguments: [
        "yes, but first let me check",   // 6 words
        "yes I think so maybe",           // 5 words
        "no I do not think",              // 5 words
        "always allow this one please",   // 5 words
    ])
    func longUtterancesAreNotAnswers(text: String) {
        #expect(PermissionVoiceAnswer.parse(text) == nil)
    }

    @Test("four words or fewer that are not in a table are not answers", arguments: [
        "yes but first check", "tell me more", "what does it do", "allow the tool",
    ])
    func shortUnknownPhrasesAreNotAnswers(text: String) {
        #expect(PermissionVoiceAnswer.parse(text) == nil)
    }

    @Test("punctuation and case are stripped before matching")
    func punctuationStripped() {
        #expect(PermissionVoiceAnswer.parse("Yes.") == .yes)
        #expect(PermissionVoiceAnswer.parse("  YES!!  ") == .yes)
        #expect(PermissionVoiceAnswer.parse("No...") == .no)
        #expect(PermissionVoiceAnswer.parse("Go ahead,") == .yes)
    }

    @Test("\"allow it\" is affirmative although it ends every announcement")
    func allowItIsAffirmative() {
        // Every spoken announcement ends in "Allow it?" — the own-announcement
        // echo window in the engine is what keeps our own voice from
        // answering; the parser itself must accept the phrase.
        #expect(PermissionVoiceAnswer.parse("allow it") == .yes)
    }

    @Test("empty and punctuation-only input is not an answer", arguments: ["", "   ", "...", "?!"])
    func emptyIsNil(text: String) {
        #expect(PermissionVoiceAnswer.parse(text) == nil)
    }

    @Test("an apostrophe splits the word, so the contracted table entries never match")
    func contractionsDoNotMatchToday() {
        // Finding while pinning: normalisation turns every non-alphanumeric
        // into a space, so "don't" becomes "don t" — two tokens — and the
        // table entries "don't", "don't allow" and "don't ask again" are
        // unreachable. The apostrophe-free spellings ("dont …") do match, and
        // the recognizer usually emits the apostrophe. Intended behaviour is
        // wrapped in withKnownIssue so this flips to a failure when fixed.
        withKnownIssue("contractions with an apostrophe are split by the normaliser") {
            #expect(PermissionVoiceAnswer.parse("Don't ask again") == .always)
        }
        withKnownIssue("contractions with an apostrophe are split by the normaliser") {
            #expect(PermissionVoiceAnswer.parse("don't") == .no)
        }
        withKnownIssue("contractions with an apostrophe are split by the normaliser") {
            #expect(PermissionVoiceAnswer.parse("Don't allow") == .no)
        }
    }
}

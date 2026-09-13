import NatterProtocol
import Testing
@testable import NatterApprovals

/// Pins `ApprovalVoiceAnswer.parse` (NatterApprovals/ApprovalVoiceAnswer.swift,
/// was `PermissionVoiceAnswer` in SpeechChatCore/ToolPermission.swift until PR
/// 5.1): which spoken utterances count as an answer to a parked approval, and
/// — more important — which do not, so a pending prompt never swallows a
/// sentence. Moved with the code; every row is unchanged, and the suite is
/// tagged `.security` now that it sits next to the rule it protects (natter#81,
/// checklist question 8: the word lists and the 4-word limit).
@Suite(.tags(.security))
struct ApprovalVoiceAnswerTests {
    @Test("affirmatives parse as .yes", arguments: [
        "yes", "Yes.", "yeah", "yep", "okay", "OK", "sure", "allow", "allow it",
        "approve", "go ahead", "do it", "yes please", "Go for it!", "permit it",
    ])
    func affirmatives(text: String) {
        #expect(ApprovalVoiceAnswer.parse(text) == .yes)
        #expect(ApprovalVoiceAnswer.parse(text)?.decision == .allowOnce)
    }

    @Test("always-answers parse as .always", arguments: [
        "always", "Always allow", "allow always", "yes always", "always yes",
        "dont ask again", "stop asking",
    ])
    func always(text: String) {
        #expect(ApprovalVoiceAnswer.parse(text) == .always)
        #expect(ApprovalVoiceAnswer.parse(text)?.decision == .allowAlways)
    }

    @Test("negatives parse as .no", arguments: [
        "no", "Nope.", "nah", "deny", "denied", "dont", "do not", "no thanks",
        "cancel", "stop", "reject", "block it", "dont allow", "No way!",
    ])
    func negatives(text: String) {
        #expect(ApprovalVoiceAnswer.parse(text) == .no)
        #expect(ApprovalVoiceAnswer.parse(text)?.decision == .deny)
    }

    @Test("five or more words is conversation, never an answer", arguments: [
        "yes, but first let me check",   // 6 words
        "yes I think so maybe",           // 5 words
        "no I do not think",              // 5 words
        "always allow this one please",   // 5 words
    ])
    func longUtterancesAreNotAnswers(text: String) {
        #expect(ApprovalVoiceAnswer.parse(text) == nil)
    }

    @Test("four words or fewer that are not in a table are not answers", arguments: [
        "yes but first check", "tell me more", "what does it do", "allow the tool",
    ])
    func shortUnknownPhrasesAreNotAnswers(text: String) {
        #expect(ApprovalVoiceAnswer.parse(text) == nil)
    }

    @Test("punctuation and case are stripped before matching")
    func punctuationStripped() {
        #expect(ApprovalVoiceAnswer.parse("Yes.") == .yes)
        #expect(ApprovalVoiceAnswer.parse("  YES!!  ") == .yes)
        #expect(ApprovalVoiceAnswer.parse("No...") == .no)
        #expect(ApprovalVoiceAnswer.parse("Go ahead,") == .yes)
    }

    @Test("\"allow it\" is affirmative although it ends every announcement")
    func allowItIsAffirmative() {
        // Every spoken announcement ends in "Allow it?" — the own-announcement
        // echo window in the engine is what keeps our own voice from
        // answering; the parser itself must accept the phrase.
        #expect(ApprovalVoiceAnswer.parse("allow it") == .yes)
    }

    @Test("empty and punctuation-only input is not an answer", arguments: ["", "   ", "...", "?!"])
    func emptyIsNil(text: String) {
        #expect(ApprovalVoiceAnswer.parse(text) == nil)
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
            #expect(ApprovalVoiceAnswer.parse("Don't ask again") == .always)
        }
        withKnownIssue("contractions with an apostrophe are split by the normaliser") {
            #expect(ApprovalVoiceAnswer.parse("don't") == .no)
        }
        withKnownIssue("contractions with an apostrophe are split by the normaliser") {
            #expect(ApprovalVoiceAnswer.parse("Don't allow") == .no)
        }
    }
}

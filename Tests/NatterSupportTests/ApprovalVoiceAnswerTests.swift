import Foundation
import NatterProtocol
import Testing
@testable import NatterSupport

/// Pins `ApprovalVoiceAnswer.parse` (NatterSupport/ApprovalVoiceAnswer.swift,
/// was `NatterApprovals.ApprovalVoiceAnswer` until PR 6.3 and
/// `PermissionVoiceAnswer` in SpeechChatCore/ToolPermission.swift until PR 5.1):
/// which spoken utterances count as an answer to a parked approval, and — more
/// important — which do not, so a pending prompt never swallows a sentence. Moved
/// with the code twice now; every row is unchanged, and the suite keeps its
/// `.security` tag (natter#81, checklist question 8: the word lists and the 4-word
/// limit).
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

    /// The other half of the rule that moved with the parser: our own voice coming
    /// back through the microphone is not an answer (natter#81, checklist question
    /// 7). The window itself is `AnnouncementEcho`; both sides of the client/server
    /// seam hold one, and this pins the one implementation they share.
    @Test("a fragment of the line we just spoke is inside the echo window, a real answer is not")
    func announcementEchoWindow() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var echo = AnnouncementEcho()
        #expect(echo.isArmed == false)
        echo.spoke("The agent wants to run git status. Allow it?", at: t0)
        #expect(echo.isArmed)
        // "allow it" is both an affirmative and the tail of every announcement.
        #expect(ApprovalVoiceAnswer.parse("allow it") == .yes)
        #expect(echo.contains("Allow it?", now: t0.addingTimeInterval(1)))
        #expect(echo.contains("run git status", now: t0.addingTimeInterval(1)))
        // A person's answer is not a fragment of the question.
        #expect(echo.contains("always allow", now: t0.addingTimeInterval(1)) == false)
        // The window closes.
        #expect(echo.contains("Allow it?", now: t0.addingTimeInterval(AnnouncementEcho.window + 0.001)) == false)
        echo.clear()
        #expect(echo.contains("Allow it?", now: t0.addingTimeInterval(1)) == false)
    }

    @Test("an empty or whitespace transcript never matches the window")
    func emptyNeverEchoes() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var echo = AnnouncementEcho()
        echo.spoke("The agent wants to run ls. Allow it?", at: t0)
        #expect(echo.contains("", now: t0) == false)
        #expect(echo.contains("   ", now: t0) == false)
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

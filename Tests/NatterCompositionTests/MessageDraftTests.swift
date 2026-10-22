import NatterProtocol
import SwiftUI
import Testing
@testable import NatterApp

/// natter#147: the message field's Return decision. Return sends,
/// Shift-Return inserts a newline, and a Return the input method is using to
/// commit text never sends. The key events themselves cannot be sent from a
/// test, so this covers the pure decision `ControlsBar` performs.
struct MessageDraftReturnKeyTests {
    private func action(_ modifiers: EventModifiers, marked: Bool = false) -> MessageDraft.ReturnAction {
        MessageDraft.returnAction(modifiers: modifiers, hasMarkedText: marked)
    }

    @Test("bare Return sends")
    func bareReturnSends() {
        #expect(action([]) == .send)
    }

    @Test("Shift-Return inserts a newline instead of sending")
    func shiftReturnInsertsNewline() {
        #expect(action(.shift) == .insertNewline)
    }

    @Test("Option-Return inserts a newline")
    func optionReturnInsertsNewline() {
        #expect(action(.option) == .insertNewline)
        #expect(action([.shift, .option]) == .insertNewline)
    }

    @Test("Control-Return inserts a newline, so AppKit never inserts its U+2028 line break")
    func controlReturnInsertsNewline() {
        #expect(action(.control) == .insertNewline)
    }

    @Test("Command-Return, keypad Enter and Return with Caps Lock on all send")
    func nonNewlineModifiersSend() {
        #expect(action(.command) == .send)
        #expect(action(.numericPad) == .send)
        #expect(action(.capsLock) == .send)
    }

    @Test("Return while an input method has marked text is left to the system, with or without a modifier")
    func markedTextPassesToSystem() {
        #expect(action([], marked: true) == .passToSystem)
        #expect(action(.shift, marked: true) == .passToSystem)
    }
}

/// natter#147: what a multi-line draft sends. The agent receives `\n` line
/// endings only, never U+2028/U+2029 or a carriage return.
struct MessageDraftOutgoingTextTests {
    @Test("a line separator or paragraph separator is sent as a newline")
    func unicodeSeparatorsBecomeNewlines() {
        #expect(MessageDraft.outgoingText("one\u{2028}two\u{2029}three") == "one\ntwo\nthree")
    }

    @Test("carriage returns are sent as newlines")
    func carriageReturnsBecomeNewlines() {
        #expect(MessageDraft.outgoingText("one\r\ntwo\rthree") == "one\ntwo\nthree")
    }

    @Test("outer whitespace is trimmed and inner newlines are kept")
    func trimsOuterKeepsInner() {
        #expect(MessageDraft.outgoingText("  \nfirst line\n\nsecond line \n") == "first line\n\nsecond line")
    }

    @Test("a draft of only newlines sends nothing")
    func onlyNewlinesSendsNothing() {
        #expect(MessageDraft.outgoingText("\n") == "")
        #expect(MessageDraft.outgoingText("\n\u{2028} \n") == "")
    }
}

/// natter#240: Up and Down recall this chat's own messages. The rules are pure
/// (`MessageDraft.recall`); the field's key events cannot be sent from a test.
struct MessageDraftHistoryTests {
    /// A chat whose user messages are `texts`, oldest first.
    private func messages(_ texts: String...) -> [ChatTurn] {
        texts.map { ChatTurn(id: UUID(), role: .user, text: $0, isComplete: true) }
    }

    private func recall(
        _ direction: MessageDraft.RecallDirection, draft: String, transcript: [ChatTurn],
        browsing: Int? = nil, modifiers: EventModifiers = [], marked: Bool = false,
        includeSpoken: Bool = true
    ) -> MessageDraft.Recall? {
        MessageDraft.recall(
            direction, modifiers: modifiers, hasMarkedText: marked,
            draft: draft, transcript: transcript, browsing: browsing, includeSpoken: includeSpoken
        )
    }

    /// User turns with the given origins, oldest first: `("a", .typed)`.
    private func turns(_ entries: (String, TurnOrigin?)...) -> [ChatTurn] {
        entries.map { ChatTurn(id: UUID(), role: .user, text: $0.0, isComplete: true, origin: $0.1) }
    }

    @Test("Up in an empty field recalls the newest message")
    func upFromEmptyFieldRecallsNewest() {
        #expect(recall(.older, draft: "", transcript: messages("a", "b", "c"))
            == MessageDraft.Recall(draft: "c", browsing: 2))
    }

    @Test("Up again goes one older than the message the field shows")
    func upAgainGoesOlder() {
        #expect(recall(.older, draft: "c", transcript: messages("a", "b", "c"), browsing: 2)
            == MessageDraft.Recall(draft: "b", browsing: 1))
    }

    @Test("Down while browsing goes one newer")
    func downWhileBrowsingGoesNewer() {
        #expect(recall(.newer, draft: "a", transcript: messages("a", "b", "c"), browsing: 0)
            == MessageDraft.Recall(draft: "b", browsing: 1))
    }

    @Test("Up at the oldest message does nothing, and the key is still taken")
    func upAtOldestDoesNothing() {
        #expect(recall(.older, draft: "a", transcript: messages("a", "b", "c"), browsing: 0)
            == MessageDraft.Recall(draft: "a", browsing: 0))
    }

    @Test("Down past the newest message clears the field and stops browsing")
    func downPastNewestClears() {
        #expect(recall(.newer, draft: "c", transcript: messages("a", "b", "c"), browsing: 2)
            == MessageDraft.Recall(draft: "", browsing: nil))
    }

    @Test("Down while not browsing passes through")
    func downWhileNotBrowsingPassesThrough() {
        #expect(recall(.newer, draft: "", transcript: messages("a", "b")) == nil)
    }

    @Test("Up or Down in a recalled message edited since passes through")
    func editedRecallPassesThrough() {
        #expect(recall(.older, draft: "b!", transcript: messages("a", "b", "c"), browsing: 1) == nil)
        #expect(recall(.newer, draft: "b!", transcript: messages("a", "b", "c"), browsing: 1) == nil)
    }

    @Test("Up in a non-empty field that shows no recalled message passes through")
    func unrelatedDraftPassesThrough() {
        #expect(recall(.older, draft: "hello", transcript: messages("a", "b", "c")) == nil)
    }

    @Test("Up with no messages in the chat passes through")
    func emptyHistoryPassesThrough() {
        #expect(recall(.older, draft: "", transcript: []) == nil)
    }

    @Test("Shift, Option, Command or Control with Up or Down passes through")
    func modifiedArrowsPassThrough() {
        for modifier in [EventModifiers.shift, .option, .command, .control] {
            #expect(recall(.older, draft: "", transcript: messages("a"), modifiers: modifier) == nil)
            #expect(recall(.newer, draft: "a", transcript: messages("a"), browsing: 0, modifiers: modifier) == nil)
        }
    }

    @Test("keypad and Caps Lock flags on an arrow key still recall")
    func arrowKeyFlagsStillRecall() {
        #expect(recall(.older, draft: "", transcript: messages("a", "b"), modifiers: [.numericPad, .capsLock])
            == MessageDraft.Recall(draft: "b", browsing: 1))
    }

    @Test("Up or Down while an input method has marked text passes through")
    func markedTextPassesThrough() {
        #expect(recall(.older, draft: "", transcript: messages("a"), marked: true) == nil)
        #expect(recall(.newer, draft: "a", transcript: messages("a"), browsing: 0, marked: true) == nil)
    }

    @Test("a field holding only a newline is not empty, so Up moves the caret")
    func newlineOnlyFieldPassesThrough() {
        #expect(recall(.older, draft: "\n", transcript: messages("a", "b")) == nil)
    }

    @Test("Up walks past an empty message instead of recalling the newest again")
    func upWalksPastEmptyMessage() {
        let transcript = messages("a", "")
        #expect(recall(.older, draft: "", transcript: transcript)
            == MessageDraft.Recall(draft: "", browsing: 1))
        #expect(recall(.older, draft: "", transcript: transcript, browsing: 1)
            == MessageDraft.Recall(draft: "a", browsing: 0))
    }

    @Test("a browsing position the chat no longer has is not browsing")
    func stalePositionIsNotBrowsing() {
        let transcript = messages("a", "b")
        #expect(recall(.newer, draft: "b", transcript: transcript, browsing: 5) == nil)
        #expect(recall(.older, draft: "b", transcript: transcript, browsing: 5) == nil)
    }

    @Test("only the chat's own user messages are recalled, not assistant or notice turns")
    func onlyUserMessagesAreRecalled() {
        let transcript: [ChatTurn] = [
            ChatTurn(id: UUID(), role: .user, text: "a", isComplete: true),
            ChatTurn(id: UUID(), role: .assistant, text: "reply", isComplete: true),
            ChatTurn(id: UUID(), role: .notice, text: "joined", isComplete: true),
            ChatTurn(id: UUID(), role: .user, text: "b", isComplete: true),
        ]
        #expect(recall(.older, draft: "", transcript: transcript)
            == MessageDraft.Recall(draft: "b", browsing: 1))
    }

    // Owner, 2026-10-11: whether recall offers spoken messages is a setting,
    // `AppPreferences.recallIncludesSpoken`, on by default.

    @Test("with spoken messages left out, Up skips a spoken message")
    func spokenOffSkipsSpoken() {
        let transcript = turns(("a", .typed), ("b", .spoken), ("c", .typed))
        #expect(recall(.older, draft: "", transcript: transcript, includeSpoken: false)
            == MessageDraft.Recall(draft: "c", browsing: 1))
        #expect(recall(.older, draft: "c", transcript: transcript, browsing: 1, includeSpoken: false)
            == MessageDraft.Recall(draft: "a", browsing: 0))
    }

    @Test("with spoken messages left out, Down steps over the skipped one and clears past the newest")
    func spokenOffDownStepsPastSkipped() {
        let transcript = turns(("a", .typed), ("b", .spoken), ("c", .typed))
        #expect(recall(.newer, draft: "a", transcript: transcript, browsing: 0, includeSpoken: false)
            == MessageDraft.Recall(draft: "c", browsing: 1))
        #expect(recall(.newer, draft: "c", transcript: transcript, browsing: 1, includeSpoken: false)
            == MessageDraft.Recall(draft: "", browsing: nil))
    }

    @Test("with spoken messages included, Up and Down recall a spoken message too")
    func spokenOnKeepsSpoken() {
        let transcript = turns(("a", .typed), ("b", .spoken), ("c", .typed))
        #expect(recall(.older, draft: "c", transcript: transcript, browsing: 2, includeSpoken: true)
            == MessageDraft.Recall(draft: "b", browsing: 1))
        #expect(recall(.newer, draft: "a", transcript: transcript, browsing: 0, includeSpoken: true)
            == MessageDraft.Recall(draft: "b", browsing: 1))
    }

    @Test("a message with no recorded origin counts as typed when spoken messages are left out")
    func nilOriginCountsAsTyped() {
        let transcript = turns(("a", nil), ("b", .spoken))
        #expect(recall(.older, draft: "", transcript: transcript, includeSpoken: false)
            == MessageDraft.Recall(draft: "a", browsing: 0))
    }

    @Test("with spoken messages left out, a chat of only spoken messages passes Up through")
    func spokenOffOnlySpokenPassesThrough() {
        let transcript = turns(("a", .spoken), ("b", .spoken))
        #expect(recall(.older, draft: "", transcript: transcript, includeSpoken: false) == nil)
    }
}

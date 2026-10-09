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

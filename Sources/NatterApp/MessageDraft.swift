import SwiftUI

/// The message field's two decisions (natter#147), pure so they can be tested
/// without a key event: what a Return press does, and what text a draft sends.
/// `ControlsBar.swift` performs the effects.
enum MessageDraft {
    /// What a Return (or keypad Enter) press in the message field does.
    enum ReturnAction: Equatable {
        /// Send the draft. The field handles the key.
        case send
        /// Put a newline (`\n`) at the caret. The field handles the key.
        case insertNewline
        /// Leave the key to the text system: an input method is composing.
        case passToSystem
    }

    /// Return sends; Shift-, Option- or Control-Return inserts a newline
    /// (owner's decision on natter#147, 2026-10-02). While an input method
    /// has marked (uncommitted) text, the key belongs to it.
    ///
    /// The field must decide this itself rather than leave modified Returns to
    /// AppKit. Measured on macOS 27.0.1 in a scratch harness that sent key
    /// events in-process with `NSWindow.sendEvent`, 2026-10-09:
    /// - A vertical `TextField` submits on Shift-Return, as on Return. An
    ///   NSTextView binds both to the same `insertNewline:`.
    /// - Control-Return is `insertLineBreak:`, which inserts U+2028.
    /// - A SwiftUI `onKeyPress` handler runs before the input method sees the
    ///   key, so without the marked-text check, Return would send a draft
    ///   whose last word was still being composed.
    nonisolated static func returnAction(
        modifiers: EventModifiers, hasMarkedText: Bool
    ) -> ReturnAction {
        if hasMarkedText { return .passToSystem }
        if !modifiers.isDisjoint(with: [.shift, .option, .control]) { return .insertNewline }
        return .send
    }

    /// The text a draft sends, or "" for nothing to send. Outer whitespace is
    /// trimmed. Every line ending becomes `\n`, so the agent never receives
    /// U+2028/U+2029 (pasted text, or a line break inserted some other way)
    /// or a carriage return.
    nonisolated static func outgoingText(_ draft: String) -> String {
        draft
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

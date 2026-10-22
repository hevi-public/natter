import NatterProtocol
import SwiftUI

/// The message field's three decisions (natter#147, natter#240), pure so they
/// can be tested without a key event: what a Return press does, what text a
/// draft sends, and which of the chat's messages Up and Down recall.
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

    /// Up or Down in the message field (natter#240).
    enum RecallDirection: Equatable {
        /// Up: from an empty field, the newest message; otherwise one older.
        case older
        /// Down: one newer. Past the newest message, the field is cleared.
        case newer
    }

    /// Up and Down recall this chat's own user messages, as a shell's history
    /// does (natter#240). Once the field's text differs from the recalled
    /// message, browsing ends and Up and Down move the caret again.
    struct Recall: Equatable {
        /// The field's text after the key.
        let draft: String
        /// Which of the messages recall offers, oldest first, the field shows;
        /// nil when it is not browsing. With spoken messages left out, it
        /// indexes the typed ones only.
        let browsing: Int?
    }

    /// What an Up or Down press does: the new draft and browsing position, or
    /// nil when the key passes to the text system. Only Shift, Option, Command
    /// and Control pass a key by modifier (arrow keys may carry other flags:
    /// see the NatterApp README). Browsing is judged by the text: an edit, or a
    /// position the chat no longer has, ends it.
    ///
    /// `includeSpoken` is `AppPreferences.recallIncludesSpoken` (owner,
    /// 2026-10-11). When false, a turn whose `origin` is `.spoken` is skipped.
    /// A turn with no origin (saved before natter#250 recorded one, or an origin
    /// this build does not know) counts as typed and stays: nothing says it was
    /// spoken, and dropping it would hide typed history too.
    nonisolated static func recall(
        _ direction: RecallDirection, modifiers: EventModifiers, hasMarkedText: Bool,
        draft: String, transcript: [ChatTurn], browsing: Int?, includeSpoken: Bool
    ) -> Recall? {
        if hasMarkedText { return nil }
        if !modifiers.isDisjoint(with: [.shift, .option, .command, .control]) { return nil }
        let messages = transcript
            .filter { $0.role == .user && (includeSpoken || $0.origin != .spoken) }
            .map(\.text)
        let shown: Int? = browsing.flatMap { index in
            guard messages.indices.contains(index), messages[index] == draft else { return nil }
            return index
        }
        if let index = shown {
            switch direction {
            case .older:
                // At the oldest message Up does nothing, but the key is still
                // taken, or NSTextView would move the caret instead.
                guard index > 0 else { return Recall(draft: draft, browsing: index) }
                return Recall(draft: messages[index - 1], browsing: index - 1)
            case .newer:
                if index == messages.count - 1 { return Recall(draft: "", browsing: nil) }
                return Recall(draft: messages[index + 1], browsing: index + 1)
            }
        }
        // Empty means no characters at all: a newline leaves Up to move the caret.
        guard direction == .older, draft.isEmpty, let newest = messages.indices.last else { return nil }
        return Recall(draft: messages[newest], browsing: newest)
    }
}

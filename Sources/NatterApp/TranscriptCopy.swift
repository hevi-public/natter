import AppKit
import NatterProtocol
import SwiftUI

/// What copying a message, or a whole conversation, puts on the pasteboard
/// (natter#242).
///
/// Every copy goes through `text(of:)`: a message's copy button uses it directly,
/// and Copy Conversation builds `markdown(_:)` on it. So a later change that drops
/// `<say>…</say>` spoken-only sections from copies is one edit here, and nowhere
/// else.
enum TranscriptCopy {
    /// The text a turn copies as, or nil when it has nothing to copy. A notice is
    /// natter's own status line, not something the conversation said. A turn with
    /// no text is a reply that has not started yet: left out here, it cannot leave
    /// a label with nothing after it in a copy. A user's and an assistant's turn
    /// otherwise copy as they are, Markdown included, so a reply pasted elsewhere
    /// keeps its links and lists.
    static func text(of turn: ChatTurn) -> String? {
        switch turn.role {
        case .user, .assistant:
            return turn.text.isEmpty ? nil : turn.text
        case .notice:
            return nil
        }
    }

    /// The conversation as Markdown: each user turn under `**You:**`, each
    /// assistant turn under `**Natter:**`, one blank line between turns. The
    /// notices and the turns with no text are left out (`text(of:)`). A turn keeps
    /// its own line breaks, because the blank line is what separates one turn from
    /// the next.
    static func markdown(_ turns: [ChatTurn]) -> String {
        turns.compactMap { turn -> String? in
            guard let text = text(of: turn), let label = label(of: turn.role) else { return nil }
            return "\(label) \(text)"
        }
        .joined(separator: "\n\n")
    }

    /// Whether Copy Conversation has anything to copy. The menu item is enabled
    /// exactly when `markdown(_:)` is not empty, which is when some turn has text
    /// to copy. A conversation of notices, or of replies that have not started,
    /// has nothing, and copying nothing would only clear the clipboard.
    static func canCopy(_ turns: [ChatTurn]) -> Bool {
        turns.contains { text(of: $0) != nil }
    }

    /// The one writer of the pasteboard for a copy. Plain text, so a paste lands
    /// as text and not as a rich-text attachment. An empty copy is refused, so a
    /// reply that has not started yet cannot wipe what the user had copied.
    @MainActor
    static func copyToPasteboard(_ text: String) {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private static func label(of role: ChatTurn.Role) -> String? {
        switch role {
        case .user:
            return "**You:**"
        case .assistant:
            return "**Natter:**"
        case .notice:
            return nil
        }
    }
}

/// The transcript of the window that has focus, for the Edit menu's Copy
/// Conversation (natter#242). `ChatView` sets it; nil when no conversation is
/// shown, which disables the item. A classic key rather than `@Entry`: the macro
/// needs a compiler plugin, which CONVENTIONS §4 rules out.
private struct ConversationTurnsKey: FocusedValueKey {
    typealias Value = [ChatTurn]
}

extension FocusedValues {
    var conversationTurns: [ChatTurn]? {
        get { self[ConversationTurnsKey.self] }
        set { self[ConversationTurnsKey.self] = newValue }
    }
}

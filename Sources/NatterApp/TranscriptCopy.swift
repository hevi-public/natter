import AppKit
import NatterProtocol
import NatterSpeech

/// What copying a message, or a whole conversation, puts on the pasteboard
/// (natter#242).
///
/// Every copy goes through `text(of:)`: a message's copy button uses it directly,
/// and Copy Conversation builds `markdown(_:)` on it. That is where a reply's
/// `<say>…</say>` spoken-only sections are dropped (ADR 0021), and nowhere else.
enum TranscriptCopy {
    /// The text a turn copies as, or nil when it has nothing to copy. A notice is
    /// natter's own status line, not something the conversation said. A turn with
    /// no text is a reply that has not started yet: left out here, it cannot leave
    /// a label with nothing after it in a copy. A user's turn otherwise copies as
    /// it is. An assistant's copies as its bubble shows it, `ReplySay(_:isComplete:).shown`:
    /// its Markdown, so a reply pasted elsewhere keeps its links and lists, but not
    /// its `<say>…</say>` sections, which are spoken and never shown (ADR 0021). A
    /// reply with nothing but blanks left once they are out is left out like one
    /// with no text, so a reply that was only spoken leaves no label behind.
    static func text(of turn: ChatTurn) -> String? {
        switch turn.role {
        case .user:
            return turn.text.isEmpty ? nil : turn.text
        case .assistant:
            let shown = ReplySay(turn.text, isComplete: turn.isComplete).shown
            return shown.allSatisfy(\.isWhitespace) ? nil : shown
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

    /// Whether Copy Conversation has anything to copy. It is asked each time the
    /// chat view is rebuilt, which is on every streamed token, so it must not build
    /// the Markdown to answer.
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

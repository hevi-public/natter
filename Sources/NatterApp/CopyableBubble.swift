import NatterProtocol
import SwiftUI

/// A message bubble with its copy control (natter#242). The control is an overlay
/// on the bubble, not part of its layout, so hovering changes no size: the
/// transcript's follow rule reads the rows' heights (`TranscriptViewKit`), and a
/// row that grew under the pointer would move the scroll position.
struct CopyableBubble<Bubble: View>: View {
    let turn: ChatTurn
    /// A user's bubble sits on the accent colour, where a secondary tint is grey
    /// on blue, so its icon is light instead.
    let onAccent: Bool
    private let bubble: Bubble

    @State private var isHovering = false
    /// Bumped on each copy, which restarts the checkmark's timer.
    @State private var copies = 0
    @State private var showsCheckmark = false

    init(turn: ChatTurn, onAccent: Bool, @ViewBuilder bubble: () -> Bubble) {
        self.turn = turn
        self.onAccent = onAccent
        self.bubble = bubble()
    }

    /// What a copy of this turn puts on the pasteboard, or nil when there is
    /// nothing to copy (`TranscriptCopy.text(of:)`): then there is no control and
    /// no context-menu item.
    private var copyText: String? {
        TranscriptCopy.text(of: turn)
    }

    var body: some View {
        bubble
            .overlay(alignment: .topTrailing) {
                if copyText != nil {
                    copyButton
                }
            }
            .onHover { isHovering = $0 }
            // Named apart from the system's Copy, which is also offered over selected text.
            .contextMenu {
                if copyText != nil {
                    Button("Copy Message", action: copy)
                }
            }
            // The checkmark lasts 1.5 s after the last copy. `.task(id:)` cancels
            // the previous timer when a second copy starts or the row goes, so an
            // earlier timer cannot clear the checkmark early.
            .task(id: copies) {
                guard copies > 0 else { return }
                showsCheckmark = true
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                showsCheckmark = false
            }
    }

    /// Visible only while the pointer is over the bubble. `allowsHitTesting`
    /// keeps the invisible button from taking clicks or the start of a selection,
    /// and `accessibilityHidden` keeps VoiceOver from landing on a control it
    /// cannot see; the context-menu Copy is the accessible route.
    private var copyButton: some View {
        Button(action: copy) {
            Image(systemName: showsCheckmark ? "checkmark" : "doc.on.doc")
                .font(.callout.weight(.medium))
                .foregroundStyle(onAccent ? Color.white.opacity(0.9) : Color.secondary)
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.borderless)
        .help("Copy this message")
        .padding(4)
        .opacity(isHovering ? 1 : 0)
        .allowsHitTesting(isHovering)
        .accessibilityHidden(!isHovering)
        .animation(.easeOut(duration: 0.12), value: isHovering)
    }

    private func copy() {
        guard let text = copyText else { return }
        TranscriptCopy.copyToPasteboard(text)
        copies += 1
    }
}

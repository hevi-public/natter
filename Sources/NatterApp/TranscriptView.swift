import SwiftUI
import NatterClient
import NatterProtocol
import TranscriptViewKit

// The transcript (plan §3 PR 7.3) — moved from ChatView.swift as an
// extension. The scroll view's own FOLLOW/UNPIN modifier stack (the #31
// rules) moved OUT of this app entirely, into `TranscriptViewKit`, so
// `LayoutLoopProbe` composes the exact same view instead of a hand-maintained
// mirror of it; what stays here is what is specific to a chat transcript —
// turning a `ChatTurn` into a bubble or a notice.
extension ChatView {
    /// `found` is the open search (natter#244): the bubbles of the matching
    /// turns are outlined, and `find.jump` is a request to scroll to one,
    /// which the kit acts on as a user's scroll (its JUMP rule).
    func transcriptScrollView(found: TranscriptSearch.Found) -> some View {
        TranscriptViewKit.TranscriptView(
            transcript: viewModel.transcript,
            onRenderPass: { viewModel.noteRenderPass() },
            scrollRequest: find.jump.map {
                TranscriptViewKit.TranscriptScrollRequest(id: $0.id, anchor: .center, token: $0.token)
            },
            rowContent: { turn, maxBubbleWidth in
                turnRow(turn, maxBubbleWidth: maxBubbleWidth, mark: found.mark(for: turn.id))
            }
        )
    }

    @ViewBuilder
    private func turnRow(_ turn: ChatTurn, maxBubbleWidth: CGFloat, mark: TranscriptSearch.Mark) -> some View {
        switch turn.role {
        case .user:
            HStack {
                Spacer(minLength: 32)
                copyable(turn, maxWidth: maxBubbleWidth) { bubble(style: .user, mark: mark) { Text(turn.text) } }
            }
        case .assistant:
            assistantRow(turn, maxBubbleWidth: maxBubbleWidth, mark: mark)
        case .notice:
            HStack {
                Spacer()
                noticeLabel(turn.text)
                Spacer()
            }
        }
    }

    /// A message's bubble with its copy control (natter#242), sized to its row: a
    /// user's hugs the trailing edge and an assistant's the leading one.
    private func copyable<Content: View>(
        _ turn: ChatTurn, maxWidth: CGFloat, @ViewBuilder content: () -> Content
    ) -> some View {
        CopyableBubble(turn: turn, onAccent: turn.role == .user, bubble: content)
            .frame(maxWidth: maxWidth, alignment: turn.role == .user ? .trailing : .leading)
    }

    /// The one bubble that reads Markdown (natter#188): a reply has links, lists
    /// and code in it; what the user said and what natter says about itself stay
    /// the text they were. A reply with nothing to show, one that is only
    /// `<say>…</say>` (spoken, never shown; ADR 0021) or has only begun one, has
    /// no bubble, rather than an empty one.
    @ViewBuilder
    private func assistantRow(
        _ turn: ChatTurn, maxBubbleWidth: CGFloat, mark: TranscriptSearch.Mark
    ) -> some View {
        if !ReplyMarkdownCache.shared.segments(for: turn.text, isComplete: turn.isComplete).isEmpty {
            HStack {
                copyable(turn, maxWidth: maxBubbleWidth) {
                    bubble(style: .assistant, mark: mark) {
                        AssistantReplyView(text: turn.text, speaking: speaking(in: turn), isComplete: turn.isComplete).equatable()
                    }
                }
                Spacer(minLength: 32)
            }
        }
    }

    /// The raw range of `turn` being read aloud, or nil for every other row
    /// (natter#135). No scrolling: if the row is off-screen it is lit off-screen.
    private func speaking(in turn: ChatTurn) -> Range<Int>? {
        guard let chunk = viewModel.speakingChunk, chunk.turnID == turn.id else { return nil }
        return chunk.range
    }

    private enum BubbleStyle { case user, assistant }

    private func bubble<Content: View>(
        style: BubbleStyle, mark: TranscriptSearch.Mark, @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .font(.body)
            .foregroundStyle(style == .user ? .white : .primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background {
                let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                switch style {
                case .user:
                    shape.fill(
                        LinearGradient(
                            colors: [Color.accentColor, Color.accentColor.opacity(0.78)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                case .assistant:
                    shape.fill(.regularMaterial)
                }
            }
            .overlay { searchOutline(style: style, mark: mark) }
            .textSelection(.enabled)
    }

    /// The outline of a bubble that matches the open search (natter#244): subtle
    /// for a match, stronger for the current one. Always present and only its
    /// colour and width change, so a mark neither adds a view to the row nor
    /// changes its size: an overlay takes its parent's size and adds none (the
    /// laid-out size of a bubble, marked and not, is measured to be the same,
    /// NatterApp's README). Drawn inside the bubble (`strokeBorder`) so the
    /// scroll view cannot clip it at an edge, and out of hit testing so it takes
    /// no drag or link click from the text. A user's bubble is the accent colour
    /// itself, where an accent outline would vanish, so its outline is the
    /// window's text colour (black in light, white in dark): white was seen to
    /// disappear against a light window, where the bubble's edge meets it.
    private func searchOutline(style: BubbleStyle, mark: TranscriptSearch.Mark) -> some View {
        let color: Color = switch (style, mark) {
        case (_, .none): .clear
        case (.assistant, .match): Color.accentColor.opacity(0.45)
        case (.assistant, .current): Color.accentColor
        case (.user, .match): Color.primary.opacity(0.4)
        case (.user, .current): Color.primary
        }
        return RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(color, lineWidth: mark == .current ? 2.5 : 1.5)
            .allowsHitTesting(false)
    }

    private func noticeLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.thinMaterial, in: Capsule())
    }
}

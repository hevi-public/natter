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
    var transcriptScrollView: some View {
        TranscriptViewKit.TranscriptView(
            transcript: viewModel.transcript,
            onRenderPass: { viewModel.noteRenderPass() },
            rowContent: turnRow
        )
    }

    @ViewBuilder
    private func turnRow(_ turn: ChatTurn, maxBubbleWidth: CGFloat) -> some View {
        switch turn.role {
        case .user:
            HStack {
                Spacer(minLength: 32)
                bubble(style: .user) { Text(turn.text) }
                    .frame(maxWidth: maxBubbleWidth, alignment: .trailing)
            }
        case .assistant:
            assistantRow(turn, maxBubbleWidth: maxBubbleWidth)
        case .notice:
            HStack {
                Spacer()
                noticeLabel(turn.text)
                Spacer()
            }
        }
    }

    /// The one bubble that reads Markdown (natter#188): a reply has links, lists
    /// and code in it; what the user said and what natter says about itself stay
    /// the text they were. A reply with nothing to show, one that is only
    /// `<say>…</say>` (spoken, never shown; ADR 0021) or has only begun one, has
    /// no bubble, rather than an empty one.
    @ViewBuilder
    private func assistantRow(_ turn: ChatTurn, maxBubbleWidth: CGFloat) -> some View {
        if !ReplyMarkdownCache.shared.segments(for: turn.text).isEmpty {
            HStack {
                bubble(style: .assistant) {
                    AssistantReplyView(text: turn.text, speaking: speaking(in: turn)).equatable()
                }
                    .frame(maxWidth: maxBubbleWidth, alignment: .leading)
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

    private func bubble<Content: View>(style: BubbleStyle, @ViewBuilder content: () -> Content) -> some View {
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
            .textSelection(.enabled)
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

import SwiftUI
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
                bubble(turn.text, style: .user)
                    .frame(maxWidth: maxBubbleWidth, alignment: .trailing)
            }
        case .assistant:
            HStack {
                bubble(turn.text, style: .assistant)
                    .frame(maxWidth: maxBubbleWidth, alignment: .leading)
                Spacer(minLength: 32)
            }
        case .notice:
            HStack {
                Spacer()
                noticeLabel(turn.text)
                Spacer()
            }
        }
    }

    private enum BubbleStyle { case user, assistant }

    private func bubble(_ text: String, style: BubbleStyle) -> some View {
        Text(text)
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

import SwiftUI

// StatusCapsule (plan §3 PR 7.3) — moved verbatim from ChatView.swift as an
// extension: every member here reads only `viewModel`/`micMode`, so nothing
// needed to become a binding.
extension ChatView {
    var statusRow: some View {
        HStack {
            statusCapsule
            Spacer()
        }
    }

    private var statusCapsule: some View {
        HStack(spacing: 6) {
            statusIcon
            Text(statusLabel)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(statusForeground)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassEffect(statusGlass, in: Capsule())
    }

    @ViewBuilder
    private var statusIcon: some View {
        if awaitingApproval, !isFailed {
            Image(systemName: "lock.badge.clock")
                .symbolEffect(.pulse, options: .repeating)
        } else {
            pipelineStatusIcon
        }
    }

    @ViewBuilder
    private var pipelineStatusIcon: some View {
        switch viewModel.status {
        case .idle:
            Image(systemName: "moon.zzz")
        case .starting, .installing, .thinking:
            ProgressView()
                .controlSize(.small)
        case .listening:
            Image(systemName: "waveform")
                .symbolEffect(.variableColor.iterative, options: .repeating)
        case .speaking:
            Image(systemName: "waveform.circle.fill")
                .symbolEffect(.pulse, options: .repeating)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
        }
    }

    private var awaitingApproval: Bool { !viewModel.pendingApprovals.isEmpty }

    private var statusForeground: Color {
        switch viewModel.status {
        case .failed: return .red
        default: return awaitingApproval ? .primary : .secondary
        }
    }

    private var statusGlass: Glass {
        if awaitingApproval, !isFailed { return .regular.tint(.orange.opacity(0.35)) }
        switch viewModel.status {
        case .failed: return .regular.tint(.red.opacity(0.35))
        case .listening: return .regular.tint(.green.opacity(0.25))
        case .speaking: return .regular.tint(.blue.opacity(0.25))
        default: return .regular
        }
    }

    private var isFailed: Bool {
        if case .failed = viewModel.status { return true }
        return false
    }

    private var statusLabel: String {
        // The claude turn is parked on the answer — say so instead of
        // "Thinking…", which reads as "nothing is needed from you".
        if awaitingApproval, !isFailed {
            let count = viewModel.pendingApprovals.count
            return count > 1 ? "Waiting for your approval (\(count))" : "Waiting for your approval"
        }
        switch viewModel.status {
        case .idle: return "Idle"
        case .starting: return "Starting…"
        case .installing(let detail): return detail.message
        case .listening:
            guard !micMode.isGated || viewModel.micOpen else {
                // EmptyTranscriptView.howToTalk repeats the tails of these two
                // phrases. They are copied, not shared, because the contexts
                // differ, so a change to one should change both.
                return micMode.isHoldToTalk
                    ? "Mic off — hold Space to talk"
                    : "Mic muted — press Space or the stem to talk"
            }
            return "Listening"
        case .thinking:
            return viewModel.bargeIn == .off ? "Thinking… — mic ignored" : "Thinking…"
        case .speaking:
            // Without this the muted mic reads as a bug ("it stopped hearing
            // me") rather than the setting the user chose.
            return viewModel.bargeIn == .off ? "Speaking — mic paused" : "Speaking"
        case .failed(let failure): return "Failed: \(failure.message)"
        }
    }
}

import NatterProtocol
import NatterStyle
import SwiftUI

// StatusCapsule (plan §3 PR 7.3) — moved verbatim from ChatView.swift as an
// extension: every member here reads only `viewModel`/`micMode`, so nothing
// needed to become a binding.
//
// Since ADR 0022 (2026-10-10) this file decides WHICH status the capsule shows
// (`statusKind`, and the label text) and NatterStyle decides how that status
// LOOKS: its glass tint, text colour, icon and effect, shape and padding. The
// look is unchanged: the same modifier chain, with the same values, read from one
// table instead of three `switch`es here (scratch before/after render in the PR
// that moved it, light and dark, every status).
extension ChatView {
    var statusRow: some View {
        HStack {
            statusCapsule
            Spacer()
        }
    }

    private var statusCapsule: some View {
        HStack(spacing: 6) {
            // One view per look: a change of look REPLACES the icon, as the old per-case
            // branches did, and only the three busy statuses share one spinner. Without the
            // id, speaking and waiting-for-approval (both `pulse`), and idle and failed (no
            // effect), would update one view in place, and the icon would no longer cross-fade
            // when an approval arrives while Claude speaks (ChatView animates on the approvals).
            statusIcon
                .id(statusKind)
            Text(statusLabel)
                // TODO(style-roles): fonts are not tokenised yet (audit F15: status
                // `.callout`, card title `.callout.semibold`, the rest `.caption`).
                // The font stays at the text, not on the container: a container font
                // would also resize the icon.
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        // TODO(style-roles): what is still inconsistent in this look is pinned where the table
        // is, in NatterStyle, not here: a failed capsule is red text on red glass (audit F8),
        // and caution is 0.35 on this chip but 0.22 on the approval card.
        .natterStyle(.status(statusKind))
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch statusKind.icon {
        case .progress:
            ProgressView()
                .controlSize(.small)
        case .symbol(let concept, let effect):
            Image(concept: concept)
                .natterSymbolEffect(effect)
        }
    }

    private var awaitingApproval: Bool { !viewModel.pendingApprovals.isEmpty }

    private var statusKind: StatusKind {
        Self.statusKind(for: viewModel.status, awaitingApproval: awaitingApproval)
    }

    /// Which look the capsule takes. A failed turn wins over everything, and a turn parked
    /// on an approval wins over the rest of the pipeline's statuses: "Thinking…" would read
    /// as "nothing is needed from you". The label follows this same kind (`statusText`), so
    /// the words and the look share one precedence and cannot drift apart.
    nonisolated static func statusKind(for status: ChatStatus, awaitingApproval: Bool) -> StatusKind {
        if case .failed = status { return .failed }
        if awaitingApproval { return .awaitingApproval }
        switch status {
        case .idle: return .idle
        case .starting, .installing, .thinking: return .busy
        case .listening: return .listening
        case .speaking: return .speaking
        case .failed: return .failed
        }
    }

    private var statusLabel: String {
        Self.statusText(
            for: viewModel.status, kind: statusKind, waiting: viewModel.pendingApprovals.count,
            micMode: micMode, micOpen: viewModel.micOpen, bargeIn: viewModel.bargeIn)
    }

    /// The words under the look. They follow `kind`, never a copy of its precedence: the label
    /// is the waiting text exactly when the look is `.awaitingApproval`, whatever `waiting`
    /// says. (It used to repeat "failed beats a waiting approval" by hand, which a change to
    /// one copy could have left disagreeing with the other.) Pure, so it is tested.
    nonisolated static func statusText(
        for status: ChatStatus, kind: StatusKind, waiting: Int,
        micMode: MicMode, micOpen: Bool, bargeIn: BargeInMode
    ) -> String {
        // The claude turn is parked on the answer — say so instead of
        // "Thinking…", which reads as "nothing is needed from you".
        if kind == .awaitingApproval {
            return waiting > 1 ? "Waiting for your approval (\(waiting))" : "Waiting for your approval"
        }
        switch status {
        case .idle: return "Idle"
        case .starting: return "Starting…"
        case .installing(let detail): return detail.message
        case .listening:
            guard !micMode.isGated || micOpen else {
                // EmptyTranscriptView.howToTalk repeats the tails of these two
                // phrases. They are copied, not shared, because the contexts
                // differ, so a change to one should change both.
                return micMode.isHoldToTalk
                    ? "Mic off — hold Space to talk"
                    : "Mic muted — press Space or the stem to talk"
            }
            return "Listening"
        case .thinking:
            return bargeIn == .off ? "Thinking… — mic ignored" : "Thinking…"
        case .speaking:
            // Without this the muted mic reads as a bug ("it stopped hearing
            // me") rather than the setting the user chose.
            return bargeIn == .off ? "Speaking — mic paused" : "Speaking"
        case .failed(let failure): return "Failed: \(failure.message)"
        }
    }
}

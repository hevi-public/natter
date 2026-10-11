import NatterProtocol
import NatterStyle
import SwiftUI

// StatusCapsule (plan §3 PR 7.3) — moved verbatim from ChatView.swift as an
// extension: every member here reads only `viewModel`/`micMode`, so nothing
// needed to become a binding.
//
// Since ADR 0022 (2026-10-10) this file decides WHICH status the capsule shows
// (`statusKind`, and the label text) and NatterStyle decides how that status
// LOOKS: its glass tint, text colour, icon and effect, shape and padding. Moving
// it there changed nothing visible: the same modifier chain, with the same values,
// read from one table instead of three `switch`es here. Iteration 2 (2026-10-10)
// then changed two looks on purpose: a failed capsule's text is primary with only
// its icon red (audit F8: red on red glass was about 3.5:1), and thinking has a
// purple tint of its own where starting and installing stay plain glass.
extension ChatView {
    var statusRow: some View {
        HStack {
            statusCapsule
            Spacer()
        }
    }

    private var statusCapsule: some View {
        HStack(spacing: 6) {
            // One view per distinct icon: a change of look REPLACES the icon, as the old per-case
            // branches did, and the looks that share an icon (starting, installing and
            // thinking: one spinner) share one view. Without the id, speaking and
            // waiting-for-approval (both `pulse`), and idle and failed (no effect), would update
            // one view in place, and the icon would no longer cross-fade when an approval arrives
            // while Claude speaks (ChatView animates on the approvals). Keyed on the icon and not
            // on the kind, so a new kind that reuses an icon (thinking reuses the spinner) does
            // not change which transitions cross-fade. The icon's own colour (a failed capsule's
            // red) goes inside the id and never on the capsule, which must not be replaced.
            statusIcon
                .natterStatusIconStyle(statusKind)
                .id(statusKind.icon)
            Text(statusLabel)
                // TODO(style-roles): fonts are not tokenised yet (audit F15: status
                // `.callout`, card title `.callout.semibold`, the rest `.caption`).
                // The font stays at the text, not on the container: a container font
                // would also resize the icon.
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
        }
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
        case .starting, .installing: return .busy
        case .thinking: return .thinking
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

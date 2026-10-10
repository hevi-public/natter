import SwiftUI
import NatterProtocol
import NatterStyle

/// The pending tool-permission ask, pinned above the status row (plan §3 PR
/// 7.3 — moved verbatim from `ChatView.approvalCard(_:queued:)`, now its own
/// view since it needs nothing from `ChatView` beyond the ask, the queue
/// depth and the environment's `AppModel`).
///
/// Pinned, not inline in the transcript: the claude turn is PARKED on this
/// answer, so the prompt must not be scrollable away — and it has to still be
/// obvious to someone who walked off and came back. The transcript records
/// the outcome as a notice turn.
///
/// Since ADR 0022 (2026-10-10) the card's glass, its caution tint, its buttons'
/// emphasis and symbols, its header icon and its "+N more" badge come from NatterStyle.
/// Moving it there changed nothing; iteration 2 (2026-10-10) then changed the look on
/// purpose: the canonical soft tint, a symbol on each button, a hint that reads, and the
/// badge. What each button DOES is still decided here and nowhere else.
struct ApprovalCardView: View {
    @EnvironmentObject private var model: AppModel

    let ask: PermissionAsk
    let queued: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(concept: .approvalPending)
                    .foregroundStyle(Intent.caution.color)
                Text("\(ask.friendlyName) needs your approval")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                if queued > 0 {
                    Text("+\(queued) more")
                        .font(.caption)
                        .natterStyle(.badge)
                }
            }
            Text(ask.inputSummary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                // Each symbol is a concept (ADR 0022, F9): a check for the one request, the
                // allowed shield for a standing allowance, the denied shield for Deny.
                Button {
                    model.decide(ask, .allowOnce)
                } label: {
                    Label("Allow once", concept: .allowOnce)
                }
                .natterStyle(.action, .primary, .prominent)
                Button {
                    model.decide(ask, .allowAlways)
                } label: {
                    Label("Always allow", concept: .approvalAllowed)
                }
                .natterStyle(.action, .glass)
                Button {
                    model.decide(ask, .deny)
                } label: {
                    Label("Deny", concept: .approvalDenied)
                }
                .natterStyle(.action, .destructive, .glass)
                Spacer()
                // TODO(style-roles): fonts and the text hierarchy are not tokenised yet
                // (audit F15), here and above.
                Text("or say “yes” / “no”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .natterStyle(.card, .caution)
    }
}

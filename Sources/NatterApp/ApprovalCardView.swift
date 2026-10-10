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
/// emphasis and its icon come from NatterStyle; the look is unchanged (scratch
/// before/after render in the PR that moved it). What each button DOES is still
/// decided here and nowhere else.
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
                        .foregroundStyle(.secondary)
                }
            }
            Text(ask.inputSummary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                // TODO(style-roles): the three buttons have no symbols (audit F9 suggests
                // checkmark, checkmark.shield and xmark); iteration 2 adds the concepts.
                Button("Allow once") { model.decide(ask, .allowOnce) }
                    .natterStyle(.action, .primary, .prominent)
                Button("Always allow") { model.decide(ask, .allowAlways) }
                    .natterStyle(.action, .glass)
                Button("Deny") { model.decide(ask, .deny) }
                    .natterStyle(.action, .destructive, .glass)
                Spacer()
                // TODO(style-roles): `.tertiary` caption fails contrast in light, about
                // 2.2:1 (audit F9); iteration 2 takes `.secondary`. Fonts and the text
                // hierarchy are not tokenised yet (audit F15), here and above.
                Text("or say “yes” / “no”")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        // TODO(style-roles): the card's caution tint is 0.22 where the status chip's is
        // 0.35 (NatterStyle's `TintScale` pins it as `.legacySoft`); iteration 2 takes
        // the canonical `.soft` (0.25), a visible change with its own render.
        .natterStyle(.card, .caution)
    }
}

import SwiftUI
import NatterProtocol
import NatterAppModel

/// The pending tool-permission ask, pinned above the status row (plan §3 PR
/// 7.3 — moved verbatim from `ChatView.approvalCard(_:queued:)`, now its own
/// view since it needs nothing from `ChatView` beyond the ask, the queue
/// depth and the environment's `AppModel`).
///
/// Pinned, not inline in the transcript: the claude turn is PARKED on this
/// answer, so the prompt must not be scrollable away — and it has to still be
/// obvious to someone who walked off and came back. The transcript records
/// the outcome as a notice turn.
struct ApprovalCardView: View {
    @EnvironmentObject private var model: AppModel

    let ask: PermissionAsk
    let queued: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "lock.badge.clock")
                    .foregroundStyle(.orange)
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
                Button("Allow once") { model.decide(ask, .allowOnce) }
                    .buttonStyle(.glassProminent)
                Button("Always allow") { model.decide(ask, .allowAlways) }
                    .buttonStyle(.glass)
                Button("Deny") { model.decide(ask, .deny) }
                    .buttonStyle(.glass)
                    .tint(.red)
                Spacer()
                Text("or say “yes” / “no”")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(
            .regular.tint(.orange.opacity(0.22)),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }
}

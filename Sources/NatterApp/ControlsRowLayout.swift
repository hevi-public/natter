import SwiftUI

// The controls row's arrangement (natter#246, #187; Sources/NatterApp/README.md,
// "As implemented 2026-10-10"). Three children: the action buttons, the quick-
// config pickers, the folder chip. They share one row when all three fit at
// their ideal width; when they do not, the pickers drop to a second row and the
// chip stays with the buttons, so the first row is all glass and the second is
// all menus.
//
// A `Layout` rather than a `ViewThatFits` over whole rows, on purpose: each
// `ViewThatFits` child is its own subtree, so a switch would tear the Talk
// button down and rebuild it, and a hold-to-talk press under way when that
// happens would lose its `onEnded` (the label narrows when pressed, which can
// itself push the row over a threshold; argued from how SwiftUI treats a
// cancelled gesture, not reproduced). Here the children are the same views
// either way; only where they are placed changes.

/// Which way the controls row is arranged. A pure function of the widths, so
/// the rule is tested without a window (`ControlsRowArrangementTests`).
enum ControlsRowArrangement: Equatable {
    /// `[actions] ····· [pickers] [folder]`
    case oneRow
    /// `[actions] ····· [folder]`, then `[pickers]` beneath.
    case twoRows

    /// One row exactly when the three fit side by side with `spacing` between
    /// them. `available == nil` is the ideal-size query ("no limit"), which is
    /// the full-width, one-row look.
    static func choose(
        actionsWidth: CGFloat, pickersWidth: CGFloat, folderWidth: CGFloat,
        spacing: CGFloat, available: CGFloat?
    ) -> ControlsRowArrangement {
        guard let available else { return .oneRow }
        let needed = actionsWidth + spacing + pickersWidth + spacing + folderWidth
        return needed <= available ? .oneRow : .twoRows
    }
}

/// Subviews, in order: the actions, the pickers, the folder chip. The pickers
/// are asked for their ideal (labelled) width to decide, then given the width
/// they will really have, so the `ViewThatFits` inside them picks the labelled
/// or the icon-only form.
struct ControlsRowLayout: Layout {
    /// Gap between neighbours on one row.
    var spacing: CGFloat = 8
    /// Gap between the two rows. Wider than the glass container's merge
    /// distance (8, `ControlsBar.swift`), so chips on different rows never merge.
    var rowSpacing: CGFloat = 10
    /// Far under a pixel, far over a floating-point sum's error.
    static let roundingSlack: CGFloat = 0.01

    private struct Plan {
        var size: CGSize
        /// Origin-relative, in subview order.
        var frames: [CGRect]
        /// What each subview was measured with. It is placed with the same
        /// proposal, not with the size it reported: an `HStack` offered exactly
        /// its own ideal width can come back narrower and squeeze its labels
        /// ("Hold to T…"), where the same stack offered the unspecified
        /// proposal, or the wider one it was measured with, does not.
        var proposals: [ProposedViewSize]
    }

    /// One computation for both sizing and placing, so the two cannot drift.
    private func plan(_ subviews: Subviews, width: CGFloat?) -> Plan {
        guard subviews.count == 3 else { return Plan(size: .zero, frames: [], proposals: []) }
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        let available = width.flatMap { $0.isFinite ? $0 : nil }
        let arrangement = ControlsRowArrangement.choose(
            actionsWidth: ideal[0].width, pickersWidth: ideal[1].width, folderWidth: ideal[2].width,
            spacing: spacing, available: available)

        switch arrangement {
        case .oneRow:
            let needed = ideal.reduce(0) { $0 + $1.width } + 2 * spacing
            // Fills the width it is offered, like the `Spacer` row it replaces.
            let rowWidth = max(available ?? needed, needed)
            let rowHeight = ideal.map(\.height).max() ?? 0
            func centred(_ size: CGSize, x: CGFloat) -> CGRect {
                CGRect(x: x, y: (rowHeight - size.height) / 2, width: size.width, height: size.height)
            }
            let folder = centred(ideal[2], x: rowWidth - ideal[2].width)
            let pickers = centred(ideal[1], x: folder.minX - spacing - ideal[1].width)
            return Plan(
                size: CGSize(width: rowWidth, height: rowHeight),
                frames: [centred(ideal[0], x: 0), pickers, folder],
                proposals: Array(repeating: .unspecified, count: 3))

        case .twoRows:
            let offered = available ?? 0   // `nil` chose `.oneRow`
            let rowProposal = ProposedViewSize(width: offered, height: nil)
            let actions = subviews[0].sizeThatFits(rowProposal)
            // The chip takes what the buttons leave, no more than it needs, and
            // shortens its name before anything else gives way.
            let folderRoom = max(0, offered - actions.width - spacing)
            let folderProposal: ProposedViewSize = folderRoom >= ideal[2].width
                ? .unspecified : ProposedViewSize(width: folderRoom, height: nil)
            let folder = subviews[2].sizeThatFits(folderProposal)
            let pickers = subviews[1].sizeThatFits(rowProposal)
            let firstRowHeight = max(actions.height, folder.height)
            // What the rows really need, so a minimum-size query is told the
            // truth rather than 0.
            let needed = max(actions.width + spacing + folder.width, pickers.width)
            // A row of flexible menus that fills `offered` can report it back a
            // rounding error wider: five equal shares of a 560 pt row sum to
            // 560.0000000000001 (measured 2026-12-02, when the Agent menu
            // made five; four shares divided exactly). That is not an overflow.
            let rowWidth = needed > offered + Self.roundingSlack ? needed : offered
            return Plan(
                size: CGSize(width: rowWidth, height: firstRowHeight + rowSpacing + pickers.height),
                frames: [
                    CGRect(x: 0, y: (firstRowHeight - actions.height) / 2,
                           width: actions.width, height: actions.height),
                    CGRect(x: 0, y: firstRowHeight + rowSpacing,
                           width: pickers.width, height: pickers.height),
                    CGRect(x: rowWidth - folder.width, y: (firstRowHeight - folder.height) / 2,
                           width: folder.width, height: folder.height),
                ],
                proposals: [rowProposal, rowProposal, folderProposal])
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        plan(subviews, width: proposal.width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let plan = plan(subviews, width: proposal.width ?? bounds.width)
        for (index, subview) in subviews.enumerated() where index < plan.frames.count {
            // A row that overflows its column is still placed, never dropped.
            subview.place(
                at: CGPoint(x: bounds.minX + plan.frames[index].minX, y: bounds.minY + plan.frames[index].minY),
                proposal: plan.proposals[index])
        }
    }
}

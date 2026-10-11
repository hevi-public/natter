import CoreGraphics
import Testing
@testable import NatterApp

/// natter#246 / #187: the controls row's one-row-or-two decision
/// (`ControlsRowArrangement.choose`), pure, so the rule is pinned without a
/// window. The widths are the measured ones for open mic on 2026-10-10 (the
/// buttons 300 pt, the labelled pickers 869, the folder chip "No Folder" 111),
/// which put the one-row threshold at 1296 pt; the rule does not depend on them.
struct ControlsRowArrangementTests {
    private let actions: CGFloat = 300
    private let pickers: CGFloat = 869
    private let folder: CGFloat = 111
    private let gap: CGFloat = 8

    private func choose(
        available: CGFloat?, actions: CGFloat? = nil, pickers: CGFloat? = nil,
        folder: CGFloat? = nil, gap: CGFloat? = nil
    ) -> ControlsRowArrangement {
        .choose(
            actionsWidth: actions ?? self.actions, pickersWidth: pickers ?? self.pickers,
            folderWidth: folder ?? self.folder, spacing: gap ?? self.gap, available: available)
    }

    @Test("the buttons, pickers and folder chip share a row exactly when all three and their gaps fit")
    func oneRowExactlyWhenAllFit() {
        let needed = actions + gap + pickers + gap + folder
        #expect(needed == 1296)
        #expect(choose(available: needed) == .oneRow, "an exact fit is a fit")
        #expect(choose(available: needed - 0.5) == .twoRows, "any less and the pickers drop")
        #expect(choose(available: needed + 500) == .oneRow, "more room never splits the row")
    }

    @Test("the gaps between the three count toward the width")
    func gapsCount() {
        let widthsOnly = actions + pickers + folder
        #expect(choose(available: widthsOnly, gap: 0) == .oneRow)
        #expect(choose(available: widthsOnly) == .twoRows, "two gaps do not fit in no slack")
        #expect(choose(available: widthsOnly + 2 * gap) == .oneRow)
    }

    @Test("each of the three counts toward the width, the pickers and the chip as much as the buttons")
    func everyWidthCounts() {
        let needed = actions + gap + pickers + gap + folder
        #expect(choose(available: needed, actions: actions + 1) == .twoRows)
        #expect(choose(available: needed, pickers: pickers + 1) == .twoRows)
        #expect(choose(available: needed, folder: folder + 1) == .twoRows)
    }

    @Test("with no width stated, the ideal-size query, the row is one row: the full-width look")
    func noLimitIsOneRow() {
        #expect(choose(available: nil) == .oneRow)
    }

    @Test("with no room at all, the minimum-size query, the pickers drop to their own row")
    func noRoomIsTwoRows() {
        #expect(choose(available: 0) == .twoRows)
    }
}

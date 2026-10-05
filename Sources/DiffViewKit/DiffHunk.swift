import Foundation

/// One titled block of a diff — for an edit, one `old → new` replacement;
/// for `git diff`, one `@@` hunk.
///
/// Moved out of `DiffView.swift` on 2026-10-03 (natter#214), when the
/// SwiftUI view was retired for the canvas `diff` template.
public struct DiffHunk: Identifiable, Equatable, Sendable {
    public let id: Int
    /// Shown above the block when non-nil ("Replacement 2 of 3").
    public let title: String?
    public let lines: [DiffLine]

    public init(id: Int, title: String?, lines: [DiffLine]) {
        self.id = id
        self.title = title
        self.lines = lines
    }
}

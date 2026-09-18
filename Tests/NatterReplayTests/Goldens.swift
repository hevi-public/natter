import Foundation
import NatterTestSupport
import Testing

/// Where the goldens live and how a test compares one.
///
/// `#filePath` rather than a bundle resource deliberately: a golden is a file a
/// person reads in a diff, and `NATTER_UPDATE_GOLDENS=1` has to write the one in
/// the source tree, not a copy in `.build`. It is also how the legacy traces in
/// `docs/traces/` are found — reading the real file means a change to it shows
/// up as a golden diff, which is the point.
enum Goldens {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Goldens", isDirectory: true)

    /// `natter/` — `Tests/NatterReplayTests/Goldens.swift` up three.
    static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The only environment read in this target: the escape hatch that writes a
    /// golden instead of comparing it. Deliberately NOT in
    /// `Sources/NatterTestSupport` — `scripts/check-architecture.py` rule 6
    /// allows `ProcessInfo.environment` in two files under `Sources/Natter*`,
    /// and a test-only seam is no reason to widen that list.
    static var updating: Bool {
        let raw = ProcessInfo.processInfo.environment["NATTER_UPDATE_GOLDENS"]
        return raw != nil && raw != "0" && raw != ""
    }

    static func url(_ name: String) -> URL {
        directory.appendingPathComponent("\(name).golden")
    }

    /// Compares `actual` with `<name>.golden`, writing it when it is missing
    /// and `NATTER_UPDATE_GOLDENS=1` is set. A mismatch fails with a unified
    /// diff (CONVENTIONS.md §6: a golden diff is a behaviour change, argued for
    /// in the PR body and linked to an ADR or issue).
    static func expect(
        _ actual: String, named name: String, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let result = try GoldenFile.check(actual, at: url(name), update: updating)
        #expect(result.ok, Comment(rawValue: result.message), sourceLocation: sourceLocation)
    }
}

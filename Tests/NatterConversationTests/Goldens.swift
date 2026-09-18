import Foundation
import NatterTestSupport
import Testing

/// Where this target's goldens live and how a test compares one. Same shape, and
/// the same reasoning, as `Tests/NatterReplayTests/Goldens.swift`: `#filePath`
/// rather than a bundle resource, because a golden is a file a person reads in a
/// diff and `NATTER_UPDATE_GOLDENS=1` has to write the one in the source tree.
enum Goldens {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Goldens", isDirectory: true)

    /// The only environment read in this target: the escape hatch that writes a
    /// golden instead of comparing it.
    static var updating: Bool {
        let raw = ProcessInfo.processInfo.environment["NATTER_UPDATE_GOLDENS"]
        return raw != nil && raw != "0" && raw != ""
    }

    static func url(_ name: String) -> URL {
        directory.appendingPathComponent("\(name).golden")
    }

    /// Compares `actual` with `<name>.golden`, writing it when it is missing and
    /// `NATTER_UPDATE_GOLDENS=1` is set. A mismatch fails with a unified diff
    /// (CONVENTIONS.md §6).
    static func expect(
        _ actual: String, named name: String, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let result = try GoldenFile.check(actual, at: url(name), update: updating)
        #expect(result.ok, Comment(rawValue: result.message), sourceLocation: sourceLocation)
    }
}

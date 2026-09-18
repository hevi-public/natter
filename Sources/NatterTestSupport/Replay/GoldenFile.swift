import Foundation

/// Compares generated text against a committed file, and prints a diff a person
/// can read when it differs (plan §3 PR 3.1).
///
/// The first run of a new scenario writes its golden — with `update: true`,
/// never by accident: a golden that appears on its own is a behaviour claim
/// nobody reviewed. The test target decides that from the environment
/// (`NATTER_UPDATE_GOLDENS=1`); this type takes a `Bool`, because
/// `scripts/check-architecture.py` rule 6 allows `ProcessInfo.environment` in
/// exactly two files and neither of them is here.
///
/// CONVENTIONS.md §6: a golden changes only in a PR that says so and links an
/// ADR or issue explaining the behaviour change.
public enum GoldenFile {
    public struct Result: Sendable {
        /// True when the file matched, or was written because it was missing.
        public let ok: Bool
        /// What to print on failure: a unified diff, or the missing-file hint.
        public let message: String
        /// The golden was written (created or updated).
        public let wrote: Bool
    }

    /// Compares `actual` with the contents of `url`.
    ///
    /// - missing file, `update` false: not ok, with the command to create it.
    /// - missing file, `update` true: written, ok.
    /// - differing file, `update` false: not ok, with a unified diff.
    /// - differing file, `update` true: rewritten, ok.
    public static func check(_ actual: String, at url: URL, update: Bool) throws -> Result {
        let existing = try? String(contentsOf: url, encoding: .utf8)
        guard let existing else {
            if update {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try actual.write(to: url, atomically: true, encoding: .utf8)
                return Result(ok: true, message: "wrote new golden \(url.lastPathComponent)", wrote: true)
            }
            return Result(
                ok: false,
                message: """
                    golden \(url.path) does not exist.
                    Create it with: NATTER_UPDATE_GOLDENS=1 swift test
                    Generated content was:
                    \(actual)
                    """,
                wrote: false)
        }
        if existing == actual {
            return Result(ok: true, message: "", wrote: false)
        }
        if update {
            try actual.write(to: url, atomically: true, encoding: .utf8)
            return Result(
                ok: true,
                message: "updated golden \(url.lastPathComponent)\n"
                    + unifiedDiff(expected: existing, actual: actual, path: url.lastPathComponent),
                wrote: true)
        }
        return Result(
            ok: false,
            message: """
                golden \(url.lastPathComponent) does not match this run.
                A golden diff IS a behaviour change (CONVENTIONS.md §6): explain it in the PR body \
                and link an ADR or issue, or fix the code. To accept it deliberately: \
                NATTER_UPDATE_GOLDENS=1 swift test
                \(unifiedDiff(expected: existing, actual: actual, path: url.lastPathComponent))
                """,
            wrote: false)
    }

    /// A unified diff with three lines of context. Hand-rolled over an LCS
    /// table rather than shelling out to `diff`: goldens are a few hundred
    /// lines, and a test that needs a subprocess to report a failure is a test
    /// that reports nothing in CI when the subprocess is missing.
    public static func unifiedDiff(
        expected: String, actual: String, path: String, context: Int = 3
    ) -> String {
        let old = expected.components(separatedBy: "\n")
        let new = actual.components(separatedBy: "\n")
        let script = diffScript(old, new)
        guard script.contains(where: { $0.kind != .same }) else { return "" }

        // Group the edit script into hunks: runs of changes plus `context`
        // unchanged lines either side, merged when they touch.
        var keep = [Bool](repeating: false, count: script.count)
        for (index, step) in script.enumerated() where step.kind != .same {
            for near in max(0, index - context)...min(script.count - 1, index + context) {
                keep[near] = true
            }
        }

        var out = ["--- \(path) (golden)", "+++ \(path) (this run)"]
        var index = 0
        while index < script.count {
            guard keep[index] else {
                index += 1
                continue
            }
            var end = index
            while end + 1 < script.count, keep[end + 1] { end += 1 }
            let hunk = script[index...end]
            let oldStart = hunk.first { $0.oldLine != nil }?.oldLine ?? 0
            let newStart = hunk.first { $0.newLine != nil }?.newLine ?? 0
            let oldCount = hunk.filter { $0.kind != .added }.count
            let newCount = hunk.filter { $0.kind != .removed }.count
            out.append("@@ -\(oldStart + 1),\(oldCount) +\(newStart + 1),\(newCount) @@")
            for step in hunk {
                switch step.kind {
                case .same: out.append(" \(step.text)")
                case .removed: out.append("-\(step.text)")
                case .added: out.append("+\(step.text)")
                }
            }
            index = end + 1
        }
        return out.joined(separator: "\n")
    }

    private enum StepKind { case same, removed, added }

    private struct Step {
        let kind: StepKind
        let text: String
        let oldLine: Int?
        let newLine: Int?
    }

    /// Longest-common-subsequence edit script. O(n·m) in time and space, which
    /// a few hundred lines can afford and which keeps the algorithm obvious.
    private static func diffScript(_ old: [String], _ new: [String]) -> [Step] {
        var table = [[Int]](repeating: [Int](repeating: 0, count: new.count + 1), count: old.count + 1)
        if !old.isEmpty, !new.isEmpty {
            for i in stride(from: old.count - 1, through: 0, by: -1) {
                for j in stride(from: new.count - 1, through: 0, by: -1) {
                    table[i][j] = old[i] == new[j]
                        ? table[i + 1][j + 1] + 1
                        : max(table[i + 1][j], table[i][j + 1])
                }
            }
        }
        var steps: [Step] = []
        var i = 0
        var j = 0
        while i < old.count, j < new.count {
            if old[i] == new[j] {
                steps.append(Step(kind: .same, text: old[i], oldLine: i, newLine: j))
                i += 1
                j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                steps.append(Step(kind: .removed, text: old[i], oldLine: i, newLine: nil))
                i += 1
            } else {
                steps.append(Step(kind: .added, text: new[j], oldLine: nil, newLine: j))
                j += 1
            }
        }
        while i < old.count {
            steps.append(Step(kind: .removed, text: old[i], oldLine: i, newLine: nil))
            i += 1
        }
        while j < new.count {
            steps.append(Step(kind: .added, text: new[j], oldLine: nil, newLine: j))
            j += 1
        }
        return steps
    }
}

import Foundation

/// One row of a rendered diff.
public struct DiffLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case context
        case removed
        case added
    }

    public let kind: Kind
    public let text: String
    /// 1-based, within the OLD text; nil for an added line.
    public let oldNumber: Int?
    /// 1-based, within the NEW text; nil for a removed line.
    public let newNumber: Int?

    public init(kind: Kind, text: String, oldNumber: Int?, newNumber: Int?) {
        self.kind = kind
        self.text = text
        self.oldNumber = oldNumber
        self.newNumber = newNumber
    }
}

/// A line diff of two texts, for the Changes window (ADR 0017).
///
/// The standard library's `CollectionDifference` does the matching (a Myers
/// diff over lines), so this adds no dependency — `Package.swift` still has
/// none, which natter#190 asks to keep a deliberate decision. What this adds
/// is only the walk that turns removals and insertions into unified-diff rows.
public enum LineDiff {
    /// Every line of both texts, in unified order: unchanged lines as context,
    /// and within each changed run the removals before the additions, the way
    /// `diff -u` groups them.
    public static func lines(old: String, new: String) -> [DiffLine] {
        let oldLines = split(old)
        let newLines = split(new)
        let difference = newLines.difference(from: oldLines)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var rows: [DiffLine] = []
        rows.reserveCapacity(oldLines.count + inserted.count)
        var i = 0
        var j = 0
        while i < oldLines.count || j < newLines.count {
            if i < oldLines.count, removed.contains(i) {
                rows.append(DiffLine(kind: .removed, text: oldLines[i], oldNumber: i + 1, newNumber: nil))
                i += 1
            } else if j < newLines.count, inserted.contains(j) {
                rows.append(DiffLine(kind: .added, text: newLines[j], oldNumber: nil, newNumber: j + 1))
                j += 1
            } else if i < oldLines.count, j < newLines.count {
                rows.append(DiffLine(kind: .context, text: oldLines[i], oldNumber: i + 1, newNumber: j + 1))
                i += 1
                j += 1
            } else {
                // Unreachable for a well-formed difference: whatever is left on
                // one side has to be a removal or an insertion. Stop rather
                // than loop if that ever stops being true.
                break
            }
        }
        return rows
    }

    /// Lines as an editor counts them: a trailing newline ends the last line
    /// rather than starting an empty one, and an empty text has no lines.
    static func split(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.components(separatedBy: "\n")
        if text.hasSuffix("\n") { lines.removeLast() }
        return lines
    }
}

extension Array where Element == DiffLine {
    public var addedCount: Int { count(where: { $0.kind == .added }) }
    public var removedCount: Int { count(where: { $0.kind == .removed }) }
}

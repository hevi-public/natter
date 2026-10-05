@testable import DiffViewKit
import Testing

struct LineDiffRowsTests {
    private func shape(_ rows: [DiffLine]) -> String {
        rows.map { row in
            switch row.kind {
            case .context: return " \(row.text)"
            case .removed: return "-\(row.text)"
            case .added: return "+\(row.text)"
            }
        }.joined(separator: "\n")
    }

    @Test("identical texts are all context, numbered the same on both sides")
    func identical() {
        let rows = LineDiff.lines(old: "a\nb\n", new: "a\nb\n")
        #expect(shape(rows) == " a\n b")
        #expect(rows.map(\.oldNumber) == [1, 2])
        #expect(rows.map(\.newNumber) == [1, 2])
    }

    @Test("a changed line is its removal followed by its addition, between context")
    func changedLine() {
        let rows = LineDiff.lines(old: "a\nb\nc", new: "a\nB\nc")
        #expect(shape(rows) == " a\n-b\n+B\n c")
        #expect(rows[1].oldNumber == 2 && rows[1].newNumber == nil)
        #expect(rows[2].oldNumber == nil && rows[2].newNumber == 2)
        #expect(rows[3].oldNumber == 3 && rows[3].newNumber == 3)
    }

    @Test("a changed run groups every removal before every addition")
    func groupedRun() {
        let rows = LineDiff.lines(old: "keep\nx1\nx2\nend", new: "keep\ny1\ny2\ny3\nend")
        #expect(shape(rows) == " keep\n-x1\n-x2\n+y1\n+y2\n+y3\n end")
        #expect(rows.addedCount == 3)
        #expect(rows.removedCount == 2)
    }

    @Test("an empty old text makes every new line an addition, as a whole-file write shows")
    func fromEmpty() {
        let rows = LineDiff.lines(old: "", new: "one\ntwo\n")
        #expect(shape(rows) == "+one\n+two")
        #expect(rows.map(\.newNumber) == [1, 2])
    }

    @Test("a trailing newline ends the last line rather than adding an empty one")
    func trailingNewline() {
        #expect(LineDiff.lines(old: "a\n", new: "a").map(\.kind) == [.context])
    }

    @Test("a blank line in the middle is a real line and keeps its number")
    func blankLine() {
        let rows = LineDiff.lines(old: "a\n\nb", new: "a\n\nc")
        #expect(shape(rows) == " a\n \n-b\n+c")
        #expect(rows[1].oldNumber == 2)
    }
}

/// The flat row list the view renders. A per-hunk ForEach keyed by line
/// offset once gave every hunk the same ids, and the lazy stack showed only
/// the first — so identity is pinned here, not left to inspection.
struct DiffRowIdentityTests {
    @Test("every rendered row of every hunk has its own id, in order")
    func uniqueIDs() {
        let hunks = [
            DiffHunk(id: 0, title: "one", lines: LineDiff.lines(old: "a", new: "b")),
            DiffHunk(id: 1, title: "two", lines: LineDiff.lines(old: "c", new: "d")),
        ]
        let rows = DiffRow.rows(for: hunks)
        #expect(rows.count == 6)                        // 2 titles + 2×(−,+)
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(rows.map(\.id) == Array(0..<rows.count))
    }

    @Test("an empty hunk renders a placeholder row rather than nothing")
    func emptyHunk() {
        let rows = DiffRow.rows(for: [DiffHunk(id: 0, title: nil, lines: [])])
        #expect(rows.map(\.content) == [.empty])
    }
}

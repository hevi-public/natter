import SwiftUI

/// One titled block of a diff — for an edit, one `old → new` replacement.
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

/// A unified diff, monospaced, with a two-column line-number gutter.
///
/// Pure SwiftUI and generic over nothing app-specific, like
/// `TranscriptViewKit`, so the app maps its own edit type onto `DiffHunk`s
/// and this module never sees a wire type.
///
/// `highlight` (natter#204, 2026-09-28) is a range of NEW-file line numbers:
/// the rows it covers get an extra tint (which rows, removed ones included, is
/// `DiffRow.highlighted(_:newLines:)`), and the first of them is scrolled into
/// view when the view appears and whenever the range changes. A range that
/// covers no row — lines outside every changed hunk — tints nothing and
/// scrolls nowhere, which is not an error. The same range asked for twice does
/// not scroll again.
public struct DiffView: View {
    private let hunks: [DiffHunk]
    private let highlight: ClosedRange<Int>?

    public init(hunks: [DiffHunk], highlight: ClosedRange<Int>? = nil) {
        self.hunks = hunks
        self.highlight = highlight
    }

    public var body: some View {
        let rows = DiffRow.rows(for: hunks)
        let lit = highlight.map { DiffRow.highlighted(rows, newLines: $0) } ?? []
        // A two-axis scroll view centres content smaller than itself, and a
        // row's tint would stop at its own text. So the stack is made at least
        // as wide and tall as the viewport, anchored top-left, and each row
        // stretches to the stack's width — the widest line sets it.
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    content(rows: rows, lit: lit, minWidth: viewport.size.width)
                        .frame(minHeight: viewport.size.height, alignment: .topLeading)
                }
                // On appear and on change in one: the task's id is the range.
                // Anchored at the leading edge so a wide file is not scrolled
                // sideways to centre the row, and a little below the top so
                // the lines above it stay visible as context.
                .task(id: highlight) {
                    guard let highlight, let first = DiffRow.firstHighlighted(rows, newLines: highlight)
                    else { return }
                    withAnimation { proxy.scrollTo(first, anchor: UnitPoint(x: 0, y: 0.25)) }
                }
            }
        }
    }

    private func content(rows: [DiffRow], lit: Set<Int>, minWidth: CGFloat) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            // One flat, uniquely-identified list rather than a ForEach per hunk:
            // nested ForEaches keyed by line offset gave every hunk the same ids
            // (0, 1, …), and the lazy stack then showed only the first hunk.
            ForEach(rows) { row in
                switch row.content {
                case .title(let title, let isFirst):
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.top, isFirst ? 6 : 14)
                        .padding(.bottom, 4)
                        .id(row.id)
                case .empty:
                    Text("(empty)")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 8)
                        .id(row.id)
                case .line(let line):
                    DiffLineRow(line: line, highlighted: lit.contains(row.id))
                        .id(row.id)
                }
            }
        }
        .padding(.vertical, 4)
        .frame(minWidth: minWidth, alignment: .leading)
        .textSelection(.enabled)
    }
}

/// What the stack renders, one entry per visual row, numbered in order.
struct DiffRow: Identifiable, Equatable {
    enum Content: Equatable {
        case title(String, isFirst: Bool)
        case empty
        case line(DiffLine)
    }

    let id: Int
    let content: Content

    static func rows(for hunks: [DiffHunk]) -> [DiffRow] {
        var contents: [Content] = []
        for (index, hunk) in hunks.enumerated() {
            if let title = hunk.title { contents.append(.title(title, isFirst: index == 0)) }
            if hunk.lines.isEmpty { contents.append(.empty) }
            contents.append(contentsOf: hunk.lines.map(Content.line))
        }
        return contents.enumerated().map { DiffRow(id: $0.offset, content: $0.element) }
    }

    /// The ids of the rows a new-file line range highlights (natter#204).
    ///
    /// A context or added row is highlighted when its new-file number is in
    /// the range. A removed row has no new-file number, so it takes the
    /// highlight of the next row that has one, within its hunk (decided
    /// 2026-09-28): a unified diff lists a change's removals right before the
    /// additions that replace them, so a replaced block highlights as one
    /// change rather than as its new half only, and removed rows between two
    /// highlighted rows are highlighted too. Removed rows at the end of a hunk,
    /// with no numbered row after them before the next title, are not.
    static func highlighted(_ rows: [DiffRow], newLines: ClosedRange<Int>) -> Set<Int> {
        var lit = Set<Int>()
        var pendingRemoved: [Int] = []
        for row in rows {
            guard case .line(let line) = row.content else {
                pendingRemoved.removeAll()          // a hunk boundary
                continue
            }
            guard let number = line.newNumber else {
                pendingRemoved.append(row.id)
                continue
            }
            if newLines.contains(number) {
                lit.insert(row.id)
                lit.formUnion(pendingRemoved)
            }
            pendingRemoved.removeAll()
        }
        return lit
    }

    /// The row a highlight scrolls to: the first highlighted one in display
    /// order — for a replaced block, its first removal, so the old lines are
    /// on screen above the new. nil when the range covers no row.
    static func firstHighlighted(_ rows: [DiffRow], newLines: ClosedRange<Int>) -> Int? {
        let lit = highlighted(rows, newLines: newLines)
        return rows.first { lit.contains($0.id) }?.id
    }
}

private struct DiffLineRow: View {
    let line: DiffLine
    var highlighted = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            number(line.oldNumber)
            number(line.newNumber)
            Text(sign)
                .foregroundStyle(signColor)
                .frame(width: 18, alignment: .center)
            // A blank line still needs a line's height, or the row collapses.
            Text(line.text.isEmpty ? " " : line.text)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.trailing, 12)
        }
        .font(.system(.body, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        // The presentation highlight sits over the added/removed tint, with a
        // bar at the leading edge so it still reads on a context row.
        .background(highlighted ? Color.accentColor.opacity(0.18) : Color.clear)
        .overlay(alignment: .leading) {
            if highlighted {
                Rectangle().fill(Color.accentColor).frame(width: 3)
            }
        }
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .foregroundStyle(.tertiary)
            .frame(width: 40, alignment: .trailing)
            .padding(.trailing, 4)
    }

    private var sign: String {
        switch line.kind {
        case .context: return " "
        case .removed: return "−"
        case .added: return "+"
        }
    }

    private var signColor: Color {
        switch line.kind {
        case .context: return .secondary
        case .removed: return .red
        case .added: return .green
        }
    }

    private var background: Color {
        switch line.kind {
        case .context: return .clear
        case .removed: return .red.opacity(0.12)
        case .added: return .green.opacity(0.12)
        }
    }
}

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
public struct DiffView: View {
    private let hunks: [DiffHunk]

    public init(hunks: [DiffHunk]) {
        self.hunks = hunks
    }

    public var body: some View {
        // A two-axis scroll view centres content smaller than itself, and a
        // row's tint would stop at its own text. So the stack is made at least
        // as wide and tall as the viewport, anchored top-left, and each row
        // stretches to the stack's width — the widest line sets it.
        GeometryReader { viewport in
            ScrollView([.vertical, .horizontal]) {
                content(minWidth: viewport.size.width)
                    .frame(minHeight: viewport.size.height, alignment: .topLeading)
            }
        }
    }

    private func content(minWidth: CGFloat) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            // One flat, uniquely-identified list rather than a ForEach per hunk:
            // nested ForEaches keyed by line offset gave every hunk the same ids
            // (0, 1, …), and the lazy stack then showed only the first hunk.
            ForEach(DiffRow.rows(for: hunks)) { row in
                switch row.content {
                case .title(let title, let isFirst):
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.top, isFirst ? 6 : 14)
                        .padding(.bottom, 4)
                case .empty:
                    Text("(empty)")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 8)
                case .line(let line):
                    DiffLineRow(line: line)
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
}

private struct DiffLineRow: View {
    let line: DiffLine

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

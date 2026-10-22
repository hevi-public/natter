import Foundation

// The block layer of `SpokenReplyFilter`: what kind of line this is, decided
// from its first few characters, and the modes that drop whole lines (a fence,
// a table). The inline layer is in `SpokenReplyFilter+Inline.swift`.

extension SpokenReplyFilter {
    /// What the start of a line is. Counts are cells from the first undecided one.
    enum LineStart {
        case needMore
        /// An ordinary line; its indentation is spoken with it.
        case text(indent: Int)
        /// An empty line.
        case blank(cells: Int)
        /// Markup with no spoken form, then `next`: `.lineStart` to look at what
        /// follows it as the start of a line again (a list item can hold a fence),
        /// `.lineBody` when the rest is text.
        case marker(cells: Int, next: Mode)
        case fenceOpener(Fence, cells: Int)
        case tableStart(Table, cells: Int)
        case sayOpener(cells: Int)
    }

    mutating func stepLineStart(final: Bool) -> Bool {
        switch classifyLineStart(final: final) {
        case .needMore:
            return false
        case .text(let indent):
            emit(indent)
            mode = .lineBody
        case .blank(let cells):
            emit(cells)
        case .marker(let cells, let next):
            buffer.advance(cells)
            mode = next
        case .fenceOpener(let fence, let cells):
            buffer.advance(cells)
            mode = .fence(fence)
        case .tableStart(let table, let cells):
            buffer.advance(cells)
            mode = .table(table)
        case .sayOpener(let cells):
            separate(as: .prose)
            let start = buffer[buffer.blanks(from: 0)].offset
            buffer.advance(cells)
            say = Say(narrates: lastBlock, start: start)
            mode = .lineBody
        }
        return true
    }

    func classifyLineStart(final: Bool) -> LineStart {
        let indent = buffer.blanks(from: 0)
        guard let first = buffer.scalar(indent) else {
            return final ? .text(indent: indent) : .needMore
        }
        // A fence, a table or a `<say>` inside a `<say>` is just what is being said.
        let blocks = say == nil
        switch first {
        case "\n":
            return .blank(cells: indent + 1)
        case "`", "~":
            return blocks ? fenceOrText(first, indent: indent, final: final) : .text(indent: indent)
        case "|":
            return blocks ? tableOrText(indent: indent, final: final) : .text(indent: indent)
        case "<":
            return blocks ? sayOrText(indent: indent, final: final) : .text(indent: indent)
        case "#":
            return heading(indent: indent, final: final)
        case ">":
            return quote(indent: indent, final: final)
        case "-", "*", "+", "_":
            return ruleOrBullet(first, indent: indent, final: final)
        case "0"..."9":
            return numbered(indent: indent, final: final)
        default:
            return .text(indent: indent)
        }
    }

    // MARK: fences

    private func fenceOrText(_ marker: Unicode.Scalar, indent: Int, final: Bool) -> LineStart {
        let run = buffer.run(of: marker, from: indent)
        if buffer.scalar(indent + run) == nil, !final { return .needMore }
        guard run >= 3 else { return .text(indent: indent) }
        let lineEnd: Int
        if let newline = buffer.newline(from: indent + run) {
            lineEnd = newline
        } else if final {
            lineEnd = buffer.count
        } else {
            return .needMore
        }
        // "```code``` is how…" is inline code, not a fence: a backtick fence's info
        // string has no backtick in it.
        if marker == "`", buffer.contains("`", in: (indent + run)..<lineEnd) { return .text(indent: indent) }
        let fence = Fence(marker: marker, length: run, start: buffer[0].offset)
        return .fenceOpener(fence, cells: min(lineEnd + 1, buffer.count))
    }

    mutating func stepFence(_ fence: Fence, final: Bool) -> Bool {
        let lineEnd: Int
        if let newline = buffer.newline(from: 0) {
            lineEnd = newline
        } else if final {
            lineEnd = buffer.count
        } else {
            return false
        }
        if let closerEnd = closerEnd(of: fence, lineEnd: lineEnd) {
            lastBlock = fence.start..<closerEnd
            mode = .lineStart
        }
        buffer.advance(min(lineEnd + 1, buffer.count))
        return true
    }

    /// The offset just past a closing fence on the line, or nil if the line is
    /// not one: at least as many of the opener's character, then nothing. A `>`
    /// in front is skipped, so a fence quoted line by line still closes.
    private func closerEnd(of fence: Fence, lineEnd: Int) -> Int? {
        var at = 0
        while at < lineEnd, let next = buffer.scalar(at), ReplyMarkup.isBlank(next) || next == ">" { at += 1 }
        let run = buffer.run(of: fence.marker, from: at)
        guard run >= fence.length, buffer.blanks(from: at + run) == lineEnd - at - run else { return nil }
        return buffer[at + run - 1].end
    }

    // MARK: tables

    private func tableOrText(indent: Int, final: Bool) -> LineStart {
        let wait: LineStart = final ? .text(indent: indent) : .needMore
        guard let headerEnd = buffer.newline(from: indent) else { return wait }
        let delimiterStart = headerEnd + 1
        guard delimiterStart < buffer.count else { return wait }
        switch delimiterRow(from: delimiterStart, final: final) {
        case .needMore:
            return .needMore
        case .absent:
            return .text(indent: indent)
        case .found(let rowEnd):
            let table = Table(start: buffer[0].offset, end: buffer.endOfContent(before: rowEnd))
            return .tableStart(table, cells: min(rowEnd + 1, buffer.count))
        }
    }

    /// Whether the line starting at `start` is a table's delimiter row, and the
    /// distance of its end. Decided as soon as a character rules it out.
    private func delimiterRow(from start: Int, final: Bool) -> Probe<Int> {
        var at = start
        var row = String.UnicodeScalarView()
        while let next = buffer.scalar(at), next != "\n" {
            guard ReplyMarkup.isDelimiterCharacter(next) else { return .absent }
            row.append(next)
            at += 1
        }
        if buffer.scalar(at) == nil, !final { return .needMore }
        return ReplyMarkup.isDelimiterRow(String(row)) ? .found(at) : .absent
    }

    mutating func stepTable(_ table: Table, final: Bool) -> Bool {
        let indent = buffer.blanks(from: 0)
        guard let first = buffer.scalar(indent) else {
            guard final else { return false }
            return endTable(table)
        }
        guard first == "|" else { return endTable(table) }
        let lineEnd: Int
        if let newline = buffer.newline(from: indent) {
            lineEnd = newline
        } else if final {
            lineEnd = buffer.count
        } else {
            return false
        }
        mode = .table(Table(start: table.start, end: buffer.endOfContent(before: lineEnd)))
        buffer.advance(min(lineEnd + 1, buffer.count))
        return true
    }

    /// The line in front is not a row, so the table is over; what it is, the
    /// start-of-line rules say.
    private mutating func endTable(_ table: Table) -> Bool {
        lastBlock = table.start..<table.end
        mode = .lineStart
        return true
    }

    // MARK: markers

    private func sayOrText(indent: Int, final: Bool) -> LineStart {
        switch buffer.literal("<say>", at: indent).settled(final: final) {
        case .found(let end): return .sayOpener(cells: end)
        case .absent: return .text(indent: indent)
        case .needMore: return .needMore
        }
    }

    private func heading(indent: Int, final: Bool) -> LineStart {
        let run = buffer.run(of: "#", from: indent)
        let after = buffer.scalar(indent + run)
        if after == nil, !final { return .needMore }
        let spaced = after == " " || after == "\t"
        guard (1...6).contains(run), spaced || after == nil || after == "\n" else {
            return .text(indent: indent)
        }
        return .marker(cells: indent + run + (spaced ? 1 : 0), next: .lineBody)
    }

    private func quote(indent: Int, final: Bool) -> LineStart {
        let after = buffer.scalar(indent + 1)
        if after == nil, !final { return .needMore }
        return .marker(cells: indent + 1 + (after == " " || after == "\t" ? 1 : 0), next: .lineStart)
    }

    private func ruleOrBullet(_ mark: Unicode.Scalar, indent: Int, final: Bool) -> LineStart {
        if mark != "+" {
            switch thematicBreak(mark, from: indent, final: final) {
            case .needMore: return .needMore
            case .found(let lineEnd): return .marker(cells: lineEnd, next: .lineBody)
            case .absent: break
            }
        }
        guard mark != "_" else { return .text(indent: indent) }
        return listItem(markerEnd: indent + 1, indent: indent, final: final)
    }

    /// A line of three or more `mark`, with spaces between: `---`, `* * *`.
    /// Gives the distance of its end, which is where its newline is.
    private func thematicBreak(_ mark: Unicode.Scalar, from indent: Int, final: Bool) -> Probe<Int> {
        var at = indent
        var marks = 0
        while let next = buffer.scalar(at), next != "\n" {
            if next == mark {
                marks += 1
            } else if !ReplyMarkup.isBlank(next) {
                return .absent
            }
            at += 1
        }
        if buffer.scalar(at) == nil, !final { return .needMore }
        return marks >= 3 ? .found(at) : .absent
    }

    private func numbered(indent: Int, final: Bool) -> LineStart {
        let digits = buffer.digits(from: indent)
        guard let delimiter = buffer.scalar(indent + digits) else {
            return final ? .text(indent: indent) : .needMore
        }
        guard digits <= 9, delimiter == "." || delimiter == ")" else { return .text(indent: indent) }
        return listItem(markerEnd: indent + digits + 1, indent: indent, final: final)
    }

    /// A list marker ends at `markerEnd`: it is one if a space (or nothing)
    /// follows. What comes after it is looked at as the start of a line again.
    private func listItem(markerEnd: Int, indent: Int, final: Bool) -> LineStart {
        let after = buffer.scalar(markerEnd)
        if after == nil, !final { return .needMore }
        if after == " " || after == "\t" { return .marker(cells: markerEnd + 1, next: .lineStart) }
        if after == nil || after == "\n" { return .marker(cells: markerEnd, next: .lineBody) }
        return .text(indent: indent)
    }
}

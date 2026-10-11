import Foundation

/// One Unicode scalar of a reply and where it sits in the reply row's text.
struct ReplyCell: Sendable, Equatable {
    var scalar: Unicode.Scalar
    /// UTF-16 offset of this scalar in the block's text (ADR 0021 decision 7).
    var offset: Int

    var end: Int { offset + scalar.utf16.count }
}

/// What a lookahead found, when the text may stop before the answer is known.
/// `needMore` is the streaming case: the text so far matches, and the next
/// delta decides. It is never an answer at the end of a block, which is what
/// `settled(final:)` is for.
enum Probe<Value: Sendable>: Sendable {
    case found(Value)
    case absent
    case needMore

    /// At the end of a block nothing more is coming, so "not known yet" is "no".
    func settled(final: Bool) -> Probe {
        if case .needMore = self, final { return .absent }
        return self
    }
}

/// The reply text the filter has been given and not yet decided, one scalar
/// per cell, each remembering its own UTF-16 offset.
///
/// Offsets are counted once, as a delta arrives, and never recomputed: a cell
/// keeps the offset it was born with when its neighbours are consumed or
/// removed. That is what lets a spoken scalar be traced to the raw scalar it
/// came from however the text was split into deltas, and why the buffer holds
/// scalars rather than `Character`s: appending a combining scalar to text
/// already held would re-cluster its graphemes, but it cannot move a scalar.
///
/// Every position here is a distance `k` from the first undecided cell.
struct ReplyBuffer: Sendable {
    private var cells: [ReplyCell] = []
    private var head = 0
    /// UTF-16 offset the next arriving scalar will get.
    private(set) var nextOffset = 0
    /// The scalar consumed last on this line, nil at a line start. The context
    /// the emphasis rules and "a URL starts a word" need, whether the scalar
    /// was spoken or dropped.
    private(set) var previous: Unicode.Scalar?

    /// Cells not yet consumed.
    var count: Int { cells.count - head }

    mutating func append(_ text: String) {
        for scalar in text.unicodeScalars {
            cells.append(ReplyCell(scalar: scalar, offset: nextOffset))
            nextOffset += scalar.utf16.count
        }
    }

    subscript(_ k: Int) -> ReplyCell { cells[head + k] }

    func scalar(_ k: Int) -> Unicode.Scalar? {
        head + k < cells.count ? cells[head + k].scalar : nil
    }

    /// Consumes the first `n` cells.
    mutating func advance(_ n: Int) {
        guard n > 0 else { return }
        let last = cells[head + n - 1].scalar
        previous = last == "\n" ? nil : last
        head += n
    }

    /// Takes the cells at `range` out of the middle of the buffer — the parts of
    /// a link that are not its label — leaving every other cell, and its offset,
    /// where it was.
    mutating func remove(_ range: Range<Int>) {
        cells.removeSubrange((head + range.lowerBound)..<(head + range.upperBound))
    }

    /// Gives back the consumed prefix. Done once per feed, not per cell.
    mutating func compact() {
        guard head > 0 else { return }
        cells.removeFirst(head)
        head = 0
    }

    // MARK: lookahead

    /// How many cells from `k` are `scalar`.
    func run(of scalar: Unicode.Scalar, from k: Int) -> Int {
        var length = 0
        while self.scalar(k + length) == scalar { length += 1 }
        return length
    }

    /// How many cells from `k` are blank: a space, a tab or a carriage return
    /// (so a CRLF line counts as blank before its newline).
    func blanks(from k: Int) -> Int {
        var length = 0
        while let next = scalar(k + length), ReplyMarkup.isBlank(next) { length += 1 }
        return length
    }

    /// How many cells from `k` are ASCII digits.
    func digits(from k: Int) -> Int {
        var length = 0
        while let next = scalar(k + length), ("0"..."9").contains(next) { length += 1 }
        return length
    }

    /// The distance of the first newline at or after `k`, or nil if none has
    /// arrived.
    func newline(from k: Int) -> Int? {
        var at = k
        while let next = scalar(at) {
            if next == "\n" { return at }
            at += 1
        }
        return nil
    }

    func contains(_ target: Unicode.Scalar, in range: Range<Int>) -> Bool {
        range.contains { scalar($0) == target }
    }

    /// Whether `text` starts at `k`, and the distance just past it.
    func literal(_ text: String, at k: Int, caseInsensitive: Bool = false) -> Probe<Int> {
        var at = k
        for expected in text.unicodeScalars {
            guard let actual = scalar(at) else { return .needMore }
            let same = caseInsensitive ? ReplyMarkup.lowercased(actual) == expected : actual == expected
            guard same else { return .absent }
            at += 1
        }
        return .found(at)
    }

    /// The offset just past the last cell before `k` that is not blank. The end
    /// of a line's content for a range, without its trailing spaces.
    func endOfContent(before k: Int) -> Int {
        var at = k
        while at > 0, let before = scalar(at - 1), ReplyMarkup.isBlank(before) { at -= 1 }
        return at > 0 ? self[at - 1].end : self[0].offset
    }
}

import Foundation

/// A reply as the bubble shows it once the parts written for the ear are taken
/// out (ADR 0021, part B). `<say>…</say>` is spoken and never shown, so the
/// bubble leaves it out; `ChatTurn.text` keeps it, and stays the source of truth.
/// Pure: the same text gives the same answer on any thread, and any text at all
/// gives one, because a reply is read while it is still arriving.
///
/// What is taken out, from the text as it stands:
/// - every `<say>` … `</say>` that opens a line, tags included;
/// - from a `<say>` that opens a line and has no `</say>` yet to the end, because
///   the rest of the reply is going to be spoken and not shown;
/// - at the very end, a `<`, `<s`, `<sa` or `<say` that opens a line and may be
///   the start of one, so the tag is never on screen for a token.
///
/// A `<say>` opens a line when it is the first thing on it, behind any indent and
/// any quote or list markers (`>`, `-`, `1.`): in v1 it is block-level (ADR 0021
/// decision 3), the way the speech filter reads it. Anywhere else it is text, and
/// so is a `</say>` with nothing open. The tags are exactly `<say>` and `</say>`:
/// lower case, no attributes. A `<say>` in a fenced block is code and stays.
/// Nothing else is changed, not even the blank line an element leaves behind.
/// The grammar, what it leaves out on purpose and what was not observed are in
/// NatterApp's README (ADR 0021 part B). It lives here, beside the speech side,
/// so the app's bubble and the CLI's `natter chat` read a reply with one function
/// (natter#251; NatterSpeech's README).
///
/// `removed` says where, so a raw position (natter#135) can be carried across
/// the gap. Copying a reply to the pasteboard should copy `shown` (natter#242).
public struct ReplySay: Equatable, Sendable {
    public let shown: String
    private let text: String
    /// UTF-8 offsets into `text`. Every span starts at a `<` and ends after a `>`
    /// or at the end, so none cuts a character.
    private let spans: [Range<Int>]

    public init(_ text: String) {
        let bytes = Array(text.utf8)
        let spans = ReplySayScan.removedSpans(in: bytes)

        var kept: [UInt8] = []
        kept.reserveCapacity(bytes.count)
        var cursor = 0
        for span in spans {
            kept.append(contentsOf: bytes[cursor..<span.lowerBound])
            cursor = span.upperBound
        }
        kept.append(contentsOf: bytes[cursor...])

        self.shown = String(decoding: kept, as: UTF8.self)
        self.text = text
        self.spans = spans
    }

    /// `removed` as UTF-8 offsets into the text given, for a walk over its
    /// scalars (the read-along map, natter#135).
    public var removedUTF8: [Range<Int>] { spans }

    /// Ranges of the text given that `shown` lacks: in order and apart. Worked
    /// out when asked, not when a reply is read.
    public var removed: [Range<String.Index>] {
        let utf8 = text.utf8
        return spans.map { utf8.index(utf8.startIndex, offsetBy: $0.lowerBound)..<utf8.index(utf8.startIndex, offsetBy: $0.upperBound) }
    }
}

/// The scan behind `ReplySay`, over UTF-8 bytes (everything it looks for is
/// ASCII, which no byte of another character equals), in one pass. It reads
/// lines the way `SpokenReplyFilter` does (NatterSpeech, ADR 0021 part A): a line
/// ends at a line feed, a carriage return is a blank, and what a line is about is
/// decided at its content, behind an indent and any quote or list markers. The
/// two have to agree on what is a `<say>`, or text is hidden here and not
/// spoken there, or the reverse.
private struct ReplySayScan {
    private struct Fence {
        let mark: UInt8
        let length: Int
    }

    private static let opening = Array("<say>".utf8)
    private static let closing = Array("</say>".utf8)
    private static let lineFeed = UInt8(ascii: "\n")
    private static let space = UInt8(ascii: " ")
    private static let tab = UInt8(ascii: "\t")
    private static let carriageReturn = UInt8(ascii: "\r")
    private static let lessThan = UInt8(ascii: "<")
    private static let greaterThan = UInt8(ascii: ">")
    private static let backtick = UInt8(ascii: "`")
    private static let tilde = UInt8(ascii: "~")
    private static let bulletMarks = Array("-*+".utf8)
    private static let numberDelimiters = Array(".)".utf8)

    private let s: [UInt8]
    private var i = 0
    private var fence: Fence?
    private var spans: [Range<Int>] = []
    /// Where the line `i` is on begins, and where its content does.
    private var lineBegin = 0
    private var contentOfLine: Int?

    private init(_ bytes: [UInt8]) { s = bytes }

    static func removedSpans(in bytes: [UInt8]) -> [Range<Int>] {
        var scan = ReplySayScan(bytes)
        scan.run()
        return scan.spans
    }

    // MARK: Walking

    private mutating func run() {
        let lineFeed = Self.lineFeed
        let lessThan = Self.lessThan
        while i < s.count {
            if let open = fence {
                if closes(open, at: i) { fence = nil }
                keepLine()
            } else if i == lineBegin, let opened = openingFence() {
                fence = opened
                keepLine()
            } else if s[i] == lessThan {
                tag()
            } else if s[i] == lineFeed {
                advance(to: i + 1)
            } else {
                // Text that stays, up to whatever may matter next.
                var end = i + 1
                while end < s.count, s[end] != lineFeed, s[end] != lessThan { end += 1 }
                i = end
            }
        }
    }

    /// Moves on, past text that stays or text that goes.
    private mutating func advance(to end: Int) {
        var at = end
        while at > i {
            at -= 1
            if s[at] == Self.lineFeed {
                lineBegin = at + 1
                contentOfLine = nil
                break
            }
        }
        i = end
    }

    /// The rest of the line, and the line feed that ends it.
    private mutating func keepLine() {
        advance(to: min(lineEnd(from: i) + 1, s.count))
    }

    // MARK: Tags

    /// A `<say>`, or the start of one at the end of the text, is an element only
    /// where it opens a line.
    private mutating func tag() {
        let opens = matches(Self.opening, at: i)
        guard opens || isStartOfOpening(at: i), startsAnElement(at: i) else {
            advance(to: i + 1)
            return
        }
        if opens { removeElement() } else { removeRest() }
    }

    /// Block-level in v1 (ADR 0021 decision 3): the first thing in a line's content.
    /// The one place to change if `<say>` may stand in the middle of a sentence.
    private mutating func startsAnElement(at position: Int) -> Bool {
        position == contentStart()
    }

    private mutating func removeElement() {
        guard let close = find(Self.closing, from: i + Self.opening.count) else {
            removeRest()
            return
        }
        let end = close + Self.closing.count
        spans.append(i..<end)
        advance(to: end)
    }

    private mutating func removeRest() {
        spans.append(i..<s.count)
        i = s.count
    }

    /// Whether what is left of the text is no more than the start of `<say>`.
    private func isStartOfOpening(at start: Int) -> Bool {
        let rest = s.count - start
        return rest < Self.opening.count && s[start...].elementsEqual(Self.opening.prefix(rest))
    }

    private func matches(_ pattern: [UInt8], at start: Int) -> Bool {
        start + pattern.count <= s.count && s[start..<start + pattern.count].elementsEqual(pattern)
    }

    private func find(_ pattern: [UInt8], from start: Int) -> Int? {
        guard s.count >= pattern.count else { return nil }
        return stride(from: start, through: s.count - pattern.count, by: 1).first { matches(pattern, at: $0) }
    }

    // MARK: Line content

    /// Where the content of the line `i` is on starts: after its indent and any
    /// quote or list markers, each of which a block can follow. Asked of a line
    /// once.
    private mutating func contentStart() -> Int {
        if let known = contentOfLine { return known }
        var p = lineBegin
        while true {
            p = afterBlanks(p)
            if p < s.count, s[p] == Self.greaterThan {
                p = afterBlanks(p + 1, atMost: 1)
            } else if let end = listMarkerEnd(at: p) {
                p = end
            } else {
                break
            }
        }
        contentOfLine = p
        return p
    }

    /// `-`, `*` or `+`, or up to nine digits and `.` or `)`, and then a blank:
    /// where the item's content starts.
    private func listMarkerEnd(at start: Int) -> Int? {
        guard start < s.count else { return nil }
        var p = start
        if Self.bulletMarks.contains(s[p]) {
            p += 1
        } else {
            while p < s.count, p - start < 9, Self.isDigit(s[p]) { p += 1 }
            guard p > start, p < s.count, Self.numberDelimiters.contains(s[p]) else { return nil }
            p += 1
        }
        guard p < s.count, Self.isBlank(s[p]) else { return nil }
        return p + 1
    }

    private func afterBlanks(_ start: Int, atMost limit: Int = Int.max) -> Int {
        var p = start
        while p < s.count, p - start < limit, Self.isBlank(s[p]) { p += 1 }
        return p
    }

    // MARK: Fences

    /// Three or more backticks or tildes where a line's content starts (a list
    /// item or a quote holds a fence). The info string of a backtick fence holds
    /// no backtick, or the line is not a fence at all.
    private mutating func openingFence() -> Fence? {
        let start = contentStart()
        guard start < s.count, s[start] == Self.backtick || s[start] == Self.tilde else { return nil }
        let mark = s[start]
        let length = run(of: mark, at: start)
        guard length >= 3 else { return nil }
        if mark == Self.backtick, s[(start + length)..<lineEnd(from: start + length)].contains(Self.backtick) { return nil }
        return Fence(mark: mark, length: length)
    }

    /// The same mark, at least as many, and nothing else on the line; a quote's
    /// `>` in front is skipped, so a fence quoted line by line still closes.
    private func closes(_ fence: Fence, at start: Int) -> Bool {
        var p = start
        while p < s.count, Self.isBlank(s[p]) || s[p] == Self.greaterThan { p += 1 }
        let length = run(of: fence.mark, at: p)
        return length >= fence.length && s[(p + length)..<lineEnd(from: p + length)].allSatisfy(Self.isBlank)
    }

    private func run(of mark: UInt8, at start: Int) -> Int {
        var end = start
        while end < s.count, s[end] == mark { end += 1 }
        return end - start
    }

    private func lineEnd(from start: Int) -> Int {
        var p = start
        while p < s.count, s[p] != Self.lineFeed { p += 1 }
        return p
    }

    /// A space, a tab or a carriage return; a line feed ends a line instead.
    private static func isBlank(_ byte: UInt8) -> Bool { byte == space || byte == tab || byte == carriageReturn }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") }
}

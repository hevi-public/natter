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
/// - while the reply is still arriving (`isComplete` false), a `<`, `<s`, `<sa` or
///   `<say` at the very end that opens a line and may be the start of one, so the
///   tag is never on screen for a token. A complete reply that ends in one shows
///   it, as the speech filter speaks it (natter#269).
///
/// Since natter#269 this is not a second reading of the grammar: the elements are
/// the ones `SpokenReplyFilter` narrates (`SpokenReplyFilter.sayElements`), the
/// one place a `<say>` is told from text. So a `<say>` opens a line when it is the
/// first thing on it, behind any indent and any quote or list markers (`>`, `-`,
/// `1.`): in v1 it is block-level (ADR 0021 decision 3). Anywhere else it is text,
/// and so is a `</say>` with nothing open. `</say>` closes an open one wherever it
/// stands. The tags are exactly `<say>` and `</say>`: lower case, no attributes. A
/// `<say>` in a fenced block is code and stays. Nothing else is changed, not even
/// the blank line an element leaves behind. Why the filter and not a shared line
/// classifier is in NatterSpeech's README (natter#269).
///
/// `removed` says where, so a raw position (natter#135) can be carried across
/// the gap. Copying a reply to the pasteboard copies `shown` (natter#242).
public struct ReplySay: Equatable, Sendable {
    public let shown: String
    private let text: String
    /// UTF-8 offsets into `text`. Every span starts at a `<` and ends after a `>`
    /// or at the end, so none cuts a character.
    private let spans: [Range<Int>]

    /// - Parameter isComplete: the reply has ended (`ChatTurn.isComplete`), so a
    ///   tag begun at its very end will never be finished. The default, false, is
    ///   the reading for a reply that may still grow.
    public init(_ text: String, isComplete: Bool = false) {
        let utf16 = text.utf16
        let utf8 = text.utf8
        func utf8Offset(_ offset: Int) -> Int {
            utf8.distance(from: utf8.startIndex, to: utf16.index(utf16.startIndex, offsetBy: offset))
        }
        let spans = SpokenReplyFilter.sayElements(in: text, isComplete: isComplete)
            .map { utf8Offset($0.lowerBound)..<utf8Offset($0.upperBound) }

        let bytes = Array(utf8)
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

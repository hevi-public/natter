import Foundation
import NatterSpeech
import SwiftUI

/// Marks text the bubble's rendering adds that the reply does not hold: a list
/// item's indent and bullet or number, a quote's mark, ` | ` between a table's
/// cells, ` (host)` after a link, and the line breaks between blocks
/// (natter#135). Set while a reply is read and taken off before anything is
/// drawn (`withoutReplyMarks`), so no `Text` ever carries it; the read-along map
/// reads it in between, so that it skips added text instead of looking for it in
/// the reply.
enum ReplyAddedText: AttributedStringKey {
    typealias Value = Bool
    static let name = "natter.replyAddedText"
}

extension AttributedString {
    var withoutReplyMarks: AttributedString {
        var text = self
        text[ReplyAddedText.self] = nil
        return text
    }
}

extension ReplySegment {
    var withoutMarks: ReplySegment {
        if case .text(let text) = self { return .text(text.withoutReplyMarks) }
        return self
    }
}

/// A reply as the bubble lays it out, and where each part of it came from
/// (natter#135). Made once per text by `ReplyMarkdownCache`, so moving the
/// read-along highlight reads nothing again.
struct ReplyRendering: Sendable {
    let segments: [ReplySegment]
    let sources: ReplySourceMap

    /// The colour of the sentence being spoken. Colour only: a background on a
    /// range of a `Text`, or a code box's plate, never a font, a weight or
    /// anything else that could change a row's height (issue #31; NatterApp's
    /// README, "The highlight", measured 2026-10-09).
    static let tint = Color.accentColor.opacity(0.25)

    /// Text segment `index` as drawn while `speaking`, a raw range of the reply,
    /// is spoken: the scalars read from inside it lit, with what the rendering
    /// added between them.
    func text(_ text: AttributedString, segment index: Int, speaking: Range<Int>?) -> AttributedString {
        guard let speaking, let lit = sources.lit(segment: index, raw: speaking) else { return text }
        var shown = text
        let scalars = shown.unicodeScalars
        let start = scalars.index(scalars.startIndex, offsetBy: lit.lowerBound)
        let end = scalars.index(start, offsetBy: lit.count)
        shown[start..<end].backgroundColor = Self.tint
        return shown
    }

    /// Whether a code block is lit: it is when any of it is spoken about, which
    /// in practice is a `<say>` narrating it (code is never spoken itself).
    func isLit(segment index: Int, speaking: Range<Int>?) -> Bool {
        guard let speaking else { return false }
        return sources.lit(segment: index, raw: speaking) != nil
    }
}

extension ReplyMarkdown {
    static func rendering(for reply: String, isComplete: Bool = false) -> ReplyRendering {
        let say = ReplySay(reply, isComplete: isComplete)
        let marked = markedSegments(from: markedBlocks(shown: say.shown))
        return ReplyRendering(
            segments: marked.map(\.withoutMarks),
            sources: ReplySourceMap(reply: reply, removed: say.removedUTF8, segments: marked))
    }
}

/// For each Unicode scalar the bubble shows, the UTF-16 offset in the reply it
/// was read from (natter#135). That is the unit of the speech filter's ranges
/// (ADR 0021, "Offsets"), so a sentence's raw range is looked up directly.
///
/// The rendering keeps no positions (NatterApp's README, "Raw text and the
/// rendered text"), so they are found again: the rendering's text is the reply's,
/// in order, less what `ReplySay` took out and the Markdown syntax the parser
/// consumed, plus what it adds, which is marked (`ReplyAddedText`) and skipped.
/// Each run of the rendering is looked for whole in the reply, from where the
/// last one was found onwards; a run that is not there as written (an escape or
/// an entity was decoded, a soft break lost its trailing blanks, a list's
/// indentation was taken off a code line) is matched a scalar at a time, each
/// close behind the one before, and a scalar found nowhere near is left without
/// an origin rather than allowed to pull the rest out of step. Foundation's own
/// source positions were not used: they are wrong near autolinks and make the
/// parse slower (same README).
///
/// Where it can be wrong: a run's text that also occurs in the markup just
/// before it (a link's destination, a table's delimiter row) is found there
/// first. That moves one run's origin a few characters back into markup that
/// belongs to the same sentence, so what is lit does not change.
struct ReplySourceMap: Sendable, Equatable {
    /// Per segment, an origin per shown scalar; -1 for what the rendering added
    /// or what was not found. Empty for a rule.
    let origins: [[Int32]]

    /// How far ahead of the last match a run is looked for whole, and the first
    /// scalar of one that is not; then how far each next scalar may be.
    static let wideWindow = 4_096
    static let narrowWindow = 64

    init(reply: String, removed: [Range<Int>], segments: [ReplySegment]) {
        var aligner = Aligner(reply: reply, removed: removed)
        origins = segments.map { segment in
            switch segment {
            case .text(let text):
                var origins: [Int32] = []
                for run in text.runs {
                    let scalars = Array(text[run.range].unicodeScalars)
                    if run[ReplyAddedText.self] == true {
                        origins += Array(repeating: -1, count: scalars.count)
                    } else {
                        origins += aligner.match(scalars)
                    }
                }
                return origins
            case .code(let code):
                return aligner.match(Array(code.unicodeScalars))
            case .rule:
                return []
            }
        }
    }

    /// The scalars of segment `index` read from inside `raw`, from the first to
    /// the last with what lies between them; nil when there are none.
    func lit(segment index: Int, raw: Range<Int>) -> Range<Int>? {
        guard origins.indices.contains(index), !raw.isEmpty else { return nil }
        let low = Int32(clamping: raw.lowerBound), high = Int32(clamping: raw.upperBound)
        let inside = { (origin: Int32) in origin >= low && origin < high }
        let segment = origins[index]
        guard let first = segment.firstIndex(where: inside), let last = segment.lastIndex(where: inside) else { return nil }
        return first..<(last + 1)
    }

    /// The reply as the parser was given it (without the `<say>`s), scalar by
    /// scalar with each one's offset in the reply, and how far into it the
    /// rendering has been matched.
    private struct Aligner {
        private var shown: [Unicode.Scalar] = []
        private var origin: [Int32] = []
        private var cursor = 0

        init(reply: String, removed: [Range<Int>]) {
            var utf8 = 0, utf16 = 0, gap = 0
            for scalar in reply.unicodeScalars {
                while gap < removed.count, removed[gap].upperBound <= utf8 { gap += 1 }
                if gap == removed.count || !removed[gap].contains(utf8) {
                    shown.append(scalar)
                    origin.append(Int32(clamping: utf16))
                }
                utf8 += UTF8.width(scalar)
                utf16 += UTF16.width(scalar)
            }
        }

        mutating func match(_ run: [Unicode.Scalar]) -> [Int32] {
            guard !run.isEmpty else { return [] }
            if let start = whole(run) {
                cursor = start + run.count
                return Array(origin[start..<cursor])
            }
            var origins: [Int32] = []
            var window = ReplySourceMap.wideWindow
            for scalar in run {
                let end = min(shown.count, cursor + window)
                if let found = (cursor..<end).first(where: { shown[$0] == scalar }) {
                    origins.append(origin[found])
                    cursor = found + 1
                    window = ReplySourceMap.narrowWindow
                } else {
                    origins.append(-1)
                }
            }
            return origins
        }

        /// Where `run` next occurs as written, within the wide window.
        private func whole(_ run: [Unicode.Scalar]) -> Int? {
            let last = min(shown.count - run.count, cursor + ReplySourceMap.wideWindow)
            guard last >= cursor else { return nil }
            for start in cursor...last where shown[start] == run[0] {
                if shown[start..<(start + run.count)].elementsEqual(run) { return start }
            }
            return nil
        }
    }
}

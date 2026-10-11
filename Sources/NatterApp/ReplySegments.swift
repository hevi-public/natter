import Foundation
import SwiftUI

/// What the bubble lays out for a reply: pieces that stand apart. Everything that
/// is not a code block or a rule is one `Text`, so that a drag can select across
/// paragraphs, headings and list items the way it selected across the whole
/// reply before Markdown. (SwiftUI is taken to select within one `Text`; that was
/// not verified, since a drag cannot be made from a harness.)
enum ReplySegment: Equatable, Sendable {
    case text(AttributedString)
    /// Verbatim, shown in a box.
    case code(String)
    case rule
}

extension ReplyMarkdown {
    static func segments(for text: String, isComplete: Bool = false) -> [ReplySegment] {
        rendering(for: text, isComplete: isComplete).segments
    }

    static func segments(from blocks: [ReplyBlock]) -> [ReplySegment] {
        markedSegments(from: blocks).map(\.withoutMarks)
    }

    /// `segments(from:)` with what the rendering adds still marked
    /// (`ReplyAddedText`), for the read-along map (natter#135).
    static func markedSegments(from blocks: [ReplyBlock]) -> [ReplySegment] {
        var segments: [ReplySegment] = []
        var run = TextRun()
        func closeText() {
            if let finished = run.finished { segments.append(.text(finished)) }
            run = TextRun()
        }
        for block in blocks {
            switch block.kind {
            case .code:
                closeText()
                segments.append(.code(String(block.text.characters)))
            case .rule:
                closeText()
                segments.append(.rule)
            default:
                run.append(block)
            }
        }
        closeText()
        return segments
    }

    /// Consecutive text blocks, joined into one string.
    private struct TextRun {
        private var text = AttributedString()
        private var previous: ReplyBlock.Kind?

        var finished: AttributedString? { previous == nil ? nil : text }

        mutating func append(_ block: ReplyBlock) {
            if let previous { text += Self.separator(from: previous, to: block.kind) }
            text += Self.prefix(of: block.kind)
            text += block.text
            previous = block.kind
        }

        /// A blank line between paragraphs; items, and what a heading or a
        /// paragraph introduces, sit close.
        private static func separator(from previous: ReplyBlock.Kind, to next: ReplyBlock.Kind) -> AttributedString {
            switch (previous, next) {
            case (.listItem, .listItem), (.heading, _), (.paragraph, .listItem), (.quote, .quote), (.tableRow, .tableRow):
                return added("\n")
            default:
                return added("\n\n")
            }
        }

        private static func added(_ text: String) -> AttributedString {
            var added = AttributedString(text)
            added[ReplyAddedText.self] = true
            return added
        }

        /// A list item's indent and bullet or number, a quote's mark. There is no
        /// hanging indent: `Text` ignores paragraph styles (rendered 2026-10-09),
        /// and one `Text` per item would end a selection at every item.
        private static func prefix(of kind: ReplyBlock.Kind) -> AttributedString {
            switch kind {
            case .listItem(let depth, let marker):
                return added(String(repeating: "\u{2003}", count: depth) + marker + "\u{00A0}")
            case .quote:
                var mark = added("> ")
                mark.foregroundColor = .secondary
                return mark
            default:
                return AttributedString()
            }
        }
    }
}

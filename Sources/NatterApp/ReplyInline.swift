import Foundation
import SwiftUI

/// One run of a parsed block's inline content, reduced to what a reply keeps of
/// it. Nothing else the parser attached (an image's URL, a title, extended
/// attributes) gets as far as the `Text`, so a link cannot come back in through
/// an attribute this file never looked at.
struct ReplyInlineRun: Equatable {
    var text: String
    var intent: InlinePresentationIntent
    var link: URL?
    /// The table cell the run came from, so a row can show its cells apart.
    var cell: Int?
    /// Text the rendering adds, which the reply does not hold (natter#135).
    var added = false
}

/// Builds the `AttributedString` a reply's `Text` shows from a block's inline
/// runs. Every attribute on the result is set here, fresh: the styles a reply
/// keeps, the links `ReplyLink` allows, and the note beside each of them.
enum ReplyInline {
    private static let kept: InlinePresentationIntent = [.emphasized, .stronglyEmphasized, .code, .strikethrough]

    /// - Parameter font: the font of the whole block (a heading's); nil leaves it
    ///   to the bubble. Code inside such a block is set in its monospaced form.
    static func attributed(_ runs: [ReplyInlineRun], font: Font? = nil) -> AttributedString {
        var output = AttributedString()
        var pending: PendingLink?
        for run in withCellSeparators(runs) {
            guard let url = run.link else {
                finish(&pending, into: &output, font: font)
                output += piece(run, font: font)
                continue
            }
            if pending?.url == url {
                pending?.label += piece(run, font: font)
            } else {
                finish(&pending, into: &output, font: font)
                pending = PendingLink(url: url, label: piece(run, font: font))
            }
        }
        finish(&pending, into: &output, font: font)
        return output
    }

    /// A link whose label is still being collected: the runs of one link are
    /// consecutive and share a destination.
    private struct PendingLink {
        let url: URL
        var label: AttributedString
    }

    /// Closes a link: clickable and followed by its note when `ReplyLink` says
    /// so, otherwise just its label, as plain text.
    private static func finish(_ pending: inout PendingLink?, into output: inout AttributedString, font: Font?) {
        guard let link = pending else { return }
        pending = nil
        guard let url = ReplyLink.clickable(link.url) else {
            output += link.label
            return
        }
        var label = link.label
        label.link = url
        output += label
        guard let note = ReplyLink.destinationNote(for: url, label: String(link.label.characters)) else { return }
        // Its own run, with no link: the note is not part of what is clickable.
        var suffix = AttributedString(" (\(note))")
        suffix.foregroundColor = .secondary
        suffix[ReplyAddedText.self] = true
        if let font { suffix.font = font }
        output += suffix
    }

    /// A soft break is a newline: a reply is read the way it was written, as it
    /// was before Markdown, not rewrapped the way HTML would.
    private static func piece(_ run: ReplyInlineRun, font: Font?) -> AttributedString {
        var piece = AttributedString(run.intent.contains(.softBreak) ? "\n" : run.text)
        let intent = run.intent.intersection(kept)
        if !intent.isEmpty { piece.inlinePresentationIntent = intent }
        if let font { piece.font = intent.contains(.code) ? font.monospaced() : font }
        if run.added { piece[ReplyAddedText.self] = true }
        return piece
    }

    /// Tables are not laid out; a row reads as its cells with a bar between.
    private static func withCellSeparators(_ runs: [ReplyInlineRun]) -> [ReplyInlineRun] {
        var result: [ReplyInlineRun] = []
        var lastCell: Int?
        for run in runs {
            if let cell = run.cell, let lastCell, cell != lastCell {
                result.append(ReplyInlineRun(text: " | ", intent: [], link: nil, cell: nil, added: true))
            }
            if run.cell != nil { lastCell = run.cell }
            result.append(run)
        }
        return result
    }
}

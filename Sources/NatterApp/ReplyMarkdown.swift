import Foundation
import NatterSpeech
import SwiftUI

/// One block of an assistant reply once its Markdown has been read, flat: a
/// list item or a quoted paragraph carries what it sits in instead of a tree.
struct ReplyBlock: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case paragraph
        case heading(level: Int)
        /// `marker` is what is shown before the item: a bullet, or the number
        /// the reply gave it ("3.").
        case listItem(depth: Int, marker: String)
        case quote
        /// A table row, its cells joined: tables are not laid out.
        case tableRow
        /// `text` is the code, verbatim.
        case code
        case rule
    }

    var kind: Kind
    var text: AttributedString

    var withoutMarks: ReplyBlock { ReplyBlock(kind: kind, text: text.withoutReplyMarks) }

    /// Whether the block puts anything on screen.
    var isVisible: Bool {
        kind == .rule || text.characters.contains { !$0.isWhitespace }
    }
}

/// Reads an assistant reply as Markdown (natter#188). Pure: the same text gives
/// the same blocks, on any thread. It is written not to throw or trap on any text
/// (`ReplyStreamingTests` feeds it random ones), which is what makes it safe to
/// run on a reply that is still arriving.
///
/// It leans on Foundation's CommonMark parser for the hard part (nesting, lazy
/// continuation, what is and is not a list) and does only the part Foundation
/// does not: reads the parser's flat output back into blocks, and decides what a
/// link may do (`ReplyInline`, `ReplyLink`). A reply nothing can be made of is
/// shown as the plain text it is. An underscore is never emphasis, and always
/// shown (`ReplyUnderscores`); `*` still emphasises. What the reply holds for the
/// ear alone, `<say>…</say>`, is left out first (`ReplySay`), so everything below,
/// the fallbacks included, reads the text the bubble shows.
enum ReplyMarkdown {
    /// `isComplete`: the reply has ended, so a tag begun at its very end is text
    /// (`ReplySay`, natter#269).
    static func blocks(for reply: String, isComplete: Bool = false) -> [ReplyBlock] {
        markedBlocks(shown: ReplySay(reply, isComplete: isComplete).shown).map(\.withoutMarks)
    }

    /// The blocks of `text`, the reply without its `<say>`s, with what the
    /// rendering adds still marked (`ReplyAddedText`), for the read-along map
    /// (natter#135).
    static func markedBlocks(shown text: String) -> [ReplyBlock] {
        if hasLinkDefinition(text) { return plain(text) }
        guard let underscores = ReplyUnderscores(of: text) else { return plain(text) }
        let blocks = parse(underscores.parsed).map { ReplyFlattener.blocks(from: $0, restoring: underscores) } ?? []
        // The parser reads some texts to nothing at all: a lone fence opening
        // (what a reply that starts with a code block is for its first few
        // tokens), a long run of `>` (probed 2026-10-09). The reply still has to
        // show what it says.
        if blocks.contains(where: \.isVisible) || text.allSatisfy(\.isWhitespace) {
            return blocks
        }
        return plain(text)
    }

    private static func plain(_ text: String) -> [ReplyBlock] {
        [ReplyBlock(kind: .paragraph, text: AttributedString(text))]
    }

    /// Whether a line starts like a link reference definition: spaces, then
    /// `[label]:`. The parser consumes a definition, and with it the URL, which
    /// shows nowhere unless a link refers to it (probed 2026-10-09: `See the
    /// docs.` then `[1]: https://…` reads as `See the docs.`), so a reply that
    /// has one is shown as written. A line that merely looks like one, in a code
    /// block, costs the reply its formatting and nothing else.
    private static func hasLinkDefinition(_ text: String) -> Bool {
        guard text.contains("]:") else { return false }
        return text.split(whereSeparator: \.isNewline).contains { line in
            let start = line.drop { $0 == " " }
            guard start.first == "[", let close = start.firstIndex(of: "]") else { return false }
            return start[start.index(after: close)...].hasPrefix(":")
        }
    }

    private static func parse(_ text: String) -> AttributedString? {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .full
        options.failurePolicy = .returnPartiallyParsedIfPossible
        return try? AttributedString(markdown: text, options: options)
    }
}

/// The parser returns one flat string whose runs say, by an identity, which
/// block each belongs to. This groups them back and names each block.
private struct ReplyFlattener {
    /// One block of the document: its consecutive runs, and what it is.
    private struct Leaf {
        var id: Int?
        /// The block itself first, then what contains it, outwards.
        var components: [PresentationIntent.IntentType]
        var runs: [ReplyInlineRun]

        var kind: PresentationIntent.Kind? { components.first { ReplyFlattener.isBlock($0.kind) }?.kind }

        /// What contains the block: lists, a quote, a table.
        var enclosing: [PresentationIntent.IntentType] {
            Array(components.drop { !ReplyFlattener.isBlock($0.kind) }.dropFirst())
        }
    }

    /// The items whose bullet or number has been given to a block already; a
    /// later paragraph of the same item continues it.
    private var announcedItems = Set<Int>()

    static func blocks(from parsed: AttributedString, restoring underscores: ReplyUnderscores) -> [ReplyBlock] {
        var flattener = ReplyFlattener()
        return leaves(of: parsed, restoring: underscores).compactMap { flattener.block(for: $0) }
    }

    // MARK: Grouping

    private static func leaves(of parsed: AttributedString, restoring underscores: ReplyUnderscores) -> [Leaf] {
        var leaves: [Leaf] = []
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let id = identity(of: components)
            let piece = ReplyInlineRun(
                text: underscores.restoring(String(parsed[run.range].characters)),
                intent: run.inlinePresentationIntent ?? [],
                link: run.link.flatMap(underscores.restoring),
                cell: components.first { if case .tableCell = $0.kind { true } else { false } }?.identity
            )
            // A run with no block at all (raw HTML, which the parser passes
            // through; probed 2026-10-09) groups with the runs next to it that
            // have none either.
            if let last = leaves.indices.last, leaves[last].id == id {
                leaves[last].runs.append(piece)
            } else {
                leaves.append(Leaf(id: id, components: components, runs: [piece]))
            }
        }
        return leaves
    }

    /// A table row is one block, not one per cell.
    private static func identity(of components: [PresentationIntent.IntentType]) -> Int? {
        (components.first { isBlock($0.kind) } ?? components.first)?.identity
    }

    fileprivate static func isBlock(_ kind: PresentationIntent.Kind) -> Bool {
        switch kind {
        case .paragraph, .header, .codeBlock, .thematicBreak, .tableRow, .tableHeaderRow: true
        default: false
        }
    }

    // MARK: Naming

    private mutating func block(for leaf: Leaf) -> ReplyBlock? {
        switch leaf.kind {
        case .codeBlock?:
            return Self.code(leaf)
        case .thematicBreak?:
            return ReplyBlock(kind: .rule, text: AttributedString())
        default:
            return text(leaf)
        }
    }

    private static func code(_ leaf: Leaf) -> ReplyBlock {
        var code = leaf.runs.map(\.text).joined()
        // The parser ends every code block with the newline that closed its
        // last line (probed 2026-10-09); the box has its own bottom edge.
        if code.last?.isNewline == true { code.removeLast() }
        return ReplyBlock(kind: .code, text: AttributedString(code))
    }

    private mutating func text(_ leaf: Leaf) -> ReplyBlock? {
        let runs = Self.withoutTrailingNewlines(leaf.runs)
        guard !runs.isEmpty else { return nil }
        if case .header(let level)? = leaf.kind {
            return ReplyBlock(kind: .heading(level: level), text: ReplyInline.attributed(runs, font: Self.headingFont(level)))
        }
        return ReplyBlock(kind: placement(of: leaf), text: ReplyInline.attributed(runs))
    }

    /// A paragraph, or the first one of a list item (which brings the item's
    /// bullet or number with it), or one inside a quote.
    private mutating func placement(of leaf: Leaf) -> ReplyBlock.Kind {
        switch leaf.kind {
        case .tableRow?, .tableHeaderRow?: return .tableRow
        default: break
        }
        let enclosing = leaf.enclosing
        if let item = enclosing.first(where: { if case .listItem = $0.kind { true } else { false } }),
           case .listItem(let ordinal) = item.kind,
           announcedItems.insert(item.identity).inserted {
            let lists = enclosing.filter { $0.kind == .orderedList || $0.kind == .unorderedList }
            let depth = max(lists.count - 1, 0)
            let bullets = ["•", "◦", "▪"]
            let marker = lists.first?.kind == .orderedList ? "\(ordinal)." : bullets[min(depth, bullets.count - 1)]
            return .listItem(depth: depth, marker: marker)
        }
        return enclosing.contains { $0.kind == .blockQuote } ? .quote : .paragraph
    }

    /// Headings are sized modestly: a reply is a chat message, not a document.
    private static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title3.weight(.semibold)
        case 2: .headline
        default: .body.weight(.semibold)
        }
    }

    private static func withoutTrailingNewlines(_ runs: [ReplyInlineRun]) -> [ReplyInlineRun] {
        var runs = runs
        while var tail = runs.popLast() {
            while tail.text.last?.isNewline == true { tail.text.removeLast() }
            if !tail.text.isEmpty {
                runs.append(tail)
                break
            }
        }
        return runs
    }
}

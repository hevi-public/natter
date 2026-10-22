import Foundation

/// One run of what the agent says, and where in the reply it came from.
///
/// The spoken text of a reply is always a subsequence of its raw text, with
/// nothing added but the newlines `SpokenReplyFilter` puts between a `<say>`
/// and what surrounds it. Every transformation it makes — a link read as its
/// label, a URL as its host, a heading without its `#` — is a deletion, so a
/// piece's text is exactly the raw text at `rawRange`, scalar for scalar.
public struct SpokenPiece: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// The reply's own words: shown in the bubble and spoken.
        case prose
        /// From inside `<say>…</say>`: spoken, not shown. `narrates` is the raw
        /// range of the fence or table the narration follows — only whitespace
        /// and other `<say>` elements between — so a read-along highlight has a
        /// visible block to light up (natter#135). Nil when it follows neither.
        case say(narrates: Range<Int>?)
    }

    /// What to speak. Never empty.
    public var text: String
    /// Where `text` came from, in UTF-16 code units from the start of the
    /// content block: the reply row's text, which is the block's deltas
    /// appended verbatim. UTF-16 so that it is an `NSRange` and a
    /// `String.Index(utf16Offset:in:)` away; a `Character` count would change
    /// meaning when a delta ends inside an emoji sequence.
    ///
    /// Empty (`n..<n`) for the one thing that came from nowhere: the newline
    /// `SpokenReplyFilter` adds at the edges of a `<say>` so that narration and
    /// prose never share a sentence.
    public var rawRange: Range<Int>
    public var source: Source

    public init(text: String, rawRange: Range<Int>, source: Source) {
        self.text = text
        self.rawRange = rawRange
        self.source = source
    }
}

/// Decides, as a reply streams in, what of it is spoken (ADR 0021, part A).
/// Prose is spoken exactly as written, minus Markdown syntax that has no spoken
/// form. Fenced code and tables are not spoken. `<say>…</say>` is spoken, and
/// is what the bubble will not show.
///
/// It sits in front of `SentenceChunker` on the reply path only — never in
/// `SpeechPipeline` or `VoiceClient.speak`, which serve approval announcements
/// and `present` steps too (ADR 0021 decision 5).
///
/// ## Feeding it
///
/// `feed` takes each delta as it arrives, at any split: a fence, a tag or an
/// emoji may be cut anywhere. `flush` ends a content block, decides everything
/// still held back and starts the next block at offset zero. `discard` drops
/// everything. Decisions are made on the text received so far plus, at `flush`,
/// the knowledge that nothing more is coming, so the same text gives the same
/// spoken text however it is split.
///
/// ## What is held back
///
/// Only what cannot be decided yet:
///
/// - the first characters of a line, which say what kind of line it is (a
///   newline itself is never held, so a sentence ends when its line does);
/// - a line that starts with ``` or `~~~` until its end, and a line that starts
///   with `|` until the line after it is known, because a table's header can
///   only be told from prose by its delimiter row;
/// - inside a line, a `[` until its link closes or fails to (in narration a
///   `</say>` makes it fail), a `*` or `_` run and a backtick run until the
///   character after it, an `h` or a `<` until it is clear whether a URL or a
///   tag begins, a URL until it ends, a `!` until the character after it. None
///   of these is held past the end of its line, so a stray `[` cannot silence a
///   paragraph; the long ones are also capped (a `[` waits for at most 400
///   characters of label and 1,200 of destination, a URL for 2,048), and a
///   pending link can still hold back several sentences.
///
/// ## Markdown it reads
///
/// - **Fences:** a line of three or more backticks or tildes, indented by
///   anything, and for backticks with no backtick after it, opens a fence; a
///   line of at least as many of the same character and nothing else closes it.
///   The fence and its lines are not spoken. An unclosed fence is not spoken at all. An indented
///   code block (four spaces) is not a fence: indentation also means a nested
///   list, and mistaking its items for code would silently drop them.
/// - **Tables:** a line starting with `|` followed by a delimiter row
///   (`|---|:-:|`) starts a table; each following line that starts with `|` is a
///   row. All of it is silent. A `|` line with no delimiter row is prose, also
///   at the end of the block.
/// - **`<say>`:** `<say>` opens narration only as the first thing on a line,
///   after any list or quote marker. `</say>` closes it wherever it is: inside
///   an inline code span, which it ends, and inside a link's or an image's label
///   or destination, which it cuts, so that is no link and is spoken as written.
///   Inside a fence everything is code, and inside `<say>` everything is spoken
///   text apart from `</say>`: the outermost construct wins. An unclosed
///   `<say>` is spoken.
/// - **Inline:** a link is its label and an image its alt text; a bare
///   `http(s)://` URL is its host; `*` and `_` emphasis, inline-code backticks,
///   a heading's `#`s, `-` `*` `+` `1.` `1)` markers, a quote's `>` and a line
///   of `---`, `***` or `___` are dropped. Inline code is otherwise spoken as
///   written.
///
/// Nothing else is touched, so a reply with none of this in it comes out
/// byte for byte as it went in. `SentenceChunker.cleanForSpeech` still runs
/// downstream on every sentence and still strips every `#`, `*` and backtick
/// there, including the `#` of "issue #135": that is outside this filter's
/// reach (ADR 0021, consequences).
public struct SpokenReplyFilter: Sendable {
    enum Mode: Equatable, Sendable {
        /// At the start of a line, before its kind is known.
        case lineStart
        /// Inside a line of prose (or of narration).
        case lineBody
        /// Inside a fenced block: whole lines are dropped.
        case fence(Fence)
        /// Inside a table: whole rows are dropped.
        case table(Table)
    }

    struct Fence: Equatable, Sendable {
        var marker: Unicode.Scalar
        var length: Int
        /// Offset of the opening line, for `narrates`.
        var start: Int
    }

    struct Table: Equatable, Sendable {
        var start: Int
        /// Offset just past the last row so far.
        var end: Int
    }

    /// Set between `<say>` and `</say>`.
    struct Say: Equatable, Sendable {
        var narrates: Range<Int>?
        /// Offset of the `<` of the `<say>` that opened it, behind any indent: where
        /// the element the bubble leaves out begins (`ReplySay`, natter#269).
        var start: Int
    }

    var buffer = ReplyBuffer()
    var mode = Mode.lineStart
    var say: Say?
    /// While inside an inline code span, the length of the backtick run that closes it.
    var codeSpan: Int?
    /// The raw range of the last fence or table, until prose is spoken after it.
    var lastBlock: Range<Int>?
    /// Nothing has been spoken yet, or the last thing spoken was a newline.
    var endsClean = true
    var pieces: [SpokenPiece] = []
    /// Every `<say>` element closed in this block, from the `<` of `<say>` to just
    /// past the `>` of `</say>`. Nothing spoken depends on it: it is what
    /// `ReplySay` takes out of the bubble (natter#269), so the two read one grammar.
    var elements: [Range<Int>] = []
    /// False only in `sayElements`, which wants the elements and not the speech:
    /// what is decided is consumed without being made into pieces, the most of
    /// the filter's cost (natter#269, measured in NatterSpeech's README).
    private var speaks = true

    public init() {}

    /// Takes the next delta and returns what can now be spoken.
    public mutating func feed(_ delta: String) -> [SpokenPiece] {
        buffer.append(delta)
        drain(final: false)
        return takePieces()
    }

    /// The content block has ended: decides what was still held back, returns
    /// what is spoken, and starts over.
    public mutating func flush() -> [SpokenPiece] {
        drain(final: true)
        let rest = takePieces()
        self = SpokenReplyFilter()
        return rest
    }

    /// Drops everything held and starts over: a new send, a barge-in.
    public mutating func discard() {
        self = SpokenReplyFilter()
    }

    // MARK: what is not shown

    /// The `<say>` elements of `text`, read as one content block, as UTF-16 ranges:
    /// what the bubble leaves out (`ReplySay`, ADR 0021 part B, natter#269). Each
    /// closed element runs from the `<` of its `<say>` to just past its `</say>`.
    /// After them, from the `<` to the end, either a `<say>` with no `</say>` yet, or,
    /// while the reply is still arriving (`isComplete` false), a `<`, `<s`, `<sa` or
    /// `<say` that opens a line and may yet be a tag. Once the reply is complete that
    /// last is text, spoken and shown.
    static func sayElements(in text: String, isComplete: Bool) -> [Range<Int>] {
        var filter = SpokenReplyFilter()
        filter.speaks = false
        // A line at a time, so the buffer is compacted at every line: one delta of a
        // long reply made a link's removal shift the rest of the reply each time. The
        // result is the same at any split (`FilterHarness.splitProblems`).
        let scalars = text.unicodeScalars
        var lineStart = scalars.startIndex
        while let newline = scalars[lineStart...].firstIndex(of: "\n") {
            let next = scalars.index(after: newline)
            filter.absorb(String(scalars[lineStart..<next]))
            lineStart = next
        }
        filter.absorb(String(scalars[lineStart...]))
        // Complete: read the end as `flush` does, so nothing is held back any more.
        if isComplete { filter.drain(final: true) }
        let end = filter.buffer.nextOffset
        if let open = filter.say { return filter.elements + [open.start..<end] }
        if let start = filter.heldOpenerStart { return filter.elements + [start..<end] }
        return filter.elements
    }

    /// Takes a delta and decides what it can, as `feed` does, keeping no pieces.
    private mutating func absorb(_ delta: String) {
        buffer.append(delta)
        drain(final: false)
        pieces.removeAll(keepingCapacity: true)
    }

    /// Where a line's content starts with what may be the start of `<say>`, held
    /// back to learn whether it is: the offset of its `<`.
    private var heldOpenerStart: Int? {
        guard mode == .lineStart, say == nil else { return nil }
        let indent = buffer.blanks(from: 0)
        guard indent < buffer.count, case .needMore = buffer.literal("<say>", at: indent) else { return nil }
        return buffer[indent].offset
    }

    // MARK: the loop

    private mutating func drain(final: Bool) {
        var stalled = 0
        while buffer.count > 0 {
            let before = (buffer.count, mode)
            guard step(final: final) else { break }
            if buffer.count == before.0 && mode == before.1 {
                stalled += 1
                if stalled > 3 {
                    // Not reachable while every step consumes a cell or changes the
                    // mode; a debug build traps here, so the fuzz tests would fail on
                    // it. Speaking the cell is the way out that loses nothing, rather
                    // than freezing the voice client's actor.
                    assertionFailure("SpokenReplyFilter made no progress in \(mode)")
                    emit(1)
                    mode = .lineBody
                    stalled = 0
                }
            } else {
                stalled = 0
            }
        }
        buffer.compact()
    }

    private mutating func step(final: Bool) -> Bool {
        switch mode {
        case .lineStart: return stepLineStart(final: final)
        case .lineBody: return stepBody(final: final)
        case .fence(let fence): return stepFence(fence, final: final)
        case .table(let table): return stepTable(table, final: final)
        }
    }

    private mutating func takePieces() -> [SpokenPiece] {
        defer { pieces = [] }
        return pieces
    }

    // MARK: speaking

    var currentSource: SpokenPiece.Source {
        say.map { .say(narrates: $0.narrates) } ?? .prose
    }

    /// Speaks the next `n` cells.
    mutating func emit(_ n: Int) {
        guard speaks else {
            buffer.advance(n)
            return
        }
        let source = currentSource
        for k in 0..<n { put(buffer[k], as: source) }
        buffer.advance(n)
    }

    private mutating func put(_ cell: ReplyCell, as source: SpokenPiece.Source) {
        if let last = pieces.last, last.source == source,
           !last.rawRange.isEmpty, last.rawRange.upperBound == cell.offset {
            pieces[pieces.count - 1].text.unicodeScalars.append(cell.scalar)
            pieces[pieces.count - 1].rawRange = last.rawRange.lowerBound..<cell.end
        } else {
            pieces.append(SpokenPiece(
                text: String(cell.scalar), rawRange: cell.offset..<cell.end, source: source))
        }
        endsClean = cell.scalar == "\n"
        // Prose after a block means a `<say>` further on no longer follows it.
        if source == .prose, !cell.scalar.properties.isWhitespace { lastBlock = nil }
    }

    /// A newline from nowhere, at the next cell, unless one was just spoken.
    mutating func separate(as source: SpokenPiece.Source) {
        guard !endsClean else { return }
        let at = buffer[0].offset
        pieces.append(SpokenPiece(text: "\n", rawRange: at..<at, source: source))
        endsClean = true
    }
}

import Foundation

// The inline layer of `SpokenReplyFilter`: inside one line of prose or
// narration, what has no spoken form (emphasis marks, the backticks of inline
// code, a link's brackets and destination, a URL's path) is deleted and
// everything else is spoken as written. Every hold-back here ends with the line.

extension SpokenReplyFilter {
    mutating func stepBody(final: Bool) -> Bool {
        let first = buffer[0].scalar
        if first == "\n" {
            // Never held: the sentence ends here, and the chunker should be told now.
            emit(1)
            codeSpan = nil
            mode = .lineStart
            return true
        }
        if first == "<", say != nil, let handled = stepSayEnd(final: final) { return handled }
        if let ticks = codeSpan { return stepCodeSpan(ticks: ticks, final: final) }
        switch first {
        case "`": return openCodeSpan(final: final)
        case "*", "_": return stepEmphasis(final: final)
        case "<": return stepAngle(final: final)
        case "[": return stepBracket(final: final)
        case "!": return stepImage(final: final)
        case "h", "H": return stepURL(final: final)
        default:
            emit(1)
            return true
        }
    }

    // MARK: inline code

    /// A backtick run opens a span that the same run closes. Inside it nothing
    /// is markup — not `<say>`, not `**` — and the text is spoken as written;
    /// only the backticks go. A span the line ends on is closed by the newline.
    private mutating func openCodeSpan(final: Bool) -> Bool {
        let run = buffer.run(of: "`", from: 0)
        if buffer.scalar(run) == nil, !final { return false }
        buffer.advance(run)
        codeSpan = run
        return true
    }

    private mutating func stepCodeSpan(ticks: Int, final: Bool) -> Bool {
        guard buffer[0].scalar == "`" else {
            emit(1)
            return true
        }
        let run = buffer.run(of: "`", from: 0)
        if buffer.scalar(run) == nil, !final { return false }
        if run == ticks {
            buffer.advance(run)
            codeSpan = nil
        } else {
            emit(run)
        }
        return true
    }

    // MARK: emphasis

    private mutating func stepEmphasis(final: Bool) -> Bool {
        let mark = buffer[0].scalar
        let run = buffer.run(of: mark, from: 0)
        let next = buffer.scalar(run)
        if next == nil, !final { return false }
        if ReplyMarkup.isEmphasisDelimiter(mark, previous: buffer.previous, next: next) {
            buffer.advance(run)
        } else {
            emit(run)
        }
        return true
    }

    // MARK: `</say>` and `<https://…>`

    /// `</say>` ends the narration wherever it stands — inside an inline code span
    /// too, and that ends the span. An unbalanced backtick in narration ("Use the
    /// `foo") must not swallow the tag: that kept the narration open, and the fence
    /// after it was read aloud. Nor may a link's label or destination (`ReplyBuffer.link`
    /// stops at the tag), whose text is removed unread. Nil when the tag is not here
    /// (ADR 0021, details).
    private mutating func stepSayEnd(final: Bool) -> Bool? {
        switch buffer.literal("</say>", at: 0).settled(final: final) {
        case .found(let end):
            separate(as: currentSource)
            if let open = say { elements.append(open.start..<buffer[end - 1].end) }
            buffer.advance(end)
            say = nil
            codeSpan = nil
            return true
        case .needMore:
            return false
        case .absent:
            return nil
        }
    }

    private mutating func stepAngle(final: Bool) -> Bool {
        switch buffer.autolink(final: final) {
        case .found(let url):
            speakHost(of: url, through: url.rawEnd + 1)
        case .needMore:
            return false
        case .absent:
            emit(1)
        }
        return true
    }

    // MARK: links and URLs

    private mutating func stepBracket(final: Bool) -> Bool {
        switch buffer.link(narrating: say != nil, final: final) {
        case .needMore:
            return false
        case .absent:
            emit(1)
        case .found(let link):
            // The label is left in the buffer to be read like any other text, so
            // emphasis and URLs inside it are handled; what goes is the brackets
            // and the destination.
            buffer.remove(link.labelEnd..<link.end)
            buffer.advance(1)
        }
        return true
    }

    /// `![alt](url)`: an image is spoken as its alt text, so the `!` goes with the
    /// rest of its syntax. A `!` waits for the character after it, which costs a
    /// sentence nothing: the chunker ends one at whitespace after the mark.
    private mutating func stepImage(final: Bool) -> Bool {
        guard let next = buffer.scalar(1) else {
            guard final else { return false }
            emit(1)
            return true
        }
        guard next == "[" else {
            emit(1)
            return true
        }
        switch buffer.link(at: 1, narrating: say != nil, final: final) {
        case .needMore:
            return false
        case .absent:
            emit(1)
        case .found(let link):
            buffer.remove(link.labelEnd..<link.end)
            buffer.advance(2)
        }
        return true
    }

    private mutating func stepURL(final: Bool) -> Bool {
        if let before = buffer.previous, ReplyMarkup.isAlphanumeric(before) {
            emit(1)
            return true
        }
        switch buffer.url(at: 0, final: final) {
        case .found(let url): speakHost(of: url, through: url.end)
        case .needMore: return false
        case .absent: emit(1)
        }
        return true
    }

    /// Speaks a URL's host and drops the rest of it, up to `end`: the scheme and
    /// credentials before the host, the port and path after it.
    private mutating func speakHost(of url: ReplyBuffer.URLToken, through end: Int) {
        buffer.advance(url.host.lowerBound)
        emit(url.host.count)
        buffer.advance(end - url.host.upperBound)
    }
}

extension ReplyBuffer {
    /// `[label](destination)` at `start` (the first cell, or the second for an
    /// image): where the label ends and where the link does, as distances from the
    /// first cell. Nested brackets in the label are balanced; a newline ends the
    /// search, so a bracket that is not a link is released at the end of its line
    /// at the latest. In narration a `</say>` ends it too, in the label or in the
    /// destination: the tag closes the narration wherever it stands, so no link
    /// reaches across it and the text it cuts is spoken as written.
    struct Link {
        var labelEnd: Int
        var end: Int
    }

    /// A bare URL: where its host is, where it ends once the punctuation after it
    /// is taken off, and where it would end before that.
    struct URLToken {
        var host: Range<Int>
        var end: Int
        var rawEnd: Int
    }

    func link(at start: Int = 0, narrating: Bool = false, final: Bool) -> Probe<Link> {
        var depth = 0
        var at = start + 1
        while true {
            guard let next = scalar(at) else { return final ? .absent : .needMore }
            if at - start > ReplyMarkup.maxLinkLabel || next == "\n" { return .absent }
            if narrating, next == "<", endsNarration(at: at) { return .absent }
            if next == "[" {
                depth += 1
            } else if next == "]" {
                if depth == 0 { return destination(after: at, narrating: narrating, final: final) }
                depth -= 1
            }
            at += 1
        }
    }

    private func destination(after close: Int, narrating: Bool, final: Bool) -> Probe<Link> {
        guard let open = scalar(close + 1) else { return final ? .absent : .needMore }
        guard open == "(" else { return .absent }
        var depth = 0
        var at = close + 2
        while true {
            guard let next = scalar(at) else { return final ? .absent : .needMore }
            if at - close > ReplyMarkup.maxLinkDestination || next == "\n" { return .absent }
            if narrating, next == "<", endsNarration(at: at) { return .absent }
            if next == "(" {
                depth += 1
            } else if next == ")" {
                if depth == 0 { return .found(Link(labelEnd: close, end: at + 1)) }
                depth -= 1
            }
            at += 1
        }
    }

    /// Whether a `</say>` starts at `k`, for a search that must stop where the
    /// narration does. A tag cut short by the end of the text is not one yet, and the
    /// search reaching the end of the text is what holds it back until it is.
    private func endsNarration(at k: Int) -> Bool {
        if case .found = literal("</say>", at: k) { return true }
        return false
    }

    /// `http://` or `https://` at `k`, and the distance just past it.
    func scheme(at k: Int) -> Probe<Int> {
        switch literal("http", at: k, caseInsensitive: true) {
        case .absent:
            return .absent
        case .needMore:
            return .needMore
        case .found(let afterName):
            guard let next = scalar(afterName) else { return .needMore }
            let secure = ReplyMarkup.lowercased(next) == "s"
            return literal("://", at: afterName + (secure ? 1 : 0))
        }
    }

    func url(at start: Int, final: Bool) -> Probe<URLToken> {
        let afterScheme: Int
        switch scheme(at: start).settled(final: final) {
        case .found(let end): afterScheme = end
        case .absent: return .absent
        case .needMore: return .needMore
        }
        var rawEnd = afterScheme
        while let next = scalar(rawEnd), !ReplyMarkup.endsURL(next) {
            rawEnd += 1
            if rawEnd - start > ReplyMarkup.maxURL { return .absent }
        }
        if scalar(rawEnd) == nil, !final { return .needMore }
        let text = (afterScheme..<rawEnd).map { self[$0].scalar }
        let length = ReplyMarkup.urlLength(trimming: text)
        guard let host = ReplyMarkup.hostRange(in: Array(text[..<length])) else { return .absent }
        return .found(URLToken(
            host: (afterScheme + host.lowerBound)..<(afterScheme + host.upperBound),
            end: afterScheme + length, rawEnd: rawEnd))
    }

    /// `<https://…>`: a URL the writer fenced off with angle brackets.
    func autolink(final: Bool) -> Probe<URLToken> {
        switch url(at: 1, final: final) {
        case .found(let token): return scalar(token.rawEnd) == ">" ? .found(token) : .absent
        case .absent: return .absent
        case .needMore: return .needMore
        }
    }
}

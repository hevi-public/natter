import Foundation

/// The character-level rules `SpokenReplyFilter` reads Markdown by. Pure
/// functions on scalars and short arrays, so each can be read (and tested
/// through the filter) without the streaming around it.
enum ReplyMarkup {
    /// Longest `[label]` and `(destination)` of a link the filter will wait
    /// for. Past it the bracket is ordinary text: a stray `[` must not hold a
    /// paragraph back while a link that never closes is waited for.
    static let maxLinkLabel = 400
    static let maxLinkDestination = 1_200
    /// Longest bare URL the filter will hold back to find its host.
    static let maxURL = 2_048

    // MARK: character classes

    /// A space, a tab or a carriage return. A newline is not blank: it ends a line.
    static func isBlank(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar == "\t" || scalar == "\r"
    }

    static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    /// CommonMark's "punctuation": anything in a Unicode P or S category.
    static func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }

    static func lowercased(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        ("A"..."Z").contains(scalar) ? Unicode.Scalar(UInt8(scalar.value + 32)) : scalar
    }

    // MARK: emphasis

    /// Whether a run of `*` or `_` is an emphasis delimiter and so has no
    /// spoken form, by CommonMark's flanking rules, without matching the run
    /// to a partner. A `*` between spaces ("2 * 3") and a `_` inside a word
    /// ("snake_case") are text and stay. `previous` and `next` are the scalars
    /// on either side of the whole run; nil is a line edge, which counts as
    /// whitespace.
    static func isEmphasisDelimiter(
        _ mark: Unicode.Scalar, previous: Unicode.Scalar?, next: Unicode.Scalar?
    ) -> Bool {
        let spaceBefore = previous.map { $0.properties.isWhitespace } ?? true
        let spaceAfter = next.map { $0.properties.isWhitespace } ?? true
        let punctuationBefore = previous.map(isPunctuation) ?? false
        let punctuationAfter = next.map(isPunctuation) ?? false
        let opens = !spaceAfter && (!punctuationAfter || spaceBefore || punctuationBefore)
        let closes = !spaceBefore && (!punctuationBefore || spaceAfter || punctuationAfter)
        if mark == "*" { return opens || closes }
        return (opens && (!closes || punctuationBefore)) || (closes && (!opens || punctuationAfter))
    }

    // MARK: tables

    /// A scalar a table's delimiter row may be made of.
    static func isDelimiterCharacter(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "|" || scalar == "-" || scalar == ":" || isBlank(scalar)
    }

    /// GFM's delimiter row (`|---|:-:|`): cells of dashes with an optional colon
    /// at either end, at least one pipe. Whether its cell count matches the
    /// header's is not checked.
    static func isDelimiterRow(_ row: String) -> Bool {
        guard row.contains("|") else { return false }
        var cells = row.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r")) }
        if cells.first == "" { cells.removeFirst() }
        if cells.last == "" { cells.removeLast() }
        return !cells.isEmpty && cells.allSatisfy(isDelimiterCell)
    }

    private static func isDelimiterCell(_ cell: String) -> Bool {
        var dashes = Substring(cell)
        if dashes.first == ":" { dashes = dashes.dropFirst() }
        if dashes.last == ":" { dashes = dashes.dropLast() }
        return !dashes.isEmpty && dashes.allSatisfy { $0 == "-" }
    }

    // MARK: URLs

    /// Where a bare URL stops: whitespace, or a character that closes the thing
    /// it was written inside (`<url>`, `"url"`, a code span).
    static func endsURL(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || scalar == "<" || scalar == ">" || scalar == "\"" || scalar == "`"
    }

    /// How much of `token` is the URL, once the punctuation a sentence puts
    /// after one ("see https://x.org/a.", "(https://x.org)") is taken off the
    /// end. A closing bracket is kept when the URL opened one itself, as
    /// Wikipedia's do.
    static func urlLength(trimming token: [Unicode.Scalar]) -> Int {
        var length = token.count
        while length > 0 {
            let last = token[length - 1]
            if ".,;:!?'*_~".unicodeScalars.contains(last) {
                length -= 1
            } else if (last == ")" || last == "]") && closes(last, outnumber: token[..<length]) {
                length -= 1
            } else {
                break
            }
        }
        return length
    }

    private static func closes(_ closer: Unicode.Scalar, outnumber url: ArraySlice<Unicode.Scalar>) -> Bool {
        let opener: Unicode.Scalar = closer == ")" ? "(" : "["
        return url.filter { $0 == closer }.count > url.filter { $0 == opener }.count
    }

    /// The host within a URL's text after `://`: no credentials, no port, no
    /// path. Nil if there is none. Credentials are not read out, which is a
    /// property worth having when a reply quotes `https://user:secret@host/`.
    static func hostRange(in token: [Unicode.Scalar]) -> Range<Int>? {
        let authorityEnd = token.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? token.count
        let authority = token[..<authorityEnd]
        let start = authority.lastIndex(of: "@").map { $0 + 1 } ?? 0
        var end = authorityEnd
        if start < authorityEnd, token[start] == "[" {
            // An IPv6 literal keeps its brackets; its colons are not a port's.
            if let close = authority[start...].firstIndex(of: "]") { end = close + 1 }
        } else if let colon = authority[start...].firstIndex(of: ":") {
            end = colon
        }
        return start < end ? start..<end : nil
    }
}

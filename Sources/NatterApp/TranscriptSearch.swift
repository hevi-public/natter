import Foundation
import NatterProtocol

// TranscriptSearch (natter#244) — what "find in the conversation" means, as
// pure functions over `[ChatTurn]`. `TranscriptFind` (the find bar's state)
// and the bubbles' outline are thin layers over these, so the rules live here
// and the tests pin them.
//
// The unit of a match is a TURN, not an occurrence: the count is the number of
// turns that contain the query, and a turn that holds it three times is one.
// That is v1's honest size — marking the term inside a bubble needs the raw →
// rendered range mapping natter#135 is building (NatterApp's README, "Raw text
// and the rendered text").
enum TranscriptSearch {
    enum Direction { case next, previous }

    /// How a turn is drawn while a search is open. The outline is an overlay on
    /// the bubble, so a mark never changes a row's size.
    enum Mark: Equatable { case none, match, current }

    /// The turns that match `query`, oldest first.
    ///
    /// A user or assistant turn matches when its RAW text — `ChatTurn.text`, the
    /// source an assistant's Markdown is read from (natter#188), not what the
    /// bubble shows — contains the query, ignoring case and diacritics: `cafe`
    /// finds `Café`, and `CAFÉ` finds `cafe`. A notice (a tool row, an approval's
    /// outcome, an error) is the app talking about itself and never matches.
    /// An empty query matches nothing; any other is taken as typed, spaces
    /// included, so `hello w` finds `hello world` and not `helloworld`.
    ///
    /// Both sides are folded (`fold`) and the folded bytes searched, so what
    /// matches is Foundation's own idea of case and diacritics, with no locale,
    /// and does not depend on the machine's language settings
    /// (`localizedStandardContains` does, and a test of it would too).
    /// This function folds every text it is given; `TranscriptFind` folds each
    /// turn once and keeps the result.
    static func matches(query: String, in turns: [ChatTurn]) -> [ChatTurn.ID] {
        let needle = fold(query)
        guard !needle.isEmpty else { return [] }
        return turns.compactMap { isSearched($0) && contains(fold($0.text), needle) ? $0.id : nil }
    }

    /// Whether a search reads this turn at all: what the user said and what the
    /// assistant said. A notice never matches.
    static func isSearched(_ turn: ChatTurn) -> Bool {
        switch turn.role {
        case .user, .assistant:
            return true
        case .notice:
            // Exhaustive on purpose: a new role is a compile error here, not a
            // silently searched (or silently skipped) kind of turn.
            return false
        }
    }

    /// `text` with case and diacritics folded away, as UTF-8: `Café` and `CAFÉ`
    /// and `cafe` fold to the same bytes.
    ///
    /// Why fold, and not call `range(of:options:)` on each turn: with case and
    /// diacritics ignored that call costs about 170 ns a byte of text when
    /// nothing matches (measured 2026-10-10, Apple silicon, release and debug
    /// alike, a few runs each with other builds running on the machine, so good
    /// to a factor of two: 4 to 6 ms for 100 turns of 300 characters, 21 to
    /// 27 ms for 500, 190 to 330 ms for 2,000 of 600), and it would run over the
    /// whole conversation for every keystroke and every draw. Folding costs a
    /// tenth of that or less, once per text (2 to 29 ms for the 2,000), and
    /// `memmem` over folded bytes is cheaper still: 2 ms or less for 2,000
    /// turns, whatever the query holds.
    static func fold(_ text: String) -> [UInt8] {
        Array(text.folding(options: foldingOptions, locale: nil).utf8)
    }

    /// Whether `haystack` holds `needle`, both folded. Never for an empty needle.
    static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }
        return haystack.withUnsafeBytes { hay in
            needle.withUnsafeBytes { pin in
                memmem(hay.baseAddress, hay.count, pin.baseAddress, pin.count) != nil
            }
        }
    }

    private static let foldingOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// The match the count calls current: the one the user last landed on while
    /// it is still a match, otherwise the newest. Derived at draw time rather
    /// than kept up to date, so a reply that streams in and starts matching
    /// changes the count and nothing else (natter#244: the current match stays
    /// put while turns arrive).
    static func shown(current: ChatTurn.ID?, in matches: [ChatTurn.ID]) -> ChatTurn.ID? {
        if let current, matches.contains(current) { return current }
        return matches.last
    }

    /// The match to land on when the user steps. `matches` is oldest first,
    /// `next` goes toward the newest and wraps from the newest to the oldest,
    /// `previous` the other way. With nothing shown yet, `next` starts at the
    /// oldest and `previous` at the newest.
    static func step(from shown: ChatTurn.ID?, through matches: [ChatTurn.ID], _ direction: Direction) -> ChatTurn.ID? {
        guard !matches.isEmpty else { return nil }
        guard let shown, let at = matches.firstIndex(of: shown) else {
            return direction == .next ? matches.first : matches.last
        }
        let count = matches.count
        switch direction {
        case .next: return matches[(at + 1) % count]
        case .previous: return matches[(at + count - 1) % count]
        }
    }

    /// The current match after the query was edited. Typing narrows a search,
    /// and the view should not leave the turn the user is looking at for as
    /// long as that turn still matches. When it no longer does, the first
    /// match after it in the conversation, so the user keeps their place; with
    /// none after it (or if the turn is gone), the newest. With no previous
    /// match, the newest, which is where a conversation is read from.
    static func settle(from previous: ChatTurn.ID?, in turns: [ChatTurn], matches: [ChatTurn.ID]) -> ChatTurn.ID? {
        guard let previous else { return matches.last }
        guard let from = turns.firstIndex(where: { $0.id == previous }) else { return matches.last }
        // At or after it: the turn itself, if it still matches, comes first.
        let matched = Set(matches)
        return turns[from...].first { matched.contains($0.id) }?.id ?? matches.last
    }

    /// A search as the view reads it. Built afresh from the transcript each
    /// time the chat is drawn, and never stored: nothing in it can go stale
    /// while a reply streams in.
    struct Found {
        /// Matching turns, oldest first.
        let matches: [ChatTurn.ID]
        /// The match the count calls current (`TranscriptSearch.shown`).
        let shown: ChatTurn.ID?
        private let matched: Set<ChatTurn.ID>

        static let nothing = Found(matches: [], shown: nil)

        init(matches: [ChatTurn.ID], shown: ChatTurn.ID?) {
            self.matches = matches
            self.shown = shown
            self.matched = Set(matches)
        }

        var count: Int { matches.count }

        /// 1-based place of the current match among the matches, for "3 of 12".
        var position: Int? {
            shown.flatMap { matches.firstIndex(of: $0) }.map { $0 + 1 }
        }

        func mark(for id: ChatTurn.ID) -> Mark {
            if id == shown { return .current }
            return matched.contains(id) ? .match : .none
        }
    }
}

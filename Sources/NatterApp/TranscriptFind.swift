import Foundation
import NatterProtocol

/// The state of the find bar (natter#244): whether it is open, what was typed,
/// and which match the user last landed on. Everything that decides something
/// is in `TranscriptSearch`; this holds the answers between the user's actions.
///
/// It holds ONLY what a user action sets. The matches themselves are not here:
/// `ChatView` derives them from `viewModel.transcript` each time it draws
/// (`found(in:)`), so a delta streaming into a reply publishes nothing from
/// this object and re-draws nothing it would not re-draw anyway, and "the
/// current match stays put while turns arrive" is true by construction:
/// `current` is an id, and the position the count shows is looked up from it.
///
/// Scrolling is asked for through `jump`, and only ever from a user action:
/// typing a query that moves the current match, or a step. The transcript
/// changing never asks for one, because a jump unpins the follow
/// (`TranscriptViewKit.TranscriptView`'s JUMP rule) and a reply must not be
/// able to do that on its own.
@MainActor
final class TranscriptFind: ObservableObject {
    /// Where the transcript should scroll to. `token` makes two jumps to the
    /// same turn distinct: an equal value would not fire a SwiftUI `onChange`,
    /// and stepping onto the only match, after scrolling away from it, must
    /// scroll back.
    struct Jump: Equatable {
        let id: ChatTurn.ID
        let token: Int
    }

    @Published private(set) var isOpen = false
    @Published private(set) var query = ""
    /// The match the user last landed on, or nil. Not necessarily a match any
    /// more (see `TranscriptSearch.shown`).
    @Published private(set) var current: ChatTurn.ID?
    @Published private(set) var jump: Jump?
    /// Bumped to ask the find field for the keyboard: on open, and when ⌘F is
    /// pressed with the bar already open.
    @Published private(set) var focusRequest = 0

    /// The conversation's turns, read when the user acts (`setQuery`, `step`).
    /// Set by `ChatView`, through the model: the view model behind a chat is
    /// replaced when the engine is rebuilt (a mic-mode change), and this object
    /// outlives that, the same reason `KeyMonitor` resolves its engine at event
    /// time.
    var turns: () -> [ChatTurn] = { [] }

    /// Whether the window this chat is in is the key window, kept by `ChatView`
    /// from its `controlActiveState`. The Edit menu's Find commands
    /// (`AppModel.keyChatFind`) act only while it is. Not published: it
    /// changes with every window switch and nothing draws it.
    var isInKeyWindow = false

    /// Jumps asked for so far. Never reset, so a token is never reused, not
    /// even across a close and a reopen.
    private var jumps = 0

    /// Opens the bar, or gives the field the keyboard again if it is open.
    func open() {
        isOpen = true
        focusRequest += 1
    }

    /// Closes the bar and forgets the search: no highlight is left behind, and
    /// ⌘F starts empty. (`jump` stays: it is a past request, and the next one
    /// carries a new token.)
    func close() {
        isOpen = false
        query = ""
        current = nil
        folded = FoldedTurns()
    }

    /// The user edited the query. The current match stays where it is while it
    /// still matches, so typing on does not move the view (`TranscriptSearch.settle`);
    /// when it moves, the transcript scrolls to the new one.
    func setQuery(_ new: String) {
        guard new != query else { return }
        query = new
        let turns = turns()
        let settled = TranscriptSearch.settle(from: current, in: turns, matches: matchingTurns(in: turns))
        guard settled != current else { return }
        current = settled
        if let settled { land(on: settled) }
    }

    /// Moves to the next or previous match, wrapping, and scrolls there. Does
    /// nothing while closed or with no match.
    func step(_ direction: TranscriptSearch.Direction) {
        guard isOpen else { return }
        let matches = matchingTurns(in: turns())
        guard let target = TranscriptSearch.step(
            from: TranscriptSearch.shown(current: current, in: matches),
            through: matches, direction)
        else { return }
        current = target
        land(on: target)
    }

    /// The search as it reads against `turns` right now, for drawing. Nothing
    /// while the bar is closed.
    func found(in turns: [ChatTurn]) -> TranscriptSearch.Found {
        guard isOpen else { return .nothing }
        let matches = matchingTurns(in: turns)
        return TranscriptSearch.Found(matches: matches, shown: TranscriptSearch.shown(current: current, in: matches))
    }

    // MARK: - Folding each turn once

    /// How many turns have been folded so far; `NatterCompositionTests` counts
    /// it to see that a draw folds only what changed and a keystroke folds none.
    private(set) var turnsFolded = 0

    private var folded = FoldedTurns()

    /// The matching turns, oldest first. `found(in:)` runs on every pass of
    /// `ChatView`'s body, which a streamed delta or a volatile speech result starts
    /// dozens of times a second, and a keystroke asks again of every turn; so each
    /// turn is folded when it is new or its text has changed, and kept, and a
    /// query is only a byte search over what is kept. Searching the whole
    /// conversation with `range(of:options:)` each time cost 0.2 to 0.3 s a pass
    /// at 2,000 turns, and folding all of it each time 2 to 29 ms
    /// (`TranscriptSearch.fold`).
    private func matchingTurns(in turns: [ChatTurn]) -> [ChatTurn.ID] {
        folded.matches(for: query, in: turns, folded: &turnsFolded)
    }

    /// Each searched turn's folded text, with whether it matched the current query.
    /// A turn that has left the transcript keeps its entry, which is only memory: the
    /// transcript rarely shrinks, and closing the bar drops the lot.
    private struct FoldedTurns {
        private struct Entry {
            var text: String
            var folded: [UInt8]
            var matched = false
            /// Which query `matched` answers.
            var generation = 0
        }

        private var entries: [ChatTurn.ID: Entry] = [:]
        private var query = ""
        private var needle: [UInt8] = []
        private var generation = 0

        mutating func matches(for text: String, in turns: [ChatTurn], folded count: inout Int) -> [ChatTurn.ID] {
            if text != query {
                query = text
                needle = TranscriptSearch.fold(text)
                generation += 1
            }
            guard !needle.isEmpty else { return [] }
            var found: [ChatTurn.ID] = []
            for turn in turns where TranscriptSearch.isSearched(turn) {
                // Equal text is cheap when it is the same storage, which it is for
                // a turn nothing has touched since the last draw.
                if var entry = entries[turn.id], entry.text == turn.text {
                    if entry.generation != generation {
                        entry.matched = TranscriptSearch.contains(entry.folded, needle)
                        entry.generation = generation
                        entries[turn.id] = entry
                    }
                    if entry.matched { found.append(turn.id) }
                } else {
                    var entry = Entry(text: turn.text, folded: TranscriptSearch.fold(turn.text))
                    count += 1
                    entry.matched = TranscriptSearch.contains(entry.folded, needle)
                    entry.generation = generation
                    entries[turn.id] = entry
                    if entry.matched { found.append(turn.id) }
                }
            }
            return found
        }
    }

    private func land(on id: ChatTurn.ID) {
        jumps += 1
        jump = Jump(id: id, token: jumps)
    }
}

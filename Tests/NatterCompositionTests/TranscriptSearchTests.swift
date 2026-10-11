import Foundation
import Testing
import NatterProtocol
@testable import NatterApp

private func turn(_ role: ChatTurn.Role, _ text: String) -> ChatTurn {
    ChatTurn(id: UUID(), role: role, text: text, isComplete: true)
}

/// What matches a search of the conversation (natter#244). The unit is a turn,
/// and the text searched is the turn's raw `ChatTurn.text`.
struct TranscriptSearchMatchingTests {
    @Test("a query matches whatever the case of the text and of the query")
    func ignoresCase() {
        let turns = [turn(.user, "Deploy the API"), turn(.assistant, "the DEPLOY finished"), turn(.user, "unrelated")]
        #expect(TranscriptSearch.matches(query: "deploy", in: turns) == [turns[0].id, turns[1].id])
        #expect(TranscriptSearch.matches(query: "DEPLOY", in: turns) == [turns[0].id, turns[1].id])
    }

    @Test("a query matches whether the accent is in the text, in the query, or in neither")
    func ignoresDiacritics() {
        let turns = [turn(.assistant, "a Café au lait"), turn(.user, "one more cafe, please"), turn(.user, "tea")]
        let both = [turns[0].id, turns[1].id]
        #expect(TranscriptSearch.matches(query: "cafe", in: turns) == both)
        #expect(TranscriptSearch.matches(query: "CAFÉ", in: turns) == both)
        #expect(TranscriptSearch.matches(query: "café", in: turns) == both)
    }

    @Test("a letter typed as one character matches the same letter typed as a base and an accent")
    func composedAndDecomposedAgree() {
        let composed = "caf\u{E9}"
        let decomposed = "cafe\u{301}"
        // Swift's == treats the two as equal; the bytes are not.
        #expect(Array(composed.utf8) != Array(decomposed.utf8))
        let turns = [turn(.user, composed), turn(.user, decomposed)]
        #expect(TranscriptSearch.matches(query: composed, in: turns) == [turns[0].id, turns[1].id])
        #expect(TranscriptSearch.matches(query: decomposed, in: turns) == [turns[0].id, turns[1].id])
    }

    @Test("user and assistant turns match and a notice never does, whatever it says")
    func noticesAreExcluded() {
        let turns = [
            turn(.user, "run the deploy"),
            turn(.notice, "[Bash: deploy.sh…]"),
            turn(.assistant, "deploying now"),
            turn(.notice, "Allowed once: deploy"),
        ]
        #expect(TranscriptSearch.matches(query: "deploy", in: turns) == [turns[0].id, turns[2].id])
    }

    @Test("an empty query matches nothing, and any other query is taken as typed")
    func emptyQueryMatchesNothing() {
        let turns = [turn(.user, "hello world"), turn(.assistant, "helloworld"), turn(.user, "")]
        #expect(TranscriptSearch.matches(query: "", in: turns).isEmpty)
        #expect(TranscriptSearch.matches(query: "hello w", in: turns) == [turns[0].id], "a space is part of the query")
        #expect(TranscriptSearch.matches(query: " ", in: turns) == [turns[0].id])
    }

    @Test("matches come back oldest first, in the order of the conversation")
    func oldestFirst() {
        let turns = (0..<6).map { turn($0.isMultiple(of: 2) ? .user : .assistant, "line \($0) has the word") }
        #expect(TranscriptSearch.matches(query: "word", in: turns) == turns.map(\.id))
        #expect(TranscriptSearch.matches(query: "word", in: turns.reversed()) == turns.reversed().map(\.id))
    }

    @Test("a turn that holds the query several times is one match")
    func turnIsTheUnit() {
        let turns = [turn(.assistant, "echo echo ECHO"), turn(.user, "echo")]
        #expect(TranscriptSearch.matches(query: "echo", in: turns).count == 2)
    }

    @Test("it is the raw text that is searched, markup and link destinations included")
    func rawText() {
        // v1 reads ChatTurn.text, not what the bubble shows (NatterApp README,
        // "Raw text and the rendered text"): a hit inside Markdown markup or in a
        // link's destination, which the bubble does not print, still counts.
        let reply = turn(.assistant, "See **the issue** at [here](https://issues.example/244).")
        #expect(TranscriptSearch.matches(query: "**the issue**", in: [reply]) == [reply.id])
        #expect(TranscriptSearch.matches(query: "issues.example", in: [reply]) == [reply.id])
    }

    @Test("a reply that gains the word as it streams in starts matching, as the same turn")
    func streamingTurnStartsMatching() {
        let id = UUID()
        func reply(_ text: String) -> [ChatTurn] { [ChatTurn(id: id, role: .assistant, text: text, isComplete: false)] }
        #expect(TranscriptSearch.matches(query: "deploy", in: reply("I will depl")).isEmpty)
        #expect(TranscriptSearch.matches(query: "deploy", in: reply("I will deploy it")) == [id])
    }
}

/// Stepping, and what counts as the current match (natter#244).
struct TranscriptSearchNavigationTests {
    private let ids = (0..<4).map { _ in UUID() }   // four matches, oldest first

    @Test("next goes toward the newest match and wraps from the newest to the oldest")
    func nextWraps() {
        #expect(TranscriptSearch.step(from: ids[0], through: ids, .next) == ids[1])
        #expect(TranscriptSearch.step(from: ids[2], through: ids, .next) == ids[3])
        #expect(TranscriptSearch.step(from: ids[3], through: ids, .next) == ids[0])
    }

    @Test("previous goes toward the oldest match and wraps from the oldest to the newest")
    func previousWraps() {
        #expect(TranscriptSearch.step(from: ids[3], through: ids, .previous) == ids[2])
        #expect(TranscriptSearch.step(from: ids[1], through: ids, .previous) == ids[0])
        #expect(TranscriptSearch.step(from: ids[0], through: ids, .previous) == ids[3])
    }

    @Test("a single match is its own next and previous")
    func singleMatch() {
        #expect(TranscriptSearch.step(from: ids[0], through: [ids[0]], .next) == ids[0])
        #expect(TranscriptSearch.step(from: ids[0], through: [ids[0]], .previous) == ids[0])
    }

    @Test("with no matches there is nowhere to step")
    func noMatches() {
        #expect(TranscriptSearch.step(from: nil, through: [], .next) == nil)
        #expect(TranscriptSearch.step(from: ids[0], through: [], .previous) == nil)
    }

    @Test("with nothing shown, or something that is not a match, next starts at the oldest and previous at the newest")
    func nothingShown() {
        #expect(TranscriptSearch.step(from: nil, through: ids, .next) == ids[0])
        #expect(TranscriptSearch.step(from: nil, through: ids, .previous) == ids[3])
        #expect(TranscriptSearch.step(from: UUID(), through: ids, .next) == ids[0])
    }

    @Test("the current match is the one landed on while it still matches, otherwise the newest")
    func shownKeepsCurrent() {
        #expect(TranscriptSearch.shown(current: ids[1], in: ids) == ids[1])
        #expect(TranscriptSearch.shown(current: nil, in: ids) == ids[3])
        #expect(TranscriptSearch.shown(current: UUID(), in: ids) == ids[3], "no longer a match")
        #expect(TranscriptSearch.shown(current: ids[1], in: []) == nil)
    }

    // settle(from:in:matches:) — the current match after the query was edited.
    private func conversation() -> (turns: [ChatTurn], ids: [UUID]) {
        let turns = (0..<6).map { turn($0.isMultiple(of: 2) ? .user : .assistant, "turn \($0)") }
        return (turns, turns.map(\.id))
    }

    @Test("editing the query leaves the current match alone while it still matches")
    func settleKeepsMatch() {
        let (turns, t) = conversation()
        #expect(TranscriptSearch.settle(from: t[2], in: turns, matches: [t[1], t[2], t[5]]) == t[2])
    }

    @Test("when the current match stops matching, the first match after it in the conversation takes over")
    func settleMovesForward() {
        let (turns, t) = conversation()
        #expect(TranscriptSearch.settle(from: t[2], in: turns, matches: [t[1], t[4], t[5]]) == t[4])
    }

    @Test("when nothing after it matches, the newest match takes over")
    func settleFallsBackToNewest() {
        let (turns, t) = conversation()
        #expect(TranscriptSearch.settle(from: t[4], in: turns, matches: [t[0], t[2]]) == t[2])
    }

    @Test("with no current match, or one whose turn is gone, the newest match is current; with no matches, none")
    func settleWithoutPrevious() {
        let (turns, t) = conversation()
        #expect(TranscriptSearch.settle(from: nil, in: turns, matches: [t[0], t[3]]) == t[3])
        #expect(TranscriptSearch.settle(from: UUID(), in: turns, matches: [t[0], t[3]]) == t[3])
        #expect(TranscriptSearch.settle(from: t[2], in: turns, matches: []) == nil)
    }

    @Test("the count reads as 3 of 12 and marks the current match apart from the others")
    func foundReadsAsACount() {
        let all = (0..<12).map { _ in UUID() }
        let found = TranscriptSearch.Found(matches: all, shown: all[2])
        #expect(found.count == 12)
        #expect(found.position == 3)
        #expect(found.mark(for: all[2]) == .current)
        #expect(found.mark(for: all[0]) == .match)
        #expect(found.mark(for: UUID()) == TranscriptSearch.Mark.none)
        #expect(TranscriptSearch.Found.nothing.position == nil)
        #expect(TranscriptSearch.Found.nothing.count == 0)
    }
}

/// A fixed sequence of "random" numbers, so a failure can be replayed.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// `TranscriptSearch` folds both sides and searches the folded bytes, because
/// Foundation's `range(of:options:)` with case and diacritics ignored costs about
/// 170 ns a byte (`TranscriptSearch.fold`). That is only allowed if the two do not
/// disagree on text a conversation holds.
struct TranscriptSearchFoldingTests {
    private func foundation(_ text: String, _ query: String) -> Bool {
        text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private func folded(_ text: String, holds query: String) -> Bool {
        TranscriptSearch.contains(TranscriptSearch.fold(text), TranscriptSearch.fold(query))
    }

    @Test("folding gives Foundation's answer on random text and queries: ASCII, accents composed and not, Greek, CJK, typographic punctuation")
    func agreesWithFoundation() {
        // Letters that collide when case is ignored, accented forms both ways, a final
        // sigma, and characters with no case. What is left out is the few that fold to
        // a different number of letters (see exoticFolds).
        let ordinary = ["a", "A", "b", "B", "e", "E", "k", "K", "s", "S", "i", "I", " ", "1", "-", ".",
                        "é", "É", "e\u{301}", "ü", "ñ", "å", "σ", "ς", "日", "\u{2019}", "\u{2014}"]
        // Mostly ASCII, so there are more long texts that really do hold the query.
        let mostlyASCII = ["a", "b", "A", "B", "c", " ", "e", "E", "é"]
        var rng = SplitMix64(state: 244)
        func random(_ pieces: [String], _ length: ClosedRange<Int>) -> String {
            (0..<Int.random(in: length, using: &rng)).map { _ in pieces[Int.random(in: 0..<pieces.count, using: &rng)] }.joined()
        }
        var disagreements: [String] = []
        for (pieces, textLength) in [(ordinary, 0...12), (mostlyASCII, 0...16)] {
            for _ in 0..<20_000 {
                let text = random(pieces, textLength), query = random(pieces, 1...3)
                if folded(text, holds: query) != foundation(text, query) {
                    disagreements.append("text \(text.debugDescription) query \(query.debugDescription)")
                }
            }
        }
        #expect(disagreements.isEmpty, "\(disagreements.count) disagreements, first: \(disagreements.prefix(8))")
    }

    @Test("a character that folds to several letters is found by them, and by part of them: the one place this differs from Foundation's search")
    func exoticFolds() {
        func found(_ query: String, in text: String) -> Bool { folded(text, holds: query) }
        // Unicode full case folding: ß is ss, the ligature is fi, the long s is s.
        #expect(found("strasse", in: "Hauptstraße"))
        #expect(found("STRASSE", in: "Hauptstraße"))
        #expect(found("Straße", in: "hauptstrasse"))
        #expect(found("fi", in: "the \u{FB01}le"))
        #expect(found("\u{17F}", in: "s"))
        // Foundation does not match half of such a character; the fold does.
        #expect(found("stras", in: "Straße"))
        #expect(!foundation("Straße", "stras"))
        #expect(found("i", in: "\u{FB01}"))
        #expect(!foundation("\u{FB01}", "i"))
    }

    @Test("case, accents and the ends of the text: partial matches do not count and the last byte is reached")
    func plainCases() {
        func found(_ query: String, in text: String) -> Bool { folded(text, holds: query) }
        #expect(found("deploy", in: "Please DEPLOY it"))
        #expect(found("AAB", in: "aaab"), "a failed partial match must not hide the match behind it")
        #expect(found("end", in: "the end"))
        #expect(found("the", in: "the end"))
        #expect(found("END", in: "end"), "a query as long as the text")
        #expect(!found("ends", in: "the end"), "a query longer than what is left")
        #expect(!found("abc", in: "ab"))
        #expect(!found("a", in: ""))
        #expect(found("a b", in: "xa bx"))
        #expect(found("café", in: "one CAFE, please"), "an accent in the query is ignored too")
        #expect(found("cafe", in: "un café"))
    }

    @Test("a query that folds to nothing matches nothing, rather than everything")
    func emptyFold() {
        #expect(TranscriptSearch.matches(query: "\u{301}", in: [turn(.user, "anything at all")]).isEmpty)
        #expect(!TranscriptSearch.contains(TranscriptSearch.fold("anything"), []))
    }
}

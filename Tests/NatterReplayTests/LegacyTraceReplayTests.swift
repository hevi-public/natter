import Foundation
import NatterTestSupport
import NatterTrace
import Testing
@testable import SpeechChatCore

/// The two committed field traces in `docs/traces/`, converted into replay
/// scripts and run through today's engine (plan §3 PR 3.1; the plan's
/// `convert-legacy`, verification design §2.5).
///
/// What this buys, and what it does not. These traces are real sessions — a
/// GUI app behind another window, and a quit in the middle of a turn — so their
/// recognizer timing is something no hand-written script would invent: bursty
/// volatiles, finals re-emitted over audio already finalized, eight-second
/// stretches of one utterance. Replaying them pins how the endpointing and
/// dedup block handles THAT, which is the leg PRs 3.2 and 3.3 move.
///
/// They are not a reproduction of the original sessions, and the goldens must
/// not be read as one: mic levels and reply text were never logged, so the
/// energy path is inert and nothing is ever spoken. `LegacyTraceParser`'s doc
/// comment lists every difference, and the committed parse report says what was
/// dropped, line family by line family.
struct LegacyTraceReplayTests {
    private func trace(_ name: String) throws -> String {
        let url = Goldens.repositoryRoot
            .appendingPathComponent("docs/traces/\(name).log")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Convert, pin the report, replay, pin the decisions.
    private func replayLegacy(
        _ name: String, as golden: String, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> TraceReplayer {
        let text = try trace(name)
        let converted = LegacyTraceParser.parse(text, name: golden)
        #expect(converted.report.unparsed.isEmpty,
                Comment(rawValue: "the converter does not recognise:\n"
                    + converted.report.unparsed.joined(separator: "\n")),
                sourceLocation: sourceLocation)
        try Goldens.expect(
            converted.report.rendered, named: "\(golden)-conversion", sourceLocation: sourceLocation)
        let replayer = TraceReplayer()
        try await replayer.run(converted.script)
        try Goldens.expect(replayer.decisions, named: golden, sourceLocation: sourceLocation)
        return replayer
    }

    // MARK: round 13 — the occluded window

    @Test("round 13 converts with nothing unrecognised and replays to its golden")
    func roundThirteenReplays() async throws {
        let replayer = try await replayLegacy(
            "2026-08-26-round13-occluded-confirmed", as: "legacy-round13")
        // Four sends where the original made three — and the difference is
        // informative, not noise. The three the original made land within one
        // tick of their original stamps (28.75 / 76.75 / 105.50 against 28.84 /
        // 76.78 / 105.64), which is the text-idle leg reproducing itself from
        // the same recognizer output. The extra one at 57.50 is the energy
        // signal's absence: in the original, mic energy kept `vIdle` small and
        // vetoed that send, while a replay with no levels has `vIdle=inf`, so
        // the arbiter sees both signals agree and fires. The engine then
        // repaired it the way it is designed to — `CONTINUE` at 58.03 reclaims
        // the fragment and the merged thought is re-sent at 76.75.
        #expect(replayer.harness.sent.count == 4)
        #expect(replayer.violations.isEmpty,
                Comment(rawValue: replayer.violations.map(\.description).joined(separator: "\n")))
    }

    @Test("round 13 satisfies every trace invariant as captured", .tags(.traceInvariants))
    func roundThirteenSourceIsClean() throws {
        let events = LegacyTraceParser.events(try trace("2026-08-26-round13-occluded-confirmed"))
        #expect(TraceInvariants.check(events).isEmpty,
                Comment(rawValue: TraceInvariants.check(events)
                    .map(\.description).joined(separator: "\n")))
    }

    // MARK: round 14 — quit during an active session

    @Test("round 14 converts and replays to its golden")
    func roundFourteenReplays() async throws {
        let replayer = try await replayLegacy(
            "2026-08-26-round14-quit-during-active-session", as: "legacy-round14")
        // Five sends where the original made one, and this golden is worth
        // reading for exactly that reason: round 14's user repeats one long
        // phrase while the recognizer re-emits the SAME volatile over and over.
        // Re-emitted identical text is deliberately not activity (it wobbles at
        // up to ~70 Hz in the field), so text-idle grows straight through the
        // speech, and with no mic levels nothing vetoes the send. The result is
        // the eager-send/continuation loop the energy veto exists to prevent:
        // fire, `CONTINUE` 0.4 s later, fire again. The original's energy signal
        // held all of it back until 23.98.
        //
        // So: not a reproduction of that session, and not a bug in today's
        // engine either — a pinned statement of what the endpointing block does
        // when the energy half is missing, which is what PRs 3.2/3.3 must keep
        // doing while the code moves.
        #expect(replayer.harness.sent.count == 5)
        #expect(replayer.violations.isEmpty,
                Comment(rawValue: replayer.violations.map(\.description).joined(separator: "\n")))
    }

    /// The expected-violations half of the verification design's §1.8 plan for
    /// these two fixtures: round 13 passes everything, round 14 reports exactly
    /// one violation — the app was quit while a sentence was playing, so that
    /// `play start` has no `play end`. Pinned, because "the checker finds
    /// something" and "the checker finds THIS" are different claims.
    @Test("round 14 reports exactly the violation its quit caused", .tags(.traceInvariants))
    func roundFourteenSourceViolations() throws {
        let events = LegacyTraceParser.events(
            try trace("2026-08-26-round14-quit-during-active-session"))
        let violations = TraceInvariants.check(events)
        #expect(violations.count == 1, Comment(rawValue: violations.map(\.description).joined(separator: "\n")))
        #expect(violations.first?.rule == "play-start-end-alternate")
        #expect(violations.first?.t == 29.25)
        #expect(violations.first?.detail == "play start at 29.25 never ended")
    }
}

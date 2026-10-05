import Foundation
import NatterTrace
import Testing

/// The `present.*` family (natter#204, 2026-09-28): typed from the start
/// rather than added as `.raw` debt (CONVENTIONS.md §5). Each kind is pinned
/// to the prose line a human reads, and round-trips through JSONL with its
/// fields — the form a probe would query with `jq`.
struct PresentationKindTests {
    private func line(_ kind: EventKind) -> String {
        FlightRecorder.legacyLine(for: RecordedEvent(t: 12.5, at: Date(), kind: kind))
    }

    @Test("each present kind renders its prose line", arguments: [
        (EventKind.presentStart(steps: 3), "present start steps=3"),
        (.presentStep(step: 2, of: 3, file: "Sources/A.swift", lines: "12-18"),
         "present step 2/3 file=Sources/A.swift lines=12-18"),
        (.presentStep(step: 3, of: 3, file: nil, lines: nil), "present step 3/3"),
        (.presentPause(beforeStep: 3, of: 3), "present pause before step 3/3 (approval pending)"),
        (.presentResume(step: 3, of: 3), "present resume step 3/3"),
        (.presentFinish(completed: false, result: "stopped during step 2 of 3 (barge-in)"),
         "present finish stopped during step 2 of 3 (barge-in)"),
        (.presentNote(step: 2, of: 4, stepStarted: true), "present note sent with the next turn: step 2/4 (playing)"),
        (.presentNote(step: 3, of: 4, stepStarted: false),
         "present note sent with the next turn: step 3/4 (not started)"),
    ])
    func rendersProse(_ sample: (EventKind, String)) {
        #expect(line(sample.0) == "   12.50 \(sample.1)\n")
    }

    /// `DecisionTrace` reads `.raw` lines only, so a typed kind can never land
    /// in a golden — but the prose must not start with a vocabulary prefix
    /// either, or `scripts/diff-decisions.sh`, which reads prose, would
    /// count it as a decision in a field trace.
    @Test("no present line starts like a golden decision (`perm `, `play `, …)")
    func notDecisionVocabulary() {
        let prefixes = ["BARGE-IN", "CALIBRATE", "CONTINUE", "PROMOTE volatile", "SEND", "perm ", "play ",
                        "think cue ", "mic ", "endpoint ", "gated ", "backchannel", "interrupt ack"]
        for kind: EventKind in [
            .presentStart(steps: 1), .presentStep(step: 1, of: 1, file: nil, lines: nil),
            .presentPause(beforeStep: 1, of: 1), .presentResume(step: 1, of: 1),
            .presentFinish(completed: true, result: "completed: spoke all 1 steps"),
            .presentNote(step: 1, of: 1, stepStarted: true),
        ] {
            let text = String(line(kind).dropFirst(9))
            #expect(!prefixes.contains { text.hasPrefix($0) }, "\(text)")
        }
    }

    @Test("every present kind round-trips through JSONL with its fields")
    func jsonlRoundTrip() throws {
        let at = JSONLSink.millisecondGrid(Date(timeIntervalSince1970: 1_756_204_816.040))
        let kinds: [EventKind] = [
            .presentStart(steps: 3),
            .presentStep(step: 1, of: 3, file: "a.swift", lines: "4"),
            .presentStep(step: 2, of: 3, file: nil, lines: nil),
            .presentPause(beforeStep: 3, of: 3),
            .presentResume(step: 3, of: 3),
            .presentFinish(completed: true, result: "completed: spoke all 3 steps, paused once for an approval"),
            .presentNote(step: 2, of: 3, stepStarted: false),
        ]
        let encoder = JSONLSink.makeEncoder()
        let decoder = JSONLSink.makeDecoder()
        for kind in kinds {
            let event = RecordedEvent(t: 3, at: at, kind: kind)
            #expect(try decoder.decode(RecordedEvent.self, from: encoder.encode(event)) == event)
        }
        let finish = try String(decoding: encoder.encode(RecordedEvent(t: 3, at: at, kind: kinds[5])), as: UTF8.self)
        #expect(finish.contains(#""kind":"present.finish""#))
        #expect(finish.contains(#""completed":true"#))
    }
}

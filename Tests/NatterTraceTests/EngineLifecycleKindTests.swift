import Foundation
import NatterTestSupport
import NatterTrace
import Testing

/// The first converted family, and the template for the rest: every typed
/// kind is pinned to the literal it replaced, and the probes' vocabulary
/// entries for that family must be substrings of what it renders.
struct EngineLifecycleKindTests {
    @Test("engine start renders the literal openDebugLog wrote (unscaled: no suffix)")
    func startUnscaled() {
        // The first line of docs/traces/2026-08-26-round13-occluded-confirmed.log.
        let event = RecordedEvent(t: 5.38, at: Date(), kind: .engineStart(
            capability: "read-only", tts: "kokoro", aecRequested: true, thinkCueScale: 1.0))
        #expect(FlightRecorder.legacyLine(for: event)
            == "    5.38 === engine start capability=read-only tts=kokoro aecRequested=true\n")
    }

    @Test("engine start under NATTER_THINK_CUE_SCALE carries thinkCueScale=%.2f")
    func startScaled() {
        let event = RecordedEvent(t: 0.0, at: Date(), kind: .engineStart(
            capability: "full", tts: "apple", aecRequested: false, thinkCueScale: 0.1))
        #expect(FlightRecorder.legacyLine(for: event)
            == "    0.00 === engine start capability=full tts=apple aecRequested=false thinkCueScale=0.10\n")
    }

    @Test("engine stop renders its literal")
    func stop() {
        // docs/traces/2026-08-26-round14-quit-during-active-session.log:98.
        let event = RecordedEvent(t: 30.89, at: Date(), kind: .engineStop)
        #expect(FlightRecorder.legacyLine(for: event) == "   30.89 === engine stop\n")
    }

    // `vocabularyCovered` was retired in PR 8.5, with
    // `scripts/check-log-vocabulary.sh` and its fixture: the byte-identical
    // prose obligation it enforced is gone now that the probes read JSONL
    // (CONVENTIONS.md §5). What it protected — that the engine-lifecycle
    // family still renders something a human recognises — is now just these
    // two literal-substring checks, with no fixture to keep in step.
    @Test("both rendered lines still carry the '=== engine start'/'=== engine stop' prefix a human would recognise")
    func renderedLinesCarryRecognisablePrefixes() {
        let start = FlightRecorder.legacyLine(for: RecordedEvent(
            t: 0, at: Date(), kind: .engineStart(
                capability: "read-only", tts: "kokoro", aecRequested: true, thinkCueScale: 1.0)))
        let stop = FlightRecorder.legacyLine(for: RecordedEvent(t: 0, at: Date(), kind: .engineStop))
        #expect(start.contains("=== engine start"))
        #expect(stop.contains("=== engine stop"))
    }

    @Test("both kinds round-trip through JSONL with their fields")
    func jsonlRoundTrip() throws {
        let at = JSONLSink.millisecondGrid(Date(timeIntervalSince1970: 1_756_204_816.040))
        let events = [
            RecordedEvent(t: 0, at: at, kind: .engineStart(
                capability: "edit", tts: "kokoro", aecRequested: true, thinkCueScale: 0.25)),
            RecordedEvent(t: 30.89, at: at, kind: .engineStop),
        ]
        let encoder = JSONLSink.makeEncoder()
        let decoder = JSONLSink.makeDecoder()
        for event in events {
            let data = try encoder.encode(event)
            #expect(try decoder.decode(RecordedEvent.self, from: data) == event)
        }
        let startLine = try String(decoding: encoder.encode(events[0]), as: UTF8.self)
        #expect(startLine.contains(#""kind":"engine.start""#))
        #expect(startLine.contains(#""thinkCueScale":0.25"#))
    }
}

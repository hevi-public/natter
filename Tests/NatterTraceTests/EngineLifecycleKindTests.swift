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

    @Test("engine start under SPEECHCHAT_THINK_CUE_SCALE carries thinkCueScale=%.2f")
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

    @Test("every probe vocabulary entry for the engine family is found in a rendered line")
    func vocabularyCovered() throws {
        let fixture = try Fixtures.string("legacy-log-vocabulary.txt", in: Bundle.module)
        let entries = fixture.split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("=== engine") }
        #expect(entries.count == 3, "expected '=== engine', '=== engine start', '=== engine stop'")
        let rendered = [
            EventKind.engineStart(capability: "read-only", tts: "kokoro", aecRequested: true, thinkCueScale: 1.0),
            .engineStop,
        ].map { FlightRecorder.legacyLine(for: RecordedEvent(t: 0, at: Date(), kind: $0)) }
        for entry in entries {
            #expect(rendered.contains { $0.contains(entry) }, "vocabulary entry not rendered: \(entry)")
        }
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

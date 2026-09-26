import Foundation
import NatterSupport
import Testing

/// Pins the path rules `ChatEngine.openDebugLog` had before PR 0.3.
struct TraceConfigTests {
    @Test("with nothing set, the prose log is the shared Application Support file and JSONL is off")
    func defaults() {
        let config = TraceConfig.fromEnvironment([:])
        #expect(config.legacyLogURL == TraceConfig.defaultLegacyLogURL)
        #expect(config.legacyLogURL?.lastPathComponent == "engine-debug.log")
        #expect(config.legacyLogURL?.deletingLastPathComponent().lastPathComponent == "Natter")
        #expect(config.jsonlURL == nil)
    }

    @Test("NATTER_DEBUG_LOG moves the prose log; an empty value does not")
    func legacyOverride() {
        let moved = TraceConfig.fromEnvironment(["NATTER_DEBUG_LOG": "/tmp/probe.log"])
        #expect(moved.legacyLogURL == URL(fileURLWithPath: "/tmp/probe.log"))
        let empty = TraceConfig.fromEnvironment(["NATTER_DEBUG_LOG": ""])
        #expect(empty.legacyLogURL == TraceConfig.defaultLegacyLogURL)
    }

    @Test("NATTER_EVENT_LOG turns the JSONL sink on, and only then")
    func jsonlOptIn() {
        let on = TraceConfig.fromEnvironment(["NATTER_EVENT_LOG": "/tmp/events.jsonl"])
        #expect(on.jsonlURL == URL(fileURLWithPath: "/tmp/events.jsonl"))
        #expect(on.legacyLogURL == TraceConfig.defaultLegacyLogURL)
        #expect(TraceConfig.fromEnvironment(["NATTER_EVENT_LOG": ""]).jsonlURL == nil)
    }

    @Test("the speech-timing history is on by default beside the prose log; NATTER_SPEECH_TIMING_LOG moves it, and an empty value turns it off")
    func speechTimingHistory() {
        let defaults = TraceConfig.fromEnvironment([:])
        #expect(defaults.speechTimingURL == TraceConfig.defaultSpeechTimingURL)
        #expect(defaults.speechTimingURL?.lastPathComponent == "speech-timing.jsonl")
        #expect(defaults.speechTimingURL?.deletingLastPathComponent()
            == defaults.legacyLogURL?.deletingLastPathComponent())
        let moved = TraceConfig.fromEnvironment(["NATTER_SPEECH_TIMING_LOG": "/tmp/timing.jsonl"])
        #expect(moved.speechTimingURL == URL(fileURLWithPath: "/tmp/timing.jsonl"))
        #expect(moved.legacyLogURL == TraceConfig.defaultLegacyLogURL)
        let off = TraceConfig.fromEnvironment(["NATTER_SPEECH_TIMING_LOG": ""])
        #expect(off.speechTimingURL == nil)
        #expect(off.legacyLogURL == TraceConfig.defaultLegacyLogURL)
    }
}

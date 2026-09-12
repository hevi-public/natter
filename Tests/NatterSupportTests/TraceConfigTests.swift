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
        #expect(config.legacyLogURL?.deletingLastPathComponent().lastPathComponent == "SpeechChat")
        #expect(config.jsonlURL == nil)
    }

    @Test("SPEECHCHAT_DEBUG_LOG moves the prose log; an empty value does not")
    func legacyOverride() {
        let moved = TraceConfig.fromEnvironment(["SPEECHCHAT_DEBUG_LOG": "/tmp/probe.log"])
        #expect(moved.legacyLogURL == URL(fileURLWithPath: "/tmp/probe.log"))
        let empty = TraceConfig.fromEnvironment(["SPEECHCHAT_DEBUG_LOG": ""])
        #expect(empty.legacyLogURL == TraceConfig.defaultLegacyLogURL)
    }

    @Test("SPEECHCHAT_EVENT_LOG turns the JSONL sink on, and only then")
    func jsonlOptIn() {
        let on = TraceConfig.fromEnvironment(["SPEECHCHAT_EVENT_LOG": "/tmp/events.jsonl"])
        #expect(on.jsonlURL == URL(fileURLWithPath: "/tmp/events.jsonl"))
        #expect(on.legacyLogURL == TraceConfig.defaultLegacyLogURL)
        #expect(TraceConfig.fromEnvironment(["SPEECHCHAT_EVENT_LOG": ""]).jsonlURL == nil)
    }
}

import Foundation
import NatterSupport
import NatterTrace
import Testing
@testable import NatterComposition

/// natter#191: the speech-timing history is shared by every session a user
/// ever runs, so what reaches it has to be real speech. A headless run's
/// `NullSynthesizer` sleeps 0.3 s a word by design, and `verify-typed.sh
/// --headless` runs it against the real `claude`. Letting those numbers in
/// would put invented latency into the averages the file exists to collect.
struct SpeechTimingHistoryGateTests {
    private func trace() -> TraceConfig {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-timing-gate-\(UUID().uuidString)", isDirectory: true)
        return TraceConfig(
            legacyLogURL: folder.appendingPathComponent("engine-debug.log"),
            jsonlURL: nil,
            speechTimingURL: folder.appendingPathComponent("speech-timing.jsonl"))
    }

    @Test("live backends record speech timing, headless ones do not")
    func onlyLiveBackendsRecord() {
        #expect(PipelineBackends.live.recordsSpeechTiming)
        #expect(!PipelineBackends.headless.recordsSpeechTiming)
    }

    @Test("a session that records speech timing gets the history sink beside its trace; one that does not, only the trace")
    func sinkFollowsTheGate() {
        let recording = VoiceSession.resolvedSinks(trace(), recordsSpeechTiming: true)
        #expect(recording.contains { $0 is SpeechTimingSink })
        #expect(recording.contains { $0 is LegacyProseSink })

        let headless = VoiceSession.resolvedSinks(trace(), recordsSpeechTiming: false)
        #expect(!headless.contains { $0 is SpeechTimingSink })
        #expect(headless.contains { $0 is LegacyProseSink })
        for sink in recording + headless { sink.close() }
    }
}

import Foundation
import NatterAgent
import NatterAudio
import NatterSpeech
import NatterSupport
import NatterTestSupport
import NatterTrace
import Synchronization
import Testing
import NatterApprovals
@testable import NatterComposition
import NatterProtocol

/// ADR 0010 §3 through the whole engine: a spoken answer reaches the server as a
/// decision that names its channel, and is REFUSED when this client does not hold the
/// audio lease (PR 6.3).
///
/// Why this test exists where it does. PR 6.3 moved the classification of a spoken
/// yes/no to the client — it owns the utterance, and a "yes" has to be consumed before
/// it becomes a barge-in. That is only safe because the other half did not move: the
/// server still decides whether a spoken answer counts. `SessionServerRoutingTests`
/// pins the rule on the server in isolation; this pins the two halves wired together,
/// over the real mic → recognizer → approval path, which is the arrangement natter#81
/// happened in.
///
/// The multi-device situation it stands in for: the ask is displayed on every client
/// and answerable by touch anywhere, but only the device holding the microphone may
/// accept a spoken answer — otherwise #81's risk multiplies by every microphone in the
/// flat (`natter-architecture.md`, 2026-08-31).
struct SpokenAnswerAuthorityTests {
    private final class RecordingRuleStore: @unchecked Sendable {
        private let state = Mutex<[NatterApprovals.ApprovalResolved]>([])
        func record(_ resolved: NatterApprovals.ApprovalResolved) { state.withLock { $0.append(resolved) } }
        var resolved: [NatterApprovals.ApprovalResolved] { state.withLock { $0 } }
    }

    private func lines(_ sink: InMemorySink) -> [String] {
        sink.events.compactMap { if case .raw(let line) = $0.kind { return line } else { return nil } }
    }

    private func waitUntil(_ seconds: Double, _ predicate: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !predicate(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private struct Fixture {
        let engine: VoiceSession
        let speech: ScriptedSpeechSource
        let harness: ScriptedHarness
        let sink: InMemorySink
        let store: RecordingRuleStore
    }

    @MainActor
    private func fixture() -> Fixture {
        let sink = InMemorySink()
        let store = RecordingRuleStore()
        let speech = ScriptedSpeechSource()
        let harness = ScriptedHarness { _, _ in [] }      // parks: the ask is emitted out of band
        let backends = PipelineBackends(
            microphoneAuthorization: {},
            provisionsLocalVoices: false,
            speechSource: { _ in speech },
            audio: { NullAudioBackend() },
            harness: { _ in harness },
            synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: 0.05) }
        )
        var config = ChatConfig()
        config.auditoryCues = false        // no NSSound in a test process
        // With AEC on, the post-playback echo cooldown is skipped, so a transcript
        // arriving straight after the announcement is not dropped by a cooldown a
        // ManualClock would never run out of.
        config.echoCancellation = true
        let engine = VoiceSession(
            config: config, clock: ManualClock(), tickSource: ManualTickSource(),
            backends: backends, traceSinks: [sink],
            onApprovalResolved: { [store] resolved in store.record(resolved) }
        )
        return Fixture(engine: engine, speech: speech, harness: harness, sink: sink, store: store)
    }

    /// Drives one spoken "yes" at a parked ask and returns what the session recorded.
    private func answerByVoice(_ fixture: Fixture) async {
        await fixture.engine.start()
        fixture.engine.sendText("tidy the build folder")
        fixture.harness.emit(.permissionAsk(PermissionAsk(
            requestID: "req_lease", toolName: "Bash", displayName: "Bash",
            inputSummary: "rm -rf build", rawArgument: "rm -rf build"
        )))
        // The answer can only be heard after the question has finished playing:
        // `!speaking` is the #81 guard, not a test artifact.
        await waitUntil(10) { lines(fixture.sink).contains { $0.hasPrefix("play end announcement") } }
        await fixture.engine.drain()
        await fixture.speech.emit("yes", isFinal: true)
        await fixture.engine.drain()
    }

    @Test("a spoken yes reaches the server as a decision with via=voice", .tags(.security))
    func spokenAnswerCarriesItsChannel() async throws {
        let fixture = await fixture()
        await answerByVoice(fixture)
        _ = await fixture.engine.stop()
        // The channel is in the trace, in the rule store's record, and therefore in
        // the `DecisionInput` the queue was handed (natter#81: no decision without an
        // input naming who gave it and how).
        #expect(lines(fixture.sink).contains("perm allowOnce Bash via=voice"))
        #expect(fixture.store.resolved.map(\.source) == [.voice])
        #expect(fixture.harness.responses.map(\.allow) == [true], "and the tool ran")
    }

    @Test("the same spoken yes is refused when this client does not hold the audio lease",
          .tags(.security))
    func spokenAnswerFromNonHolderIsRefused() async throws {
        let fixture = await fixture()
        // Another device holds the microphone, so this engine's own claim at start is
        // refused (`LeaseTable` never takes a live role without `takeover`).
        await fixture.engine.leaseAudioToAnotherClient()
        await answerByVoice(fixture)
        let snapshot = fixture.engine.latestSnapshot.get()
        // Read before the teardown, which refuses everything still parked — correctly,
        // and with a `deny` that would otherwise be mistaken for this one.
        let answered = fixture.harness.responses
        _ = await fixture.engine.stop()
        let recorded = lines(fixture.sink)
        #expect(recorded.contains { $0.hasPrefix("perm voice rejected [req_leas] not the audio holder") },
                "the refusal says which ask and why, in \(recorded)")
        // Nothing was decided: no decision line, nothing reported to the rule store,
        // and — the part natter#81 is actually about — the tool did not run.
        #expect(!recorded.contains { $0.hasPrefix("perm allowOnce") })
        #expect(fixture.store.resolved.isEmpty)
        #expect(answered.isEmpty, "the agent was not answered at all while the ask stood")
        // And teardown refused it, as it must: never approved, never left dangling.
        #expect(fixture.harness.responses.map(\.allow) == [false])
        // The question is still on the user's screen, because it is still unanswered.
        #expect(snapshot?.pendingApprovals.map(\.requestID) == ["req_lease"])
    }

    @Test("a typed answer is unaffected by the audio lease", .tags(.security))
    func typedAnswerNeedsNoLease() async throws {
        // The lease governs SPOKEN answers only: a phone that is not holding the
        // microphone may still answer by touch or by typing (§D.3, ADR 0010 §3). If
        // this ever failed, the refusal would have been written against the wrong
        // thing — the client rather than the channel.
        let fixture = await fixture()
        await fixture.engine.leaseAudioToAnotherClient()
        await fixture.engine.start()
        fixture.engine.sendText("tidy the build folder")
        fixture.harness.emit(.permissionAsk(PermissionAsk(
            requestID: "req_typed", toolName: "Bash", displayName: "Bash",
            inputSummary: "rm -rf build", rawArgument: "rm -rf build"
        )))
        await waitUntil(10) { lines(fixture.sink).contains { $0.hasPrefix("play end announcement") } }
        await fixture.engine.drain()
        fixture.engine.sendText("yes")
        await fixture.engine.drain()
        _ = await fixture.engine.stop()
        #expect(lines(fixture.sink).contains("perm allowOnce Bash via=typed"))
        #expect(fixture.store.resolved.map(\.source) == [.typed])
        #expect(fixture.harness.responses.map(\.allow) == [true])
    }
}

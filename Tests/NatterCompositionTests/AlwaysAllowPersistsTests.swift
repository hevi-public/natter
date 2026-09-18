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

/// The security test written deliberately RED in Phase 0.1 and parked with
/// `.disabled`, now green (PR 5.2b).
///
/// The bug it recorded: `VoiceSession.resolve` only grew the engine's in-memory
/// `alwaysAllowed` set. Persistence happened one layer up, in `AppModel.decide`
/// → `PermissionRuleStore.record`, and ONLY the approval card's buttons went
/// through `decide`. So "always allow" said out loud, or typed, was forgotten at
/// the next launch and the tool prompted again — and nothing in the trace said
/// why, because the in-session set made it look like it had worked.
///
/// The fix is the `.decided(ApprovalResolved)` effect: `ApprovalQueue.decide`
/// emits it for EVERY `DecisionSource`, the engine hands it to
/// `onApprovalResolved`, and the app and the CLI record from there instead of
/// from their own button handlers. This test drives the real engine over null
/// audio/TTS and a scripted harness, answers a parked ask by VOICE, and asserts
/// the resolution reaches that seam with the right source.
struct AlwaysAllowPersistsTests {
    /// Minimal stand-in for `PermissionRuleStore.record`: the half that matters
    /// here is "an allowAlways becomes a standing rule". The real store's own
    /// file round trip is `PermissionRuleStoreTests` in NatterApprovalsTests.
    private final class RecordingRuleStore: @unchecked Sendable {
        private let state = Mutex<(resolved: [NatterApprovals.ApprovalResolved], rules: Set<String>)>(([], []))

        /// Exactly the shape `AppModel.approvalRecorder()` and the CLI's
        /// `VoiceSession.make(onApprovalResolved:)` closure have.
        func record(_ resolved: NatterApprovals.ApprovalResolved) {
            state.withLock {
                $0.resolved.append(resolved)
                if resolved.decision == .allowAlways { $0.rules.insert(resolved.ask.toolName) }
            }
        }

        var resolved: [NatterApprovals.ApprovalResolved] { state.withLock { $0.resolved } }
        var rules: Set<String> { state.withLock { $0.rules } }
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

    /// `source` is what the answer arrives as; `answer` is how it is delivered.
    private func runAnswer(
        source: DecisionSource,
        deliver: @escaping (VoiceSession, ScriptedSpeechSource) async -> Void
    ) async throws -> (store: RecordingRuleStore, harness: ScriptedHarness, lines: [String]) {
        let clock = ManualClock()
        let sink = InMemorySink()
        let store = RecordingRuleStore()
        let speech = ScriptedSpeechSource()
        let harness = ScriptedHarness { _, _ in [] }   // parks: the ask is emitted out of band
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
        // aecActive is `config.echoCancellation` under NullAudioBackend, and with
        // AEC on the post-playback echo cooldown is skipped — so a transcript
        // arriving right after the announcement is not dropped by a cooldown the
        // ManualClock would never run out.
        config.echoCancellation = true
        let engine = VoiceSession(
            config: config, clock: clock, tickSource: ManualTickSource(),
            backends: backends, traceSinks: [sink],
            onApprovalResolved: { [store] resolved in store.record(resolved) }
        )
        await engine.start()
        engine.sendText("tidy the build folder")
        harness.emit(.permissionAsk(PermissionAsk(
            requestID: "req_always", toolName: "Bash", displayName: "Bash",
            inputSummary: "git status", rawArgument: "git status"
        )))
        // The announcement has to finish before an answer can be heard: the voice
        // path requires `!speaking`, which is the #81 guard, not a test artifact.
        await waitUntil(10) { lines(sink).contains { $0.hasPrefix("play end announcement") } }
        await engine.drain()
        await deliver(engine, speech)
        await engine.drain()
        _ = await engine.stop()
        #expect(store.resolved.map(\.source) == [source])
        // The approval path is where the client's wire-derived view of the
        // conversation is most easily wrong (asks parked and resolved, notices from
        // three different producers), and the engine's own check is report-only.
        #expect(!lines(sink).contains { $0.hasPrefix("app projection mismatch") })
        return (store, harness, lines(sink))
    }

    @Test("always-allow answered by voice persists", .tags(.security))
    func alwaysAllowByVoicePersists() async throws {
        let run = try await runAnswer(source: .voice) { _, speech in
            // "always allow" is not a fragment of the announcement ("The agent
            // wants to run git status. Allow it?"), so the own-announcement echo
            // window lets it through — which `everyAnnouncementWindowIsRefused`
            // in NatterApprovalsTests covers from the other side.
            await speech.emit("always allow", isFinal: true)
        }
        #expect(run.store.resolved.map(\.decision) == [.allowAlways])
        #expect(run.store.rules == ["Bash"],
                "an 'always' answered by voice must reach the rule store")
        // The tool actually ran, and the trace says how it was answered.
        #expect(run.harness.responses.map(\.allow) == [true])
        #expect(run.lines.contains("perm allowAlways Bash via=voice"))
    }

    /// The typed path had exactly the same bug and for exactly the same reason:
    /// `VoiceSession` resolved it with `via: "typed"` and nothing below
    /// `AppModel.decide` wrote to the store. One seam fixes both.
    @Test("always-allow answered by typed text persists", .tags(.security))
    func alwaysAllowByTypedTextPersists() async throws {
        let run = try await runAnswer(source: .typed) { engine, _ in
            engine.sendText("always allow")
        }
        #expect(run.store.rules == ["Bash"])
        #expect(run.harness.responses.map(\.allow) == [true])
        #expect(run.lines.contains("perm allowAlways Bash via=typed"))
        // Answering the prompt is not a conversation turn: only the first send
        // reached the harness.
        #expect(run.harness.sent == ["tidy the build folder"])
    }

    /// The path that always worked, asserted through the SAME seam — so the
    /// three channels are now one code path rather than two.
    @Test("always-allow answered by the card still persists", .tags(.security))
    func alwaysAllowByCardPersists() async throws {
        let run = try await runAnswer(source: .ui) { engine, _ in
            engine.decidePermission(requestID: "req_always", .allowAlways)
        }
        #expect(run.store.rules == ["Bash"])
        #expect(run.lines.contains("perm allowAlways Bash via=ui"))
    }

    /// An allowOnce or a deny is reported too — the rule store's history list is
    /// every answer, and only `allowAlways` becomes a standing rule.
    @Test("an allowOnce is reported but creates no standing rule", .tags(.security))
    func allowOnceCreatesNoRule() async throws {
        let clock = ManualClock()
        let sink = InMemorySink()
        let store = RecordingRuleStore()
        let speech = ScriptedSpeechSource()
        let harness = ScriptedHarness { _, _ in [] }
        let backends = PipelineBackends(
            microphoneAuthorization: {},
            provisionsLocalVoices: false,
            speechSource: { _ in speech },
            audio: { NullAudioBackend() },
            harness: { _ in harness },
            synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: 0.05) }
        )
        var config = ChatConfig()
        config.auditoryCues = false
        config.echoCancellation = true
        let engine = VoiceSession(
            config: config, clock: clock, tickSource: ManualTickSource(),
            backends: backends, traceSinks: [sink],
            onApprovalResolved: { [store] resolved in store.record(resolved) }
        )
        await engine.start()
        engine.sendText("tidy the build folder")
        harness.emit(.permissionAsk(PermissionAsk(
            requestID: "req_once", toolName: "Write", displayName: "Write",
            inputSummary: "/tmp/notes.md", rawArgument: "/tmp/notes.md"
        )))
        await waitUntil(10) { lines(sink).contains { $0.hasPrefix("play end announcement") } }
        await engine.drain()
        await speech.emit("yes", isFinal: true)
        await engine.drain()
        _ = await engine.stop()
        #expect(store.resolved.map(\.decision) == [.allowOnce])
        #expect(store.rules.isEmpty)
    }
}

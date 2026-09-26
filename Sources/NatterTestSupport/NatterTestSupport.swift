/// Test support, as a regular library so every test target can share it: the
/// scripted stand-in for each backend protocol (`ScriptedHarness`,
/// `ScriptedSpeechSource`, `ScriptedAudioBackend`, `ScriptedSynthesizer`),
/// `RecordingCuePlayer`, `Fixtures`, and the `Replay/` machinery below. No
/// product target may depend on it — `scripts/check-architecture.py` enforces
/// that. The plan named the fakes `ScriptedAgentHarness`, `FakeSTT`,
/// `FakeAudioIO` and `FakeTTS` (verification design §1.3); they were built
/// under the names above. Two other planned residents do not exist (checked
/// 2026-09-22): in-memory stores, because persistence tests use temporary
/// directories and the trace's `InMemorySink` lives in NatterTrace; and
/// `Capabilities`, the runtime capability switch of verification design §6,
/// because no test yet needs a microphone, a window server, a live `claude`
/// or FoundationModels.
/// (An `InProcessTransport` with `drop/delay/disconnect` was long planned here
/// for the async transport family; that family was never built out beyond
/// `NatterProtocol`'s own `InProcessLink.pair()`, which PR #130's review
/// removed 2026-09-17 as unreachable — see `Transport.swift`. Nothing here ever
/// implemented drop/delay/disconnect.) `ManualClock` and
/// `ManualTickSource` live in NatterSupport (PR 0.4): the engine's `clock:` /
/// `tickSource:` parameters and the test doubles share one protocol, and a
/// product target must not import this library to get them.
///
/// Holds `Fixtures`, and since PR 0.6 `ScriptedHarness` (a provisional
/// `AgentHarness` that answers every send with scripted events) and
/// `ScriptedSpeechSource` (the plan's `FakeSTT`); since PR 1.2
/// `RecordingCuePlayer` (RecordingCuePlayer.swift), a `CuePlayer` that
/// records `(cue, at: Date)` and `stopWorking()` calls instead of sounding;
/// the rest arrives with the phases that need it. Depends on NatterAgent and
/// NatterSpeech for those two protocols, and on NatterCues for `CuePlayer`
/// (architecture/modules.json).
///
/// `Replay/` (PR 3.1) is the replay harness's engine-independent half:
/// `ReplayScript` (Codable timed inputs), `UptakeChannel` (the rendezvous that
/// makes a fake's delivery observable), `ReplayHarness` /
/// `ScriptedAudioBackend` / `ScriptedSynthesizer` (script-driven backends),
/// `DecisionTrace` (recorder → golden text), `TraceInvariants`,
/// `LegacyTraceParser` (`docs/traces/*.log` → a script) and `GoldenFile`.
/// `ScriptedAudioBackend` conforms to NatterAudio's `AudioBackend`; that
/// dependency was imported here from PR 3.1 but declared only on 2026-09-22
/// (architecture/modules.json).
/// `TraceReplayer` — the part that builds a `ChatEngine` — deliberately lives
/// in `Tests/NatterReplayTests` instead: it needs `@testable import
/// NatterComposition` for the internal `PipelineBackends` seam and the host's
/// `drain()`, and this library must not depend on the legacy monolith, or
/// every Natter* test target would link it.
public enum NatterTestSupportModule {
    public static let version = 1
}

/// Test support, as a regular library so every test target can share it:
/// `ScriptedAgentHarness` (replays stream-
/// json, parks on `can_use_tool`), `FakeAudioIO`, `FakeSTT`, `FakeTTS`,
/// `RecordingCuePlayer` re-export, in-memory stores, `InProcessTransport` with
/// `drop/delay/disconnect`, fixture loaders, `Capabilities` (ci / audioInput /
/// windowServer / claudeAuth / foundationModels). No product target may depend
/// on it — `scripts/check-architecture.py` enforces that. `ManualClock` and
/// `ManualTickSource` live in NatterSupport (PR 0.4): the engine's `clock:` /
/// `tickSource:` parameters and the test doubles share one protocol, and a
/// product target must not import this library to get them.
///
/// Holds `Fixtures`, and since PR 0.6 `ScriptedHarness` (a provisional
/// `AgentHarness` that answers every send with scripted events) and
/// `ScriptedSpeechSource` (the `FakeSTT` above); the rest arrives with the
/// phases that need it. Depends on NatterAgent and NatterSpeech for those
/// two protocols (architecture/modules.json).
public enum NatterTestSupportModule {
    public static let version = 1
}

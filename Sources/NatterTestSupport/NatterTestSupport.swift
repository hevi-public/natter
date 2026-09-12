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
/// Holds `Fixtures` so far; the rest arrives with the phases that need it.
public enum NatterTestSupportModule {
    public static let version = 1
}

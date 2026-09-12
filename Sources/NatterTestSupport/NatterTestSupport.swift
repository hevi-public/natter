/// Test support, as a regular library so every test target can share it:
/// `ManualClock`/`ManualTickSource`, `ScriptedAgentHarness` (replays stream-
/// json, parks on `can_use_tool`), `FakeAudioIO`, `FakeSTT`, `FakeTTS`,
/// `RecordingCuePlayer` re-export, in-memory stores, `InProcessTransport` with
/// `drop/delay/disconnect`, fixture loaders, `Capabilities` (ci / audioInput /
/// windowServer / claudeAuth / foundationModels). No product target may depend
/// on it — `scripts/check-architecture.py` enforces that.
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterTestSupportModule {
    public static let version = 1
}

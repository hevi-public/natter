/// Foundation-only leaf shared by every other module. What is here after
/// PR 1.1: `TraceConfig.fromEnvironment` — with `ProcessEnvironment` (2.2, the
/// environment a subprocess inherits and the PATH search order) the only
/// `ProcessInfo` readers outside an executable's `main` (0.3);
/// `EngineClock` with `SystemClock` /
/// `ManualClock`, and `TickSource` with `ThreadTickSource` (the raw ticker
/// thread, moved verbatim from ChatEngine) / `ManualTickSource` (0.4);
/// `CLIError`, `Epoch`, `GateFlag`, `LockedBox` (Primitives.swift, moved
/// verbatim from SpeechChatCore/Support.swift, `@unchecked Sendable` kept —
/// they are lock-protected).
/// Still to move in (plan §1.1): `Paths`/`AppSupportLocator` (single owner
/// of the Application Support folder name and all env overrides).
public enum NatterSupportModule {
    public static let version = 1
}

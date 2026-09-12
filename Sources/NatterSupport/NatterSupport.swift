/// Foundation-only leaf shared by every other module. What is here after
/// PR 0.4: `TraceConfig.fromEnvironment` — the only `ProcessInfo` reader
/// outside an executable's `main` (0.3); `EngineClock` with `SystemClock` /
/// `ManualClock`, and `TickSource` with `ThreadTickSource` (the raw ticker
/// thread, moved verbatim from ChatEngine) / `ManualTickSource` (0.4).
/// Still to move in (plan §1.1): `Mutex`/`Atomic` primitives replacing
/// `LockedBox`/`GateFlag`/`Epoch`, `Paths`/`AppSupportLocator` (single owner
/// of the Application Support folder name and all env overrides),
/// `NatterError` (today `CLIError`).
public enum NatterSupportModule {
    public static let version = 1
}

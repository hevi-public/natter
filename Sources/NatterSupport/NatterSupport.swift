/// Foundation-only leaf shared by every other module. What is here after
/// PR 0.3: `TraceConfig.fromEnvironment` — the only `ProcessInfo` reader
/// outside an executable's `main`. Still to move in (plan §1.1):
/// `Mutex`/`Atomic` primitives replacing `LockedBox`/`GateFlag`/`Epoch`,
/// `EngineClock`/`TickSource` (the raw ticker thread as `ThreadTickSource`,
/// PR 0.4), `Paths`/`AppSupportLocator` (single owner of the Application
/// Support folder name and all env overrides), `NatterError` (today `CLIError`).
public enum NatterSupportModule {
    public static let version = 1
}

/// Foundation-only leaf shared by every other module: `Mutex`/`Atomic`
/// primitives replacing `LockedBox`/`GateFlag`/`Epoch`,
/// `NatterClock`/`TickSource` (the raw ticker thread as `ThreadTickSource`),
/// `Paths`/`AppSupportLocator` (single owner of the Application Support folder
/// name and all env overrides), `NatterError` (today `CLIError`), and
/// `TraceConfig.fromEnvironment` — the only `ProcessInfo` reader outside an
/// executable's `main`.
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterSupportModule {
    public static let version = 1
}

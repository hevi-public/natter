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
/// Since PR 5.2 also `SpokenText.normalizedForComparison`, and since PR 6.3
/// `ApprovalVoiceAnswer.parse` with `AnnouncementEcho`
/// (ApprovalVoiceAnswer.swift): the two pieces of the spoken-answer rule that
/// BOTH sides of the client/server seam need, which may therefore live only in a
/// shared leaf (plan §1.2; ADR 0010's amendment of 2026-09-13). The mapping onto
/// `PermissionDecision` stays in NatterProtocol.
/// Since PR 7.4 also `AppSupportLocator` — plan §1.1's `Paths`, the single
/// owner of the Application Support folder name and of all three file
/// overrides — which PR 8.3 then made the owner of the one-time move of that
/// folder from `…/SpeechChat` to `…/Natter` as well
/// (`migrateFromLegacyFolderIfNeeded`).
public enum NatterSupportModule {
    public static let version = 1
}

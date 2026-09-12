/// Server side. `AgentHarness`/`HarnessSession` protocols, `HarnessEvent`,
/// `HarnessCapabilities`, `HarnessLaunchSpec`, `SystemPrompt` composition
/// (today's compiled constants become overridable resources);
/// `ClaudeCLIHarness` = all of `ClaudeStream.swift` (executable resolution,
/// `restrictionArguments`, `parse(line:)` made pure and internal, control
/// writes) plus `pendingInterruptAcks` accounting, because it is a Claude
/// stream-json quirk; `ClaudePermissionRequest.parse`; `OneShotModel` with the
/// `claude -p` one-shot behind `ChatTitler`.
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterAgentModule {
    public static let version = 1
}

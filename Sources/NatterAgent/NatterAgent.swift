/// Server side. `AgentHarness`/`HarnessSession` protocols, `HarnessEvent`,
/// `HarnessCapabilities`, `HarnessLaunchSpec`, `SystemPrompt` composition
/// (today's compiled constants become overridable resources);
/// `ClaudeCLIHarness` = all of `ClaudeStream.swift` (executable resolution,
/// `restrictionArguments`, `parse(line:)` made pure and internal, control
/// writes) plus `pendingInterruptAcks` accounting, because it is a Claude
/// stream-json quirk; `ClaudePermissionRequest.parse`; `OneShotModel` with the
/// `claude -p` one-shot behind `ChatTitler`.
///
/// Holds since PR 0.6: the PROVISIONAL `AgentHarness<Event>` protocol, which
/// `ClaudeStream` (still in SpeechChatCore) conforms to; PR 2.2 replaces it
/// with the `AgentHarness`/`HarnessSession` pair and `HarnessEvent`.
public enum NatterAgentModule {
    public static let version = 1
}

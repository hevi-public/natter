/// Server side: the agent the conversation talks to, behind a protocol.
///
/// Here since PR 2.2 (plan §3): `HarnessEvent` (today's Claude vocabulary,
/// verbatim), `AgentHarness` (one live session) and `AgentHarnessFactory` with
/// `HarnessCapabilities`/`HarnessLaunchSpec` (`HarnessKind` moved to
/// NatterProtocol on 2026-12-02, ADR 0023, which also added
/// `CopilotCLIHarness`, GitHub Copilot CLI over ACP); `ClaudeCLIHarness`
/// = all of the former `SpeechChatCore/ClaudeStream.swift` (executable
/// resolution, `restrictionArguments`, `launchArguments`, the pure
/// `parse(line:)`, the control writes, the stderr tail) with the captured
/// stdout buffer replaced by `LineSplitter` and `shutdown()` now finishing the
/// event stream; `ClaudePermissionRequest.rawArgument`/`summarize`, the
/// wire-level reads of a `can_use_tool` input; the `voiceSystemPrompt` /
/// `voiceCodingAddendum` constants, still compiled and still composed by the
/// caller until `PromptLibrary` (#52/#53).
///
/// Since PR 2.3: `OneShotModel` with `ClaudeOneShot` (the short-lived
/// `claude -p --output-format json` call) and `ChatTitler` over it — policy
/// only now, and on its way to `Conversation.autoTitle` in Phase 5.
///
/// Still to come (plan §1.1): `SystemPrompt` composition; the harness-neutral
/// event vocabulary of design doc §D.1 — `turnDone(TurnOutcome)` with
/// `.interrupted`, which is when `ChatEngine.pendingInterruptAcks` can move in
/// here (it did NOT in 2.2: see `ClaudeCLIHarness.interrupt()`).
public enum NatterAgentModule {
    public static let version = 1
}

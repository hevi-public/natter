import NatterAgent

/// `public typealias` re-exports for what PR 2.2/2.3 (plan §3) moved into
/// NatterAgent and an app-level target still names through `SpeechChatCore`, so
/// no call site had to change with the file.
///
/// `ClaudeCLIHarness` itself is deliberately NOT re-exported: nothing outside
/// this module ever named `ClaudeStream`, and the engine is the only thing that
/// should be able to spawn an agent.
public typealias ChatTitler = NatterAgent.ChatTitler

import NatterClient

/// `public typealias` re-exports for what PR 6.2 (plan §3 Phase 6) moved into
/// NatterClient, so `speechtest`, `SpeechChatApp`, `LayoutLoopProbe`'s neighbours
/// and the characterization tests keep compiling against `SpeechChatCore.<Name>`
/// unchanged. The same pattern as ProtocolReexports.swift / AgentReexports.swift /
/// ApprovalsReexports.swift; all of it goes when `SpeechChatCore` does (plan §3,
/// 8.1).
///
/// Declaration: NatterClient/ClientViewState.swift. The name is the one §B.7 gives
/// it — a client's view of a conversation, not "the UI's snapshot" — and the old
/// spelling is what ~40 call sites in `ChatView`, `AppModel`, `ChatStore` and
/// `Chat.swift` use.
public typealias UISnapshot = NatterClient.ClientViewState
/// Declaration: NatterClient/ConversationViewModel.swift.
public typealias EngineViewModel = NatterClient.ConversationViewModel

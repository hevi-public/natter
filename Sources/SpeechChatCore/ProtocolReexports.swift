import NatterProtocol

/// `public typealias` re-exports for every wire-level type PR 2.1 (plan §3)
/// moved into NatterProtocol, so speechtest/SpeechChatApp and every call
/// site in this module keep compiling against `SpeechChatCore.<Name>`
/// unchanged. Each type's declaration, doc comment and any behaviour that
/// stayed behind (phrasing methods, voice selection) live at the modules
/// named in the comment beside it.
public typealias ChatTurn = NatterProtocol.ChatTurn
public typealias ChatStatus = NatterProtocol.ChatStatus
public typealias MicMode = NatterProtocol.MicMode
public typealias BargeInMode = NatterProtocol.BargeInMode
public typealias CapabilityLevel = NatterProtocol.CapabilityLevel
/// Declaration: NatterProtocol/ConversationConfig.swift. The per-conversation
/// half of `ChatConfig` since PR 7.4b (ADR 0011) — on the wire, and the shape
/// `conversations.json` persists.
public typealias ConversationConfig = NatterProtocol.ConversationConfig
public typealias PromptOverrides = NatterProtocol.PromptOverrides
/// Declaration: NatterProtocol.PermissionWireTypes.swift. Phrasing/risk/parse
/// methods: `extension PermissionAsk` in ToolPermission.swift.
public typealias PermissionAsk = NatterProtocol.PermissionAsk
public typealias PermissionDecision = NatterProtocol.PermissionDecision
/// Declaration: NatterProtocol.SpeechType.swift. `voice(engine:conversationVoice:)`:
/// `extension SpeechType` in NatterSpeech/SpeechType.swift (moved there from
/// this module's own SpeechType.swift in PR 4.1, plan §3 Phase 4, alongside
/// `LocalTTS` which it needs).
public typealias SpeechType = NatterProtocol.SpeechType

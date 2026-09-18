import Foundation
import NatterProtocol
import NatterSupport

// The classifier moved to `NatterSupport/ApprovalVoiceAnswer.swift` in PR 6.3
// (plan §3 Phase 6.3), having lived here since PR 5.1 and in
// `SpeechChatCore/ToolPermission.swift` before that. Nothing about WHAT counts as
// an answer changed: every table entry, the normaliser and the 4-word limit moved
// byte-for-byte, with their `.security` tests (now
// `Tests/NatterSupportTests/ApprovalVoiceAnswerTests.swift`).
//
// Why it left a server module, recorded here because this is where a reader looks
// for it (the reasoning is ADR 0010's amendment of 2026-09-13): the CLIENT owns the
// utterance. A spoken "yes" has to be recognised as an answer where it is heard,
// before it can become a barge-in or an ordinary utterance — one event, no round
// trip — and plan §1.2 lets a client module reach only the three shared leaves. The
// server still decides whether a spoken answer is ALLOWED: `SessionServer`
// accepts `via: .voice` only from the audio-lease holder and never when it was
// captured while our own voice was playing. Classification is shared; authority is
// server-side.
//
// `ApprovalVoiceAnswer.decision` — the mapping onto `PermissionDecision` — is in
// NatterProtocol, next to the type it produces.

/// The name this type has carried in this module since PR 5.1, kept so every call
/// site here and in the tests compiles unchanged.
/// Declaration: `NatterSupport/ApprovalVoiceAnswer.swift`.
public typealias ApprovalVoiceAnswer = NatterSupport.ApprovalVoiceAnswer

// `public typealias PermissionVoiceAnswer` — the name it carried while it lived in
// `SpeechChatCore` — was dropped with that target in PR 8.1, as PR 5.1 said it would
// be. Nothing outside this module had named it since 6.3.

/// Why the app is speaking.
///
/// The voice follows from this, so the user can tell "Claude answered" from
/// "the app needs something from me" before parsing a single word — which is
/// the whole point when you are looking at another window. Add a case here
/// when the app gains another thing to say for itself (a failure it wants
/// heard, a background task finishing); the synthesis path needs no changes.
///
/// Moved from SpeechChatCore/SpeechType.swift in PR 2.1 (plan §3), doc
/// comment included. `voice(engine:conversationVoice:)` stays in
/// SpeechChatCore as an `extension SpeechType` — it imports `LocalTTS`,
/// which NatterProtocol may not depend on (plan §1.2: no non-Foundation
/// imports in the protocol).
public enum SpeechType: String, Sendable, CaseIterable, Codable {
    /// Claude's own words: the conversation voice from `ChatConfig.ttsVoice`.
    case reply
    /// The app speaking as itself — currently a tool-approval request.
    case announcement
}

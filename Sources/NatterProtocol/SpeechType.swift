import Foundation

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

/// The identity of one utterance handed to the TTS pipeline (natter#204,
/// 2026-09-28). It rides with the request through synthesis and playback and
/// comes back on the pipeline's three signals — started, ended, dropped — so
/// a caller that queued a particular line can tell ITS line's playback from
/// every other sentence's. A presentation step's display action fires on its
/// own step's start, which is the reason it exists (ADR 0018 decision 6).
///
/// Here rather than in NatterSpeech because the presentation scheduler
/// (`NatterDisplay`) matches on it, and NatterDisplay may reach only
/// NatterProtocol and NatterSupport (`architecture/modules.json`). It is not
/// on the wire: nothing a server sends names a client's utterance.
///
/// Callers that do not care about ids get a fresh one by default
/// (`SpeechRequest.init`, `VoiceClient.speak`), so a reply sentence and an
/// announcement are queued exactly as before.
public struct SpeechID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID
    public init(rawValue: UUID = UUID()) { self.rawValue = rawValue }
    /// The first eight hex digits, for a trace line.
    public var description: String { String(rawValue.uuidString.prefix(8)).lowercased() }
}

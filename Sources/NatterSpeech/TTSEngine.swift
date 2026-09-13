import Foundation

/// The three synthesis backends, replacing the stringly-typed
/// `"kokoro"|"qwen"|"apple"` `ChatConfig.ttsEngine` carried before PR 4.4
/// (plan §3 Phase 4). Lives in NatterSpeech, not NatterProtocol: plan §1.4
/// puts the TTS engine choice on `ClientAudioConfig`, which is client-side
/// only and never crosses the wire to a server.
///
/// On disk, `ConversationConfigSnapshot.ttsEngine` (SpeechChatApp) stays a
/// bare `String` — a snapshot written by a future engine name, or corrupted
/// by hand, must still decode instead of losing the whole conversation; see
/// `ConversationConfigSnapshot.makeConfig()`, which decodes via
/// `TTSEngine(rawValue:)` and falls back to `.kokoro` with a notice on
/// anything unrecognised.
public enum TTSEngine: String, Codable, Sendable, CaseIterable {
    /// Local MLX model, small and fast (mlx-community/Kokoro-82M-bf16).
    case kokoro
    /// Local MLX model, more expressive, supports `--instruct` styling.
    case qwen
    /// The system `AVSpeechSynthesizer` — no local model, no venv.
    case apple
}

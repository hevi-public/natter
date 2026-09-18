import Foundation

/// The three synthesis backends, replacing the stringly-typed
/// `"kokoro"|"qwen"|"apple"` `ChatConfig.ttsEngine` carried before PR 4.4
/// (plan §3 Phase 4). Lives in NatterSpeech, not NatterProtocol: plan §1.4
/// puts the TTS engine choice on `ClientAudioConfig`, which is client-side
/// only and never crosses the wire to a server.
///
/// On disk it stays a bare `String` — a file written by a future engine name, or
/// corrupted by hand, must still decode instead of losing the whole
/// conversation. The rule lives in `NatterClient.ClientAudioConfig`
/// (`engine(fromRaw:)`) since PR 7.4b and is shared by the two readers of those
/// bytes: `preferences.json`, where the engine choice is now stored once per
/// device (ADR 0011), and the pre-7.4b per-conversation record, which is still
/// read once to seed it. Either way an unrecognised name falls back to `.kokoro`
/// with a notice.
public enum TTSEngine: String, Codable, Sendable, CaseIterable {
    /// Local MLX model, small and fast (mlx-community/Kokoro-82M-bf16).
    case kokoro
    /// Local MLX model, more expressive, supports `--instruct` styling.
    case qwen
    /// The system `AVSpeechSynthesizer` — no local model, no venv.
    case apple
}

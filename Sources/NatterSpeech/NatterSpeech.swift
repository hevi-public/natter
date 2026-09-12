/// Client side. `SpeechRecognizer` protocol + `SpeechAnalyzerRecognizer`;
/// `SpeechSynthesizer` protocol + `LocalTTSWorker` (as an actor, fixing the
/// single-waiter slot) + `AppleSynthesizer` + `NullSynthesizer`; the
/// `TTSEngine` enum replacing `"kokoro"|"qwen"|"apple"`; `SpeechType`/voice
/// selection; `SentenceChunker` (`extractSentences`, `cleanForSpeech`);
/// `SpeechPipeline` (synth + playback stages with the double epoch check);
/// `LocalVoiceProvisioner` (venv setup and local TTS install).
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterSpeechModule {
    public static let version = 1
}

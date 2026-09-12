/// Client side. `SpeechRecognizer` protocol + `SpeechAnalyzerRecognizer`;
/// `SpeechSynthesizer` protocol + `LocalTTSWorker` (as an actor, fixing the
/// single-waiter slot) + `AppleSynthesizer` + `NullSynthesizer`; the
/// `TTSEngine` enum replacing `"kokoro"|"qwen"|"apple"`; `SpeechType`/voice
/// selection; `SentenceChunker` (`extractSentences`, `cleanForSpeech`);
/// `SpeechPipeline` (synth + playback stages with the double epoch check);
/// `LocalVoiceProvisioner` (venv setup and local TTS install).
///
/// Holds since PR 0.6: the `SpeechSource` and `Synthesizer` protocols with
/// `NullSpeechSource` and `NullSynthesizer` (headless runs). The live
/// conformers (`SpeechAnalyzerSource`, `AppleSynthesizer`, `TTSWorker`) stay
/// in SpeechChatCore next to STT.swift/TTSWorker.swift until Phase 4.
public enum NatterSpeechModule {
    public static let version = 1
}

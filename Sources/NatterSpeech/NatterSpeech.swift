/// Client side. `SpeechSource` protocol + `SpeechAnalyzerSource`;
/// `Synthesizer` protocol + `TTSWorker` (still `@unchecked Sendable`; the
/// single-waiter slot is PR 4.3) + `AppleSynthesizer` + `NullSynthesizer`;
/// `SpeechType`/voice selection (`SpeechType.voice(engine:conversationVoice:)`,
/// `SpeechRequest`); `SentenceChunker` (`extractSentences`, `cleanForSpeech`);
/// `LocalTTS`, `VenvSetup`; `SpeechPipeline` (the synth + playback stages
/// with the double epoch check, parameterised so it needs no `NatterAudio`
/// import — PR 4.2); `TTSEngine` (the enum replacing
/// `"kokoro"|"qwen"|"apple"`, PR 4.4 — `ConversationConfigSnapshot` on disk
/// still stores the bare String, decoding an unrecognised one to `.kokoro`).
/// Still to come: `LocalVoiceProvisioner` (venv provisioning as an
/// `AsyncThrowingStream`, PR 4.5).
///
/// Holds since PR 0.6: the `SpeechSource` and `Synthesizer` protocols with
/// `NullSpeechSource` and `NullSynthesizer` (headless runs). The live
/// conformers (`SpeechAnalyzerSource`, `AppleSynthesizer`, `TTSWorker`) moved
/// in from SpeechChatCore in PR 4.1, alongside `STT.swift`, `AppleTTS.swift`,
/// `LocalTTS.swift`, `VenvSetup.swift`, `SentenceChunker.swift` and
/// `SpeechType.swift` (the `voice(engine:conversationVoice:)` extension and
/// `SpeechRequest`) — the pipeline's remaining audio-facing seam still in the
/// legacy target is `PipelineBackends.live`/`.headless` themselves, which
/// wire these into `ChatEngine.startPipeline`.
public enum NatterSpeechModule {
    public static let version = 1
}

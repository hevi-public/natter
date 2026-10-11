/// Client side. `SpeechSource` protocol + `SpeechAnalyzerSource`;
/// `Synthesizer` protocol + `TTSWorker` (still `@unchecked Sendable`; the
/// single-waiter slot is PR 4.3) + `AppleSynthesizer` + `NullSynthesizer`;
/// `SpeechType`/voice selection (`SpeechType.voice(engine:conversationVoice:)`,
/// `SpeechRequest`); `SentenceChunker` (`extractSentences`, `cleanForSpeech`);
/// `SpokenReplyFilter` (what of a streaming reply is spoken at all, ADR 0021 part A,
/// with `ReplyBuffer` and `ReplyMarkup` as its scanning); `SpokenSentenceBuffer`
/// (the reply path's sentence buffer, keeping each sentence's raw range for the
/// read-along highlight, natter#135);
/// `LocalTTS`, `VenvSetup`; `SpeechPipeline` (the synth + playback stages
/// with the double epoch check, parameterised so it needs no `NatterAudio`
/// import — PR 4.2); `TTSEngine` (the enum replacing
/// `"kokoro"|"qwen"|"apple"`, PR 4.4 — on disk it is still a bare String,
/// decoding an unrecognised one to `.kokoro`; the rule is
/// `NatterClient.ClientAudioConfig.engine(fromRaw:)` since PR 7.4b);
/// `LocalVoiceProvisioner` (the venv provisioning decision logic —
/// resolve/toolchain-check/provision/verify — as an
/// `AsyncThrowingStream<InstallProgress>`, PR 4.5; `ChatEngine` keeps the
/// actor-only effects: the abort check, trace lines, transcript notices, and
/// published status).
///
/// Holds since PR 0.6: the `SpeechSource` and `Synthesizer` protocols with
/// `NullSpeechSource` and `NullSynthesizer` (headless runs). The live
/// conformers (`SpeechAnalyzerSource`, `AppleSynthesizer`, `TTSWorker`) moved
/// in from SpeechChatCore in PR 4.1, alongside `STT.swift`, `AppleTTS.swift`,
/// `LocalTTS.swift`, `VenvSetup.swift`, `SentenceChunker.swift` and
/// `SpeechType.swift` (the `voice(engine:conversationVoice:)` extension and
/// `SpeechRequest`). What wires them into a session is
/// `NatterClient.ClientBackends.live`/`.headless` since PR 8.1 — the client half of
/// what used to be `SpeechChatCore.PipelineBackends`.
public enum NatterSpeechModule {
    public static let version = 1
}

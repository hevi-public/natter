import Foundation
import NatterAgent
import NatterAudio
import NatterSpeech
import NatterSupport

// MARK: - the engine's replaceable edges (plan §3 PR 0.6)

/// The one agent backend there is. A `let` rather than a fresh value per
/// launch because it is stateless; Phase 5 picks it from a table by
/// `HarnessKind` when there is a second one.
private let claudeHarnessFactory = ClaudeCLIHarnessFactory()

/// Factories for the four things `ChatEngine.startPipeline` builds that need
/// a device, a model or a process: the audio graph, the recognizer, the
/// synthesizer and the agent harness — plus the two startup prerequisites
/// that only exist for a live machine (the microphone TCC prompt and the
/// local-voice venv). `.live` is today's construction, byte-for-byte in what
/// it logs; `.headless` runs the whole engine on a Mac with no microphone and
/// no speakers (`speechtest chat --headless`), against the real `claude`.
///
/// Stored properties are internal on purpose: tests (`@testable`) assemble
/// their own mix (null audio + `ScriptedHarness`), product code picks one of
/// the two presets — an injectable harness is not something an app-level
/// caller should be able to swap.
public struct PipelineBackends: Sendable {
    /// One live agent session (PR 2.2: `NatterAgent.AgentHarness`, whose events
    /// are `HarnessEvent` — the vocabulary the engine's pump maps one to one).
    typealias Harness = any AgentHarness

    /// Runs before the recognizer is built. Live: `ensureMicrophoneAuthorization`.
    var microphoneAuthorization: @Sendable () async throws -> Void
    /// Whether `ensureLocalVoicesInstalled` runs (it still skips itself for
    /// the `apple` engine). False for headless: the synthesizer is a fake.
    var provisionsLocalVoices: Bool
    /// Built prepared: a long await the engine re-checks its generation after.
    var speechSource: @Sendable (ChatConfig) async throws -> any SpeechSource
    var audio: @Sendable () throws -> any AudioBackend
    var harness: @Sendable (ChatConfig) throws -> Harness
    var synthesizer: @Sendable (ChatConfig) throws -> any Synthesizer

    /// Today's construction, moved from `startPipeline` unchanged: the
    /// `ttsEngine == .apple` choice between `appleGenerateWav` and a
    /// persistent `TTSWorker`, the `ClaudeCLIHarness` launch spec, the
    /// `SpeechAnalyzer` pair for `config.localeID`.
    public static let live = PipelineBackends(
        microphoneAuthorization: { try await ensureMicrophoneAuthorization() },
        provisionsLocalVoices: true,
        speechSource: { config in
            try await SpeechAnalyzerSource(localeID: config.localeID)
        },
        audio: { try AVAudioBackend() },
        harness: { config in
            // The system prompt is composed HERE, by the caller, exactly as
            // `ClaudeStream.init` composed it before PR 2.2; a `PromptLibrary`
            // takes the job over with #52/#53 (NatterAgent module comment).
            try claudeHarnessFactory.launch(HarnessLaunchSpec(
                model: config.model,
                resumeSessionID: config.resumeSessionID,
                workspaceDirectory: config.workspaceDirectory,
                capability: config.capability,
                privateFolders: config.privateFolders,
                systemPrompt: config.capability == .fullAgent
                    ? voiceSystemPrompt + voiceCodingAddendum
                    : voiceSystemPrompt
            ))
        },
        synthesizer: { config in
            // Persistent TTS process: model loads once (overlapping chat startup),
            // then each sentence costs only generation time instead of a full
            // process spawn + model load.
            if config.ttsEngine == .apple {
                return AppleSynthesizer()
            }
            return try TTSWorker(engine: config.ttsEngine)
        }
    )

    /// No microphone, no speakers, no local voices — and the real `claude`.
    /// What `scripts/verify-typed.sh --headless` runs.
    public static let headless = PipelineBackends(
        microphoneAuthorization: {},
        provisionsLocalVoices: false,
        speechSource: { _ in NullSpeechSource() },
        audio: { NullAudioBackend() },
        harness: live.harness,
        synthesizer: { _ in NullSynthesizer() }
    )
}

// MARK: - live conformers

// `SpeechAnalyzerSource`, `AppleSynthesizer` and `extension TTSWorker:
// Synthesizer` moved to NatterSpeech in PR 4.1 (plan §3 Phase 4) — the last
// of the pipeline's live backend conformers to leave this file; `.live` above
// now names them across the module boundary, same construction, unchanged.

// `extension GateFlag: MicGateReading` moved to NatterAudio in PR 6.2, with the
// mic tap's installation: the gate is `NatterSupport`'s and the protocol is
// NatterAudio's, so the module that declares the protocol is where the
// conformance belongs — and `VoiceClient`, which now passes the gate to
// `installMicTap`, may not declare it on another module's behalf.

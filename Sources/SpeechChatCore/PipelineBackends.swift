import AVFoundation
import Foundation
import NatterAgent
import NatterAudio
import NatterSpeech
import NatterSupport
import Speech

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
    /// `ttsEngine == "apple"` choice between `appleGenerateWav` and a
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
            if config.ttsEngine == "apple" {
                return AppleSynthesizer()
            }
            return try TTSWorker(engineName: config.ttsEngine)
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

// MARK: - live conformers (stay in SpeechChatCore until Phase 4 / PR 2.2)

/// The live `SpeechSource`: `makeTranscriber` + `SpeechAnalyzer` +
/// `bestAvailableAudioFormat`, moved from `ChatEngine.startPipeline`
/// (ChatEngine.swift:1123–1136, 1174–1176, 1194, 1287–1299 at 6936d0b). The
/// async initialiser does the preparation so every stored property is a
/// `let`; the engine re-checks its generation once, after construction,
/// where it used to re-check between each of these awaits (the skipped
/// intermediate checks guarded only local allocations, never engine state).
final class SpeechAnalyzerSource: SpeechSource {
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    let analyzerFormat: AVAudioFormat
    private let inputSequence: AsyncStream<AnalyzerInput>
    private let inputBuilder: AsyncStream<AnalyzerInput>.Continuation

    init(localeID: String?) async throws {
        let transcriber = try await makeTranscriber(localeID: localeID, volatileResults: true)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw CLIError("no compatible audio format for SpeechTranscriber")
        }
        self.transcriber = transcriber
        self.analyzer = analyzer
        self.analyzerFormat = analyzerFormat
        (inputSequence, inputBuilder) = AsyncStream<AnalyzerInput>.makeStream()
    }

    func preheat() async throws {
        try await analyzer.prepareToAnalyze(in: analyzerFormat)
    }

    func start() async throws {
        try await analyzer.start(inputSequence: inputSequence)
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        inputBuilder.yield(AnalyzerInput(buffer: buffer))
    }

    var results: any AsyncSequence<SpeechResult, any Error> {
        transcriber.results.map { result in
            (text: String(result.text.characters).trimmingCharacters(in: .whitespaces), isFinal: result.isFinal)
        }
    }

    func stop() {
        inputBuilder.finish()
    }
}

/// `appleGenerateWav` behind the `Synthesizer` protocol. Nothing to shut down:
/// the system synthesizer is not a process of ours.
final class AppleSynthesizer: Synthesizer {
    func generate(text: String, voice: String?) async throws -> URL {
        try await appleGenerateWav(text: text, voiceID: voice)
    }

    func shutdown() {}
}

/// `TTSWorker.generate(text:voice:)` and `shutdown()` already have the
/// protocol's exact shape.
extension TTSWorker: Synthesizer {}

/// The push-to-talk gate is what the tap reads (ChatEngineAPI.md 8b).
extension GateFlag: MicGateReading {}

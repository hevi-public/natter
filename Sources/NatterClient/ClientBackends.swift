import Foundation
import NatterAudio
import NatterSpeech
import NatterSupport

// MARK: - the client's replaceable edges (plan §3 PR 0.6, moved here in PR 8.1)

/// Factories for the three things a `VoiceClient` needs a device or a model for —
/// the audio graph, the recognizer and the synthesizer — plus the two startup
/// prerequisites that only exist for a live machine (the microphone TCC prompt and
/// the local-voice venv).
///
/// `.live` is today's construction, byte-for-byte in what it logs; `.headless` runs
/// the whole pipeline on a Mac with no microphone and no speakers
/// (`natter chat --headless`).
///
/// It was `PipelineBackends` in the legacy target until PR 8.1, which split the one
/// struct along the seam §1.2 draws: these three are client-side factories and
/// belong beside the client, while the AGENT factory is a server concern and stays
/// in `NatterComposition.PipelineBackends` (a client module may not import
/// NatterAgent). Each factory takes the per-device config rather than the whole
/// `ChatConfig` for the same reason — that type is the composition's.
///
/// Public, unlike the struct this was split out of: the reason those stored
/// properties were internal — "an injectable harness is not something an app-level
/// caller should be able to swap" — is about the AGENT factory, which is not here
/// any more. Swapping the microphone for a fake is what `.headless` already is.
public struct ClientBackends: Sendable {
    /// Runs before the recognizer is built. Live: `ensureMicrophoneAuthorization`.
    public var microphoneAuthorization: @Sendable () async throws -> Void
    /// Whether `ensureLocalVoicesInstalled` runs (it still skips itself for
    /// the `apple` engine). False for headless: the synthesizer is a fake.
    public var provisionsLocalVoices: Bool
    /// Whether this session's speech timing belongs in the speech-timing
    /// history (natter#191). False for headless: its synthesizer invents a
    /// latency (0.3 s a word) and its player makes no sound, so its numbers
    /// would skew the real averages the history exists to collect. False
    /// unless a caller opts in, so no test fake writes to it by accident.
    public var recordsSpeechTiming: Bool
    /// Built prepared: a long await the host re-checks its generation after.
    public var speechSource: @Sendable (ClientAudioConfig) async throws -> any SpeechSource
    public var audio: @Sendable () throws -> any AudioBackend
    public var synthesizer: @Sendable (ClientAudioConfig) throws -> any Synthesizer

    public init(
        microphoneAuthorization: @escaping @Sendable () async throws -> Void,
        provisionsLocalVoices: Bool,
        speechSource: @escaping @Sendable (ClientAudioConfig) async throws -> any SpeechSource,
        audio: @escaping @Sendable () throws -> any AudioBackend,
        synthesizer: @escaping @Sendable (ClientAudioConfig) throws -> any Synthesizer,
        recordsSpeechTiming: Bool = false
    ) {
        self.microphoneAuthorization = microphoneAuthorization
        self.provisionsLocalVoices = provisionsLocalVoices
        self.recordsSpeechTiming = recordsSpeechTiming
        self.speechSource = speechSource
        self.audio = audio
        self.synthesizer = synthesizer
    }

    /// Today's construction, unchanged: the `ttsEngine == .apple` choice between
    /// `AppleSynthesizer` and a persistent `TTSWorker`, and the `SpeechAnalyzer`
    /// pair for `config.localeID`.
    public static let live = ClientBackends(
        microphoneAuthorization: { try await ensureMicrophoneAuthorization() },
        provisionsLocalVoices: true,
        speechSource: { config in
            try await SpeechAnalyzerSource(localeID: config.localeID)
        },
        audio: { try AVAudioBackend() },
        synthesizer: { config in
            // Persistent TTS process: model loads once (overlapping chat startup),
            // then each sentence costs only generation time instead of a full
            // process spawn + model load.
            if config.ttsEngine == .apple {
                return AppleSynthesizer()
            }
            return try TTSWorker(engine: config.ttsEngine)
        },
        recordsSpeechTiming: true
    )

    /// No microphone, no speakers, no local voices.
    /// What `scripts/verify-typed.sh --headless` runs, beside the real `claude`.
    public static let headless = ClientBackends(
        microphoneAuthorization: {},
        provisionsLocalVoices: false,
        speechSource: { _ in NullSpeechSource() },
        audio: { NullAudioBackend() },
        synthesizer: { _ in NullSynthesizer() }
    )
}

// `extension GateFlag: MicGateReading` lives in NatterAudio (PR 6.2): the gate is
// `NatterSupport`'s and the protocol is NatterAudio's, so the module that declares
// the protocol is where the conformance belongs.

import AVFoundation
import Foundation
import NatterSupport
import Speech

// Moved from SpeechChatCore/STT.swift in PR 4.1 (plan §3 Phase 4), verbatim:
// the SpeechAnalyzer/SpeechTranscriber setup and the mic TCC prompt. `CLIError`
// was the SpeechChatCore re-export of `NatterSupport.CLIError`; now the real
// thing, via `import NatterSupport` above.

// MARK: - authorization

public func ensureMicrophoneAuthorization() async throws {
    let granted = await AVCaptureDevice.requestAccess(for: .audio)
    guard granted else {
        throw CLIError("microphone access denied — check System Settings > Privacy & Security > Microphone")
    }
}

// MARK: - SpeechAnalyzer / SpeechTranscriber (macOS 26+)

/// Makes sure the on-device model for the locale is installed, downloading it if needed.
public func makeTranscriber(localeID: String?, volatileResults: Bool) async throws -> SpeechTranscriber {
    let locale = localeID.map(Locale.init(identifier:)) ?? Locale.current

    let supported = await SpeechTranscriber.supportedLocales
    guard supported.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) else {
        let list = supported.map { $0.identifier(.bcp47) }.sorted().joined(separator: ", ")
        throw CLIError("locale \(locale.identifier) not supported by SpeechTranscriber. Supported: \(list)")
    }

    // .fastResults: Apple-recommended for live conversation (developer
    // forum thread 794720, Apple engineer response) — prioritizes result
    // delivery latency over maximum accuracy polish.
    let transcriber = SpeechTranscriber(
        locale: locale,
        transcriptionOptions: [],
        reportingOptions: volatileResults ? [.volatileResults, .fastResults] : [.fastResults],
        attributeOptions: []
    )

    let installed = await SpeechTranscriber.installedLocales
    if !installed.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) {
        // Left as `print`, not a trace event (PR 4.1, plan §3 Phase 4): this
        // func is called both from `speechtest transcribe`/`listen` (a plain
        // CLI with no recorder at all) and from `SpeechAnalyzerSource.init`
        // (which has no recorder handle to give it — the engine's
        // `FlightRecorder` is ChatEngine's, not NatterSpeech's, and this
        // module has no recorder-shaped seam of its own yet). Piping progress
        // through a callback the caller doesn't have would mean inventing
        // one; out of scope for a mechanical move.
        print("[modern] downloading speech model for \(locale.identifier(.bcp47))…")
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        print("[modern] model installed")
    }
    return transcriber
}

// MARK: - SpeechSource conformer (moved from PipelineBackends.swift in PR 4.1)

/// The live `SpeechSource`: `makeTranscriber` + `SpeechAnalyzer` +
/// `bestAvailableAudioFormat`, moved from `ChatEngine.startPipeline`
/// (ChatEngine.swift:1123–1136, 1174–1176, 1194, 1287–1299 at 6936d0b). The
/// async initialiser does the preparation so every stored property is a
/// `let`; the engine re-checks its generation once, after construction,
/// where it used to re-check between each of these awaits (the skipped
/// intermediate checks guarded only local allocations, never engine state).
public final class SpeechAnalyzerSource: SpeechSource {
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    public let analyzerFormat: AVAudioFormat
    private let inputSequence: AsyncStream<AnalyzerInput>
    private let inputBuilder: AsyncStream<AnalyzerInput>.Continuation

    public init(localeID: String?) async throws {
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

    public func preheat() async throws {
        try await analyzer.prepareToAnalyze(in: analyzerFormat)
    }

    public func start() async throws {
        try await analyzer.start(inputSequence: inputSequence)
    }

    public func feed(_ buffer: AVAudioPCMBuffer) {
        inputBuilder.yield(AnalyzerInput(buffer: buffer))
    }

    public var results: any AsyncSequence<SpeechResult, any Error> {
        transcriber.results.map { result in
            (text: String(result.text.characters).trimmingCharacters(in: .whitespaces), isFinal: result.isFinal)
        }
    }

    public func stop() {
        inputBuilder.finish()
    }
}

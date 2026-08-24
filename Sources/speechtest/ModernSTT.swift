import AVFoundation
import Foundation
import Speech

// MARK: - SpeechAnalyzer / SpeechTranscriber (macOS 26+)

/// Makes sure the on-device model for the locale is installed, downloading it if needed.
private func makeTranscriber(localeID: String?, volatileResults: Bool) async throws -> SpeechTranscriber {
    let locale = localeID.map(Locale.init(identifier:)) ?? Locale.current

    let supported = await SpeechTranscriber.supportedLocales
    guard supported.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) else {
        let list = supported.map { $0.identifier(.bcp47) }.sorted().joined(separator: ", ")
        throw CLIError("locale \(locale.identifier) not supported by SpeechTranscriber. Supported: \(list)")
    }

    let transcriber = SpeechTranscriber(
        locale: locale,
        transcriptionOptions: [],
        reportingOptions: volatileResults ? [.volatileResults] : [],
        attributeOptions: []
    )

    let installed = await SpeechTranscriber.installedLocales
    if !installed.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) {
        print("[modern] downloading speech model for \(locale.identifier(.bcp47))…")
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        print("[modern] model installed")
    }
    return transcriber
}

// MARK: - file transcription

func modernTranscribeFile(url: URL, localeID: String?) async throws {
    let transcriber = try await makeTranscriber(localeID: localeID, volatileResults: false)
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    let file = try AVAudioFile(forReading: url)

    let collector = Task {
        var lines: [String] = []
        for try await result in transcriber.results {
            lines.append(String(result.text.characters))
        }
        return lines
    }

    if let lastSample = try await analyzer.analyzeSequence(from: file) {
        try await analyzer.finalizeAndFinish(through: lastSample)
    } else {
        await analyzer.cancelAndFinishNow()
    }

    let lines = try await collector.value
    print(lines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines))
}

// MARK: - live microphone

func modernListen(localeID: String?) async throws {
    try await ensureMicrophoneAuthorization()

    let transcriber = try await makeTranscriber(localeID: localeID, volatileResults: true)
    let analyzer = SpeechAnalyzer(modules: [transcriber])

    guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
        throw CLIError("no compatible audio format for SpeechTranscriber")
    }

    let (inputSequence, inputBuilder) = AsyncStream<AnalyzerInput>.makeStream()

    let engine = AVAudioEngine()
    let input = engine.inputNode
    let micFormat = input.outputFormat(forBus: 0)
    guard let converter = AVAudioConverter(from: micFormat, to: analyzerFormat) else {
        throw CLIError("cannot convert \(micFormat) to \(analyzerFormat)")
    }

    input.installTap(onBus: 0, bufferSize: 4096, format: micFormat) { buffer, _ in
        let ratio = analyzerFormat.sampleRate / micFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let converted = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: capacity) else { return }
        var fed = false
        var convError: NSError?
        converter.convert(to: converted, error: &convError) { _, outStatus in
            if fed {
                outStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return buffer
        }
        if convError == nil, converted.frameLength > 0 {
            inputBuilder.yield(AnalyzerInput(buffer: converted))
        }
    }

    engine.prepare()
    try engine.start()
    try await analyzer.start(inputSequence: inputSequence)

    print("[modern] listening (SpeechAnalyzer, on-device) — press Return to stop")

    let stopTask = Task.detached {
        _ = readLine()
        input.removeTap(onBus: 0)
        engine.stop()
        inputBuilder.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
    }

    // Finalized segments are printed once, permanently; only the in-progress
    // (volatile) text is rewritten in place on the current line.
    var finalPieces: [String] = []
    for try await result in transcriber.results {
        let text = String(result.text.characters).trimmingCharacters(in: .whitespaces)
        if result.isFinal {
            if !text.isEmpty {
                finalPieces.append(text)
                printFinalSegment(text)
            }
        } else {
            printPartial(text)
        }
    }
    stopTask.cancel()
    print("\r\u{1B}[2K\nfull transcript: \(finalPieces.joined(separator: " "))")
}

import AVFoundation
import Foundation
import Speech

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
        print("[modern] downloading speech model for \(locale.identifier(.bcp47))…")
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        print("[modern] model installed")
    }
    return transcriber
}

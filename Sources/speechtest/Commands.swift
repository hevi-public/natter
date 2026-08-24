import Foundation
import SpeechChatCore

func runTranscribe(_ args: [String]) async throws {
    let opts = Options(args)
    guard let path = opts.positional.first else {
        throw CLIError("transcribe: missing audio file argument")
    }
    let url = URL(fileURLWithPath: path)
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw CLIError("transcribe: no such file: \(url.path)")
    }
    let locale = opts.named["locale"]
    switch opts.named["api"] ?? "modern" {
    case "classic":
        try await classicTranscribeFile(url: url, localeID: locale)
    case "modern":
        try await modernTranscribeFile(url: url, localeID: locale)
    case let other:
        throw CLIError("transcribe: unknown --api '\(other)' (use classic or modern)")
    }
}

func runListen(_ args: [String]) async throws {
    let opts = Options(args)
    let locale = opts.named["locale"]
    switch opts.named["api"] ?? "modern" {
    case "classic":
        try await classicListen(localeID: locale)
    case "modern":
        try await modernListen(localeID: locale)
    case let other:
        throw CLIError("listen: unknown --api '\(other)' (use classic or modern)")
    }
}

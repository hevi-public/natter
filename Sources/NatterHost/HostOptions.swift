import NatterComposition
import NatterProtocol
import NatterSpeech
import NatterSupport

/// The engine's configuration, from flags. The same spellings and validation
/// as `natter chat` (`Sources/natter/Chat.swift`), for the subset a frontend
/// sets; everything else keeps `ChatConfig`'s defaults.
struct HostOptions {
    static let usage = """
        usage: NatterHost [--workspace <dir>] [--model <alias>] [--resume <session-id>]
                          [--mic open|ptt|toggle] [--barge-in full|speech|off]
                          [--engine kokoro|qwen|apple] [--voice <name>]
                          [--capability read-only|edit|full] [--cues on|off] [--headless]
        """

    var config = ChatConfig()
    /// Null audio, recognizer and synthesizer beside the real `claude` — what
    /// `scripts/verify-host.sh` runs, on a Mac with no audio.
    var headless = false

    init(_ arguments: [String]) throws {
        var remaining = arguments[...]
        while let flag = remaining.popFirst() {
            if flag == "--headless" {
                headless = true
                continue
            }
            guard let value = remaining.popFirst() else {
                throw CLIError("\(flag) needs a value")
            }
            try apply(flag, value)
        }
    }

    private mutating func apply(_ flag: String, _ value: String) throws {
        switch flag {
        case "--workspace": config.workspaceDirectory = value
        case "--model": config.model = value
        case "--resume": config.resumeSessionID = value
        case "--voice": config.ttsVoice = value
        case "--mic": config.micMode = try Self.parse(MicMode.self, value, flag)
        case "--barge-in": config.bargeIn = try Self.parse(BargeInMode.self, value, flag)
        case "--engine": config.ttsEngine = try Self.parse(TTSEngine.self, value, flag)
        case "--capability": config.capability = try Self.parse(CapabilityLevel.self, value, flag)
        case "--cues": config.auditoryCues = value != "off"
        default: throw CLIError("unknown flag \(flag)")
        }
    }

    private static func parse<T: RawRepresentable & CaseIterable>(
        _ type: T.Type, _ value: String, _ flag: String
    ) throws -> T where T.RawValue == String {
        guard let parsed = T(rawValue: value) else {
            let known = T.allCases.map(\.rawValue).joined(separator: " | ")
            throw CLIError("unknown \(flag) '\(value)' (\(known))")
        }
        return parsed
    }
}

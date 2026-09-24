import NatterComposition
import NatterProtocol
import NatterSpeech
import NatterSupport

/// Flags, with `natter chat`'s spellings and validation, in the two halves
/// ADR 0011 splits a config into.
///
/// - The conversation half (`--workspace`, `--model`, `--capability`) is the
///   base new conversations start from; an existing conversation keeps its own.
/// - The device half (`--mic`, `--barge-in`, `--engine`, `--voice`, `--cues`)
///   is applied to the host's preferences at startup, as the settings sheet
///   would, so it holds for every conversation. A flag not given leaves the
///   stored preference alone.
///
/// There is no `--resume`: each conversation carries its own session id.
struct HostOptions {
    static let usage = """
        usage: NatterHost [--workspace <dir>] [--model <alias>] [--capability read-only|edit|full]
                          [--mic open|ptt|toggle] [--barge-in full|speech|off]
                          [--engine kokoro|qwen|apple] [--voice <name>] [--cues on|off] [--headless]
        """

    /// The base config new conversations start from.
    var base = ChatConfig()
    /// Device settings given on the command line; nil = keep the stored one.
    var micMode: MicMode?
    var bargeIn: BargeInMode?
    var ttsEngine: TTSEngine?
    var ttsVoice: String?
    var auditoryCues: Bool?
    /// Null audio, recognizer and synthesizer beside the real `claude` — what
    /// `scripts/verify-host.sh` runs, on a Mac with no audio.
    var headless = false

    var setsDeviceSettings: Bool {
        micMode != nil || bargeIn != nil || ttsEngine != nil || ttsVoice != nil || auditoryCues != nil
    }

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

    /// `config` with the device flags that were given written over it.
    func applyingDeviceSettings(to config: ChatConfig) -> ChatConfig {
        var config = config
        if let micMode { config.micMode = micMode }
        if let bargeIn { config.bargeIn = bargeIn }
        if let ttsEngine { config.ttsEngine = ttsEngine }
        if let ttsVoice { config.ttsVoice = ttsVoice }
        if let auditoryCues { config.auditoryCues = auditoryCues }
        return config
    }

    private mutating func apply(_ flag: String, _ value: String) throws {
        switch flag {
        case "--workspace": base.workspaceDirectory = value
        case "--model": base.model = value
        case "--capability": base.capability = try Self.parse(CapabilityLevel.self, value, flag)
        case "--mic": micMode = try Self.parse(MicMode.self, value, flag)
        case "--barge-in": bargeIn = try Self.parse(BargeInMode.self, value, flag)
        case "--engine": ttsEngine = try Self.parse(TTSEngine.self, value, flag)
        case "--voice": ttsVoice = value
        case "--cues": auditoryCues = value != "off"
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

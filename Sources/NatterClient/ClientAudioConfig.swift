import Foundation
import NatterProtocol
import NatterSpeech

/// The per-device half of what `ChatConfig` held in one struct until PR 7.4b
/// (ADR 0011, plan §1.4 and §5): everything about the machine holding the
/// microphone and the speakers. Which voice, which engine, how long a pause ends
/// an utterance, whether the mic may interrupt — none of it is meaningful on
/// another device, and none of it crosses the wire (ADR 0001: audio facts are
/// deliberately not on the protocol).
///
/// Persisted as a field of `AppPreferences` from PR 7.4b on, not with the
/// conversation. A phone subscribing to a conversation would otherwise receive,
/// and be expected to honour, this Mac's echo-cancellation and mic-mode choices.
///
/// `Codable` here rather than in a persistence layer because the tolerant decode
/// belongs with the types: `ttsEngine`, `micMode` and `bargeIn` are enums in
/// memory and raw strings on disk, and a value this build does not recognise —
/// a future engine name, a hand edit — must cost that one field and never the
/// file. `preferences.json` also carries `defaultModel`, so "the whole file
/// failed to decode" is a setting the user loses for an unrelated reason.
///
/// This is also `VoiceClient.Config` (a typealias, below): PR 6.2 introduced that
/// as "the subset of §1.4's `ClientAudioConfig` the moved code reads, 7.4 still
/// owns the persisted split". 7.4b is that PR, so the subset and the type are one
/// thing again, with `localeID` — which the client does not read yet, because STT
/// locale selection is still the host's — rejoining it.
public struct ClientAudioConfig: Sendable, Equatable {
    /// Which synthesis backend speaks.
    public var ttsEngine: TTSEngine
    /// Engine-specific voice name; nil = that engine's default.
    public var ttsVoice: String?
    /// STT locale; nil = the device's current one.
    public var localeID: String?
    /// Open mic / push-to-talk / toggle.
    public var micMode: MicMode
    /// Silence that ends an utterance.
    public var pauseSeconds: Double
    /// Continuation window after a send.
    public var newThoughtSeconds: Double
    /// Voice processing on the input node.
    public var echoCancellation: Bool
    /// May the MIC interrupt the assistant, and how.
    public var bargeIn: BargeInMode
    /// Soft sounds for the conversation states.
    public var auditoryCues: Bool

    public init(
        ttsEngine: TTSEngine = .kokoro,
        ttsVoice: String? = nil,
        localeID: String? = nil,
        micMode: MicMode = .open,
        pauseSeconds: Double = 1.4,
        newThoughtSeconds: Double = 4.0,
        echoCancellation: Bool = true,
        bargeIn: BargeInMode = .full,
        auditoryCues: Bool = true
    ) {
        self.ttsEngine = ttsEngine
        self.ttsVoice = ttsVoice
        self.localeID = localeID
        self.micMode = micMode
        self.pauseSeconds = pauseSeconds
        self.newThoughtSeconds = newThoughtSeconds
        self.echoCancellation = echoCancellation
        self.bargeIn = bargeIn
        self.auditoryCues = auditoryCues
    }

    // MARK: - the on-disk fallback table

    // One table, two callers: this type's own `init(from:)` (preferences.json)
    // and the app's read of a pre-ADR-0011 per-conversation record, which carries
    // the same raw strings. Before PR 7.4b the rules lived only in
    // `ConversationConfigSnapshot.makeConfig()`, so a second reader of the same
    // keys would have had to restate them.

    /// An unrecognised stored engine name falls back to the default WITH a notice:
    /// silently swapping the user's chosen voice engine out from under them is
    /// more surprising than the other fallbacks, which land on a default the user
    /// never explicitly chose.
    public static func engine(fromRaw raw: String?) -> TTSEngine {
        guard let raw else { return .kokoro }
        if let parsed = TTSEngine(rawValue: raw) { return parsed }
        print("ClientAudioConfig: unknown ttsEngine '\(raw)', using \(TTSEngine.kokoro.rawValue)")
        return .kokoro
    }

    /// An unrecognised mic mode reads as open mic — the default, and the mode
    /// that needs no gesture the user might not know about.
    public static func micMode(fromRaw raw: String?) -> MicMode {
        raw.flatMap(MicMode.init(rawValue:)) ?? .open
    }

    /// A stored mode always wins over `energyBargeIn`, the pre-enum "fast VAD"
    /// sub-switch. "No fast VAD" is exactly what `.speechOnly` means now, and its
    /// absence is the default — so a chat saved with the old flag set to false
    /// must not come back fully interruptible. Decode-only: nothing writes
    /// `energyBargeIn` any more.
    public static func bargeIn(fromRaw raw: String?, legacyEnergyBargeIn: Bool?) -> BargeInMode {
        raw.flatMap(BargeInMode.init(rawValue:))
            ?? ((legacyEnergyBargeIn ?? true) ? .full : .speechOnly)
    }
}

// MARK: - Codable

extension ClientAudioConfig: Codable {
    /// Deliberately the SAME key spellings the per-conversation `configSnapshot`
    /// used before PR 7.4b, `energyBargeIn` included. Two reasons: the first-run
    /// seed reads an old record through exactly these names, and ADR 0011 is
    /// `proposed` — a veto has to be a small revert, which it is not if the keys
    /// were also renamed on the way.
    private enum CodingKeys: String, CodingKey {
        case ttsEngine, ttsVoice, localeID, micMode, pauseSeconds, newThoughtSeconds
        case echoCancellation, bargeIn, auditoryCues
        /// Decode-only. See `bargeIn(fromRaw:legacyEnergyBargeIn:)`.
        case energyBargeIn
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ClientAudioConfig()
        self.init(
            ttsEngine: Self.engine(
                fromRaw: try container.decodeIfPresent(String.self, forKey: .ttsEngine)),
            ttsVoice: try container.decodeIfPresent(String.self, forKey: .ttsVoice),
            localeID: try container.decodeIfPresent(String.self, forKey: .localeID),
            micMode: Self.micMode(
                fromRaw: try container.decodeIfPresent(String.self, forKey: .micMode)),
            pauseSeconds: try container.decodeIfPresent(Double.self, forKey: .pauseSeconds)
                ?? defaults.pauseSeconds,
            newThoughtSeconds: try container.decodeIfPresent(
                Double.self, forKey: .newThoughtSeconds) ?? defaults.newThoughtSeconds,
            echoCancellation: try container.decodeIfPresent(
                Bool.self, forKey: .echoCancellation) ?? defaults.echoCancellation,
            bargeIn: Self.bargeIn(
                fromRaw: try container.decodeIfPresent(String.self, forKey: .bargeIn),
                legacyEnergyBargeIn: try container.decodeIfPresent(
                    Bool.self, forKey: .energyBargeIn)),
            auditoryCues: try container.decodeIfPresent(Bool.self, forKey: .auditoryCues)
                ?? defaults.auditoryCues)
    }

    /// Writes the raw strings the enums decode from, and never `energyBargeIn`.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ttsEngine.rawValue, forKey: .ttsEngine)
        try container.encodeIfPresent(ttsVoice, forKey: .ttsVoice)
        try container.encodeIfPresent(localeID, forKey: .localeID)
        try container.encode(micMode.rawValue, forKey: .micMode)
        try container.encode(pauseSeconds, forKey: .pauseSeconds)
        try container.encode(newThoughtSeconds, forKey: .newThoughtSeconds)
        try container.encode(echoCancellation, forKey: .echoCancellation)
        try container.encode(bargeIn.rawValue, forKey: .bargeIn)
        try container.encode(auditoryCues, forKey: .auditoryCues)
    }
}

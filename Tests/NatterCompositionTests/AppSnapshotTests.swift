import Foundation
import NatterPersistence
import NatterSpeech
import Testing
@testable import NatterApp
import NatterApprovals
import NatterClient
@testable import NatterComposition
import NatterProtocol

/// Pins the app-side pure functions that touch persisted data: `ModelCatalog`,
/// and the mapping between a persisted `ConversationConfigRecord` and a
/// `ChatConfig`.
///
/// The record itself — its key layout, its tolerance, the byte-stable re-encode
/// of a real `conversations.json` — moved to `NatterPersistenceTests` with the
/// type in PR 7.4b. What is left here is what needs app types to state: the
/// `ChatConfig` composition, the `TTSEngine` and `ModelCatalog` fallbacks, and the
/// first-run seed of `AppPreferences` from a pre-ADR-0011 record.
struct ModelCatalogTests {
    @Test("exact ids fold onto their tier alias, aliases pass through, unknowns are nil", arguments: [
        ("claude-opus-5", "opus"),
        ("claude-sonnet-4-5-20250929", "sonnet"),
        ("claude-haiku-3", "haiku"),
        ("opus", "opus"),
        ("fable", "fable"),
        ("claude-3-opus", nil),   // tier is not the second component
        ("gpt-5", nil),
        ("", nil),
    ])
    func normalized(input: String, expected: String?) {
        #expect(ModelCatalog.normalized(input) == expected)
    }

    @Test("nil stays nil — follow the default")
    func nilStaysNil() {
        #expect(ModelCatalog.normalized(nil) == nil)
    }
}

/// The two halves of `ChatConfig` and the persisted record between them
/// (ADR 0011, PR 7.4b). Replaces `ConversationConfigSnapshotTests`: the snapshot
/// was a hand-copied mirror of `ChatConfig`, so its tests were about the copying.
/// There is no copying now, so these are about the SPLIT — which field lands in
/// which half, which half is persisted where, and what an old record still means.
struct ConfigSplitTests {
    /// Every field set to a non-default value, so a field that landed in the
    /// wrong half, or stopped being forwarded, shows.
    static func fullyNonDefaultConfig() -> ChatConfig {
        var cfg = ChatConfig()
        cfg.ttsEngine = .apple
        cfg.ttsVoice = "Samantha"
        cfg.localeID = "en-GB"
        cfg.micMode = .toggle
        cfg.pauseSeconds = 2.5
        cfg.newThoughtSeconds = 6.0
        cfg.echoCancellation = false
        cfg.bargeIn = .off
        cfg.auditoryCues = false
        cfg.model = "haiku"
        cfg.workspaceDirectory = "/nowhere/workspace"
        cfg.capability = .fullAgent
        cfg.privateFolders = ["/nowhere/private"]
        // Seed-only, persisted at neither level; set so the exclusion shows.
        cfg.resumeSessionID = "session-123"
        cfg.alwaysAllowedTools = ["Bash"]
        return cfg
    }

    /// The flat accessors are computed forwards onto one half or the other. A
    /// forwarder wired to the wrong field would read back correctly on its own, so
    /// the assertion has to be on the HALF, not on the round trip.
    @Test("every flat accessor writes through to the half that owns the field")
    func flatAccessorsForwardToTheRightHalf() {
        let cfg = Self.fullyNonDefaultConfig()
        #expect(cfg.audio == ClientAudioConfig(
            ttsEngine: .apple, ttsVoice: "Samantha", localeID: "en-GB", micMode: .toggle,
            pauseSeconds: 2.5, newThoughtSeconds: 6.0, echoCancellation: false,
            bargeIn: .off, auditoryCues: false))
        #expect(cfg.conversation == ConversationConfig(
            model: "haiku", capability: .fullAgent, workspaceDirectory: "/nowhere/workspace",
            privateFolders: ["/nowhere/private"]))
        // And reading back through the flat surface agrees with the halves.
        #expect(cfg.ttsEngine == cfg.audio.ttsEngine)
        #expect(cfg.micMode == cfg.audio.micMode)
        #expect(cfg.bargeIn == cfg.audio.bargeIn)
        #expect(cfg.model == cfg.conversation.model)
        #expect(cfg.capability == cfg.conversation.capability)
        #expect(cfg.privateFolders == cfg.conversation.privateFolders)
        #expect(cfg.promptOverrides == nil)
    }

    /// Drift guard, in the shape PR 7.4b gives it: `Mirror(ChatConfig())`'s labels
    /// are the two halves plus the seed-only fields, and each half's labels are
    /// named explicitly. A field added to either half fails the second or third
    /// expectation until someone decides which half it belongs to — which is now
    /// the same decision as "is it persisted with the conversation or with the
    /// device", because the halves ARE the persisted shapes.
    ///
    /// Before 7.4b this guard asked "is every `ChatConfig` field copied into the
    /// snapshot or explicitly excluded". That question has no answer to get wrong
    /// any more; this one does.
    @Test("every ChatConfig field belongs to one of the two halves or is seed-only")
    func noFieldEscapesTheSplit() {
        func labels(_ value: Any) -> Set<String> {
            Set(Mirror(reflecting: value).children.compactMap(\.label))
        }
        let conversation = labels(ConversationConfig())
        let audio = labels(ClientAudioConfig())
        // displayOptions/displayMCPConfigPath (ADR 0018, natter#202 phase
        // B) are seed-only for the same reason the other two are: they name
        // a filesystem location and a binary on THIS machine, never
        // persisted, never sent on the wire (see their doc comments on
        // `ChatConfig`).
        let seed: Set<String> = [
            "resumeSessionID", "alwaysAllowedTools", "displayOptions", "displayMCPConfigPath",
        ]

        #expect(labels(ChatConfig()) == Set(["conversation", "audio"]).union(seed))
        #expect(conversation == [
            "model", "capability", "workspaceDirectory", "privateFolders", "promptOverrides",
            // ADR 0023 (2026-12-02): which agent runs the conversation.
            "harness",
        ])
        #expect(audio == [
            "ttsEngine", "ttsVoice", "localeID", "micMode", "pauseSeconds",
            "newThoughtSeconds", "echoCancellation", "bargeIn", "auditoryCues",
        ])
        #expect(conversation.isDisjoint(with: audio))
        #expect(seed.isDisjoint(with: conversation.union(audio)))
    }

    @Test("a record carries the conversation half only; the audio half comes from the device")
    func recordCarriesTheConversationHalfOnly() {
        let cfg = Self.fullyNonDefaultConfig()
        let record = ConversationConfigSnapshot(cfg)
        let device = ClientAudioConfig(ttsEngine: .kokoro, micMode: .open)
        let back = record.makeConfig(audio: device)
        #expect(back.conversation == cfg.conversation)
        #expect(back.audio == device)
        // Deliberately not carried: the session id belongs to Conversation and
        // always-allow rules to PermissionRuleStore.
        #expect(back.resumeSessionID == nil)
        #expect(back.alwaysAllowedTools.isEmpty)
    }

    /// ChatConfig is Equatable since PR 7.4b, which is what let `AppModel.apply`
    /// stop building two throwaway snapshots to compare them. `sameSettings` is
    /// the narrower question Apply actually asks.
    @Test("sameSettings ignores the seed-only fields and nothing else")
    func sameSettingsScope() {
        let cfg = Self.fullyNonDefaultConfig()
        var otherSeed = cfg
        otherSeed.resumeSessionID = "session-999"
        otherSeed.alwaysAllowedTools = ["Read", "Write"]
        #expect(otherSeed != cfg)
        #expect(otherSeed.sameSettings(as: cfg))

        var otherAudio = cfg
        otherAudio.pauseSeconds += 0.1
        #expect(!otherAudio.sameSettings(as: cfg))

        var otherConversation = cfg
        otherConversation.capability = .readOnly
        #expect(!otherConversation.sameSettings(as: cfg))
    }
}

/// What an existing `conversations.json` still MEANS — the effective config it
/// produces, and the audio settings the first launch after the split seeds
/// `AppPreferences` from. These were `ConversationConfigSnapshotTests`' legacy
/// rows; the fallback table they exercise is `ClientAudioConfig`'s now, called
/// from `ConversationConfigRecord.seedAudioConfig`.
struct LegacyRecordMeaningTests {
    private static let legacyBase = """
        {"ttsEngine":"kokoro","pauseSeconds":1.4,"newThoughtSeconds":4,"echoCancellation":true
        """

    private func decodeLegacy(_ extra: String) throws -> ConversationConfigSnapshot {
        let json = Self.legacyBase + (extra.isEmpty ? "" : "," + extra) + "}"
        return try JSONDecoder().decode(ConversationConfigSnapshot.self, from: Data(json.utf8))
    }

    /// The seed: the audio settings this device adopts on the first launch after
    /// the split, so nothing changes for the user.
    private func seed(_ extra: String) throws -> ClientAudioConfig {
        try #require(try decodeLegacy(extra).seedAudioConfig)
    }

    @Test("a legacy record with energyBargeIn:false and no bargeIn seeds .speechOnly")
    func legacyEnergyBargeInFalse() throws {
        #expect(try seed("\"energyBargeIn\":false").bargeIn == .speechOnly)
    }

    @Test("a legacy record with energyBargeIn:true seeds .full")
    func legacyEnergyBargeInTrue() throws {
        #expect(try seed("\"energyBargeIn\":true").bargeIn == .full)
    }

    @Test("a stored bargeIn mode always wins over the legacy flag")
    func storedModeWins() throws {
        #expect(try seed("\"energyBargeIn\":false,\"bargeIn\":\"off\"").bargeIn == .off)
        #expect(try seed("\"energyBargeIn\":true,\"bargeIn\":\"speech\"").bargeIn == .speechOnly)
    }

    @Test("a record written before the optional fields existed takes the defaults")
    func oldestRecordDefaults() throws {
        let record = try decodeLegacy("")
        let audio = try #require(record.seedAudioConfig)
        #expect(audio.bargeIn == .full)
        #expect(audio.auditoryCues == true)
        #expect(audio.micMode == .open)
        let conversation = record.normalizedConversation
        #expect(conversation.capability == .readOnly)
        #expect(conversation.privateFolders == ChatConfig.defaultPrivateFolders)
        #expect(conversation.model == nil)
        #expect(conversation.workspaceDirectory == nil)
    }

    @Test("a pre-alias exact model id is folded onto its tier on the way out")
    func exactModelIDFolded() throws {
        #expect(try decodeLegacy("\"model\":\"claude-opus-5\"").normalizedConversation.model == "opus")
        #expect(try decodeLegacy("\"model\":\"no-such-model\"").normalizedConversation.model == nil)
        // …and the STORED value is untouched, so a build that understands it still can.
        #expect(try decodeLegacy("\"model\":\"claude-opus-5\"").conversation.model == "claude-opus-5")
    }

    @Test("an unknown stored micMode or bargeIn string falls back rather than failing")
    func unknownRawValuesFallBack() throws {
        let audio = try seed("\"micMode\":\"telepathy\",\"bargeIn\":\"sometimes\"")
        #expect(audio.micMode == .open)
        // Unknown mode string → nil → legacy flag (absent → true) → .full.
        #expect(audio.bargeIn == .full)
    }

    /// PR 4.4 (plan §3 Phase 4): `ttsEngine` on disk is a bare `String` so a
    /// record naming a future engine (or corrupted by hand) still decodes;
    /// the fallback is `.kokoro` with a notice rather than losing the
    /// conversation. The rule is `ClientAudioConfig.engine(fromRaw:)`'s now, and is
    /// shared with `preferences.json`.
    @Test("an unrecognised stored ttsEngine falls back to kokoro rather than failing")
    func unknownTTSEngineFallsBack() throws {
        let json = #"{"ttsEngine":"eleven-labs","pauseSeconds":1.4,"newThoughtSeconds":4,"echoCancellation":true}"#
        let record = try JSONDecoder().decode(ConversationConfigSnapshot.self, from: Data(json.utf8))
        #expect(record.seedAudioConfig?.ttsEngine == .kokoro)
    }

    /// A record written after the split has nothing to seed from — which is how
    /// `AppModel.init` knows to look at the next conversation instead.
    @Test("a record with no audio keys offers no seed")
    func postSplitRecordOffersNoSeed() {
        #expect(ConversationConfigSnapshot(ChatConfig()).seedAudioConfig == nil)
    }

    /// The whole point of the seed: the device ends up running exactly what the
    /// conversation was running before the split.
    @Test("the seed reproduces the audio half the record used to produce")
    func seedReproducesTheOldAudioHalf() throws {
        let original = ConfigSplitTests.fullyNonDefaultConfig()
        // A record as the PRE-split code would have written it: every audio key.
        let record = ConversationConfigSnapshot(
            conversation: original.conversation,
            audio: PersistedAudioKeys(
                ttsEngine: original.ttsEngine.rawValue,
                ttsVoice: original.ttsVoice,
                localeID: original.localeID,
                micMode: original.micMode.rawValue,
                pauseSeconds: original.pauseSeconds,
                newThoughtSeconds: original.newThoughtSeconds,
                echoCancellation: original.echoCancellation,
                bargeIn: original.bargeIn.rawValue,
                auditoryCues: original.auditoryCues))
        #expect(record.seedAudioConfig == original.audio)
    }
}

/// `AppPreferences` is where the per-device half lives from PR 7.4b on (ADR 0011).
/// `audio == nil` is what marks a file written before the split, and is therefore
/// the thing the seed keys off.
struct AppPreferencesAudioTests {
    private func roundTrip(_ prefs: AppPreferences) throws -> AppPreferences {
        let data = try JSONEncoder().encode(prefs)
        return try JSONDecoder().decode(AppPreferences.self, from: data)
    }

    @Test("a preferences file written before the split decodes with audio nil")
    func preSplitFileHasNoAudio() throws {
        let prefs = try JSONDecoder().decode(
            AppPreferences.self, from: Data(#"{"defaultModel":"opus"}"#.utf8))
        #expect(prefs.defaultModel == "opus")
        #expect(prefs.audio == nil)
        // Read through `audioConfig` it is the defaults, never nil.
        #expect(prefs.audioConfig == ClientAudioConfig())
    }

    @Test("the audio half round-trips through preferences.json")
    func audioRoundTrips() throws {
        let audio = ConfigSplitTests.fullyNonDefaultConfig().audio
        let back = try roundTrip(AppPreferences(defaultModel: "fable", audio: audio))
        #expect(back.defaultModel == "fable")
        #expect(back.audio == audio)
    }

    @Test("the audio block uses the same key spellings the old record did")
    func audioKeysMatchTheOldRecord() throws {
        let data = try JSONEncoder().encode(
            AppPreferences(audio: ConfigSplitTests.fullyNonDefaultConfig().audio))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let audio = try #require(root["audio"] as? [String: Any])
        #expect(Set(audio.keys) == [
            "ttsEngine", "ttsVoice", "localeID", "micMode", "pauseSeconds",
            "newThoughtSeconds", "echoCancellation", "bargeIn", "auditoryCues",
        ])
        #expect(audio["ttsEngine"] as? String == "apple")
        #expect(audio["bargeIn"] as? String == "off")
        #expect(audio["micMode"] as? String == "toggle")
    }

    /// Field-by-field tolerance, not value-by-value: a corrupt audio block must
    /// not cost the user their default model, and an unreadable default model must
    /// not cost them their voice. A single `try?` around the whole decode — which
    /// is what `JSONFileStore` would otherwise fall back to — does exactly that.
    @Test("a corrupt audio block costs only the audio settings")
    func corruptAudioBlockKeepsTheDefaultModel() throws {
        let prefs = try JSONDecoder().decode(
            AppPreferences.self,
            from: Data(#"{"defaultModel":"opus","audio":"not an object"}"#.utf8))
        #expect(prefs.defaultModel == "opus")
        #expect(prefs.audio == nil)
    }

    @Test("an unknown ttsEngine in preferences.json costs that field, not the file")
    func unknownEngineInPreferences() throws {
        let json = #"{"defaultModel":"opus","audio":{"ttsEngine":"eleven-labs","micMode":"toggle"}}"#
        let prefs = try JSONDecoder().decode(AppPreferences.self, from: Data(json.utf8))
        #expect(prefs.defaultModel == "opus")
        #expect(prefs.audioConfig.ttsEngine == .kokoro)
        #expect(prefs.audioConfig.micMode == .toggle)
    }
}

/// `AppPreferences.recallIncludesSpoken` (owner, 2026-10-11: "Make it
/// configurable."). On by default, which is how recall behaved before the setting
/// existed, so a file that predates it must decode as on.
struct AppPreferencesRecallTests {
    @Test("a preferences file written before the recall setting decodes with spoken messages included")
    func missingKeyMeansIncluded() throws {
        let prefs = try JSONDecoder().decode(
            AppPreferences.self, from: Data(#"{"defaultModel":"opus"}"#.utf8))
        #expect(prefs.recallIncludesSpoken)
        #expect(AppPreferences().recallIncludesSpoken)
    }

    @Test("turning spoken messages off survives a save and a load")
    @MainActor
    func offRoundTripsThroughTheStore() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-recall-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("preferences.json")
        var prefs = AppPreferences(defaultModel: "haiku")
        prefs.recallIncludesSpoken = false
        PreferencesStore(fileURL: url).save(prefs)
        let back = PreferencesStore(fileURL: url).load()
        #expect(!back.recallIncludesSpoken)
        #expect(back.defaultModel == "haiku")
    }

    @Test("an unreadable recall setting costs that field, not the file")
    func corruptValueCostsOnlyThatField() throws {
        let prefs = try JSONDecoder().decode(
            AppPreferences.self,
            from: Data(#"{"defaultModel":"opus","recallIncludesSpoken":"no"}"#.utf8))
        #expect(prefs.defaultModel == "opus")
        #expect(prefs.recallIncludesSpoken)
    }
}

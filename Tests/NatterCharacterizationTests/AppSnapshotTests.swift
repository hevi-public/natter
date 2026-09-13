import Foundation
import NatterSpeech
import Testing
@testable import SpeechChatApp
@testable import SpeechChatCore

/// Pins the two app-side pure functions that touch persisted data:
/// `ModelCatalog.normalized` and `ConversationConfigSnapshot`.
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

struct ConversationConfigSnapshotTests {
    /// Every covered field set to a non-default value, so a dropped
    /// assignment in either direction shows.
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
        cfg.model = "haiku"
        cfg.auditoryCues = false
        cfg.workspaceDirectory = "/nowhere/workspace"
        cfg.capability = .fullAgent
        cfg.privateFolders = ["/nowhere/private"]
        // Excluded from the snapshot on purpose; set so the exclusion shows.
        cfg.resumeSessionID = "session-123"
        cfg.alwaysAllowedTools = ["Bash"]
        return cfg
    }

    @Test("snapshot → makeConfig round-trips every covered field")
    func roundTrip() {
        let cfg = Self.fullyNonDefaultConfig()
        let back = ConversationConfigSnapshot(cfg).makeConfig()
        #expect(back.ttsEngine == cfg.ttsEngine)
        #expect(back.ttsVoice == cfg.ttsVoice)
        #expect(back.localeID == cfg.localeID)
        #expect(back.micMode == cfg.micMode)
        #expect(back.pauseSeconds == cfg.pauseSeconds)
        #expect(back.newThoughtSeconds == cfg.newThoughtSeconds)
        #expect(back.echoCancellation == cfg.echoCancellation)
        #expect(back.bargeIn == cfg.bargeIn)
        #expect(back.model == cfg.model)
        #expect(back.auditoryCues == cfg.auditoryCues)
        #expect(back.workspaceDirectory == cfg.workspaceDirectory)
        #expect(back.capability == cfg.capability)
        #expect(back.privateFolders == cfg.privateFolders)
        // Deliberately not carried: the session id belongs to Conversation
        // and always-allow rules to ToolPermissionStore.
        #expect(back.resumeSessionID == nil)
        #expect(back.alwaysAllowedTools.isEmpty)
    }

    @Test("snapshot survives a JSON round trip unchanged")
    func codableRoundTrip() throws {
        let snapshot = ConversationConfigSnapshot(Self.fullyNonDefaultConfig())
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(ConversationConfigSnapshot.self, from: data)
        #expect(decoded == snapshot)
        // The legacy key is never written any more.
        let keys = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        #expect(!keys.contains("energyBargeIn"))
    }

    private static let legacyBase = """
        {"ttsEngine":"kokoro","pauseSeconds":1.4,"newThoughtSeconds":4,"echoCancellation":true
        """

    private func decodeLegacy(_ extra: String) throws -> ConversationConfigSnapshot {
        let json = Self.legacyBase + (extra.isEmpty ? "" : "," + extra) + "}"
        return try JSONDecoder().decode(ConversationConfigSnapshot.self, from: Data(json.utf8))
    }

    @Test("a legacy snapshot with energyBargeIn:false and no bargeIn decodes to .speechOnly")
    func legacyEnergyBargeInFalse() throws {
        #expect(try decodeLegacy("\"energyBargeIn\":false").makeConfig().bargeIn == .speechOnly)
    }

    @Test("a legacy snapshot with energyBargeIn:true decodes to .full")
    func legacyEnergyBargeInTrue() throws {
        #expect(try decodeLegacy("\"energyBargeIn\":true").makeConfig().bargeIn == .full)
    }

    @Test("a stored bargeIn mode always wins over the legacy flag")
    func storedModeWins() throws {
        #expect(try decodeLegacy("\"energyBargeIn\":false,\"bargeIn\":\"off\"").makeConfig().bargeIn == .off)
        #expect(try decodeLegacy("\"energyBargeIn\":true,\"bargeIn\":\"speech\"").makeConfig().bargeIn == .speechOnly)
    }

    @Test("a snapshot written before the optional fields existed takes the defaults")
    func oldestSnapshotDefaults() throws {
        let cfg = try decodeLegacy("").makeConfig()
        #expect(cfg.bargeIn == .full)
        #expect(cfg.capability == .readOnly)
        #expect(cfg.privateFolders == ChatConfig.defaultPrivateFolders)
        #expect(cfg.model == nil)
        #expect(cfg.auditoryCues == true)
        #expect(cfg.micMode == .open)
        #expect(cfg.workspaceDirectory == nil)
    }

    @Test("a pre-alias exact model id is folded onto its tier on the way out")
    func exactModelIDFolded() throws {
        #expect(try decodeLegacy("\"model\":\"claude-opus-5\"").makeConfig().model == "opus")
        #expect(try decodeLegacy("\"model\":\"no-such-model\"").makeConfig().model == nil)
    }

    @Test("an unknown stored micMode or bargeIn string falls back rather than failing")
    func unknownRawValuesFallBack() throws {
        let cfg = try decodeLegacy("\"micMode\":\"telepathy\",\"bargeIn\":\"sometimes\"").makeConfig()
        #expect(cfg.micMode == .open)
        // Unknown mode string → nil → legacy flag (absent → true) → .full.
        #expect(cfg.bargeIn == .full)
    }

    /// PR 4.4 (plan §3 Phase 4): `ttsEngine` on disk stays a bare `String` so
    /// a snapshot naming a future engine (or corrupted by hand) still
    /// decodes; `makeConfig()` falls back to `.kokoro` rather than losing the
    /// conversation. Constructed directly rather than via `decodeLegacy`,
    /// which bakes `"ttsEngine":"kokoro"` into its base JSON.
    @Test("an unrecognised stored ttsEngine falls back to kokoro rather than failing")
    func unknownTTSEngineFallsBack() throws {
        let json = #"{"ttsEngine":"eleven-labs","pauseSeconds":1.4,"newThoughtSeconds":4,"echoCancellation":true}"#
        let snapshot = try JSONDecoder().decode(ConversationConfigSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.makeConfig().ttsEngine == .kokoro)
    }

    /// Drift guard: a field added to ChatConfig must be either carried by the
    /// snapshot or explicitly excluded here. `Mirror` sees every stored
    /// property, so a new one fails this test until someone decides.
    @Test("every ChatConfig field is either covered by the snapshot or explicitly excluded")
    func snapshotCoversChatConfig() {
        let covered: Set<String> = [
            "ttsEngine", "ttsVoice", "localeID", "micMode", "pauseSeconds", "newThoughtSeconds",
            "echoCancellation", "bargeIn", "model", "auditoryCues", "workspaceDirectory",
            "capability", "privateFolders",
        ]
        let excluded: Set<String> = ["resumeSessionID", "alwaysAllowedTools"]
        let actual = Set(Mirror(reflecting: ChatConfig()).children.compactMap(\.label))
        #expect(actual == covered.union(excluded))
        #expect(covered.isDisjoint(with: excluded))
    }
}

/// `Conversation` (this file's persisted record — `ChatStore` writes an
/// array of these to `conversations.json`) carries `ChatTurn`, `MicMode` and
/// `CapabilityLevel` inside `ConversationConfigSnapshot` — all three moved
/// to NatterProtocol in PR 2.1. This pins that the move did not change what
/// `ChatStore` actually persists: the exact JSON a real conversation with a
/// full transcript encodes to, byte for byte, plus a decode-and-re-encode
/// check so a future change to any of the moved types shows up here first.
struct ConversationCodableTests {
    static func sampleConversation() -> Conversation {
        var config = ConversationConfigSnapshot(ConversationConfigSnapshotTests.fullyNonDefaultConfig())
        config.bargeIn = BargeInMode.off.rawValue
        return Conversation(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            title: "Fix the flaky test",
            titleSource: .generated,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            claudeSessionID: "session-abc",
            configSnapshot: config,
            turns: [
                ChatTurn(
                    id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                    role: .user, text: "why is this test flaky", isComplete: true
                ),
                ChatTurn(
                    id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
                    role: .assistant, text: "it depends on wall-clock timing", isComplete: true
                ),
                ChatTurn(
                    id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!,
                    role: .notice, text: "the conversation ended before a reply", isComplete: true
                ),
            ]
        )
    }

    @Test("a Conversation with a full transcript round-trips through JSON unchanged")
    func roundTrips() throws {
        let conversation = Self.sampleConversation()
        let data = try JSONEncoder().encode(conversation)
        let decoded = try JSONDecoder().decode(Conversation.self, from: data)
        #expect(decoded == conversation)
    }

    @Test("re-encoding a decoded Conversation yields byte-identical JSON")
    func decodeReencodeIsStable() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let original = try encoder.encode(Self.sampleConversation())
        let roundTripped = try encoder.encode(JSONDecoder().decode(Conversation.self, from: original))
        #expect(original == roundTripped)
    }
}

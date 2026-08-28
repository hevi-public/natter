import Foundation
import SpeechChatCore

/// A persisted config snapshot for a conversation.
///
/// `ChatConfig` (from `SpeechChatCore`) is not guaranteed `Codable` by the
/// engine contract, so conversations store their own mirror of the fields
/// worth remembering per-chat and convert to/from `ChatConfig` explicitly.
/// `resumeSessionID` is deliberately excluded here — `Conversation.claudeSessionID`
/// is the canonical source for that.
struct ConversationConfigSnapshot: Codable, Equatable {
    var ttsEngine: String
    var ttsVoice: String?
    var localeID: String?
    var pauseSeconds: Double
    var newThoughtSeconds: Double
    var echoCancellation: Bool
    // Optional so conversations saved before these fields existed still decode.
    /// `BargeInMode.rawValue`. nil in snapshots written before barge-in
    /// became a three-way mode — `makeConfig()` folds `energyBargeIn` in then.
    var bargeIn: String?
    /// LEGACY, decode-only: the pre-enum "fast VAD" switch. Never written any
    /// more (init leaves it nil, so the key drops out on the next save), but
    /// it must stay declared or a chat saved with it set to false would come
    /// back as fully interruptible.
    var energyBargeIn: Bool?
    var workspaceDirectory: String?
    var capability: CapabilityLevel?
    var privateFolders: [String]?
    var model: String?
    var auditoryCues: Bool?
    var micMode: String?

    init(_ config: ChatConfig) {
        ttsEngine = config.ttsEngine
        ttsVoice = config.ttsVoice
        localeID = config.localeID
        pauseSeconds = config.pauseSeconds
        newThoughtSeconds = config.newThoughtSeconds
        echoCancellation = config.echoCancellation
        bargeIn = config.bargeIn.rawValue
        energyBargeIn = nil
        workspaceDirectory = config.workspaceDirectory
        capability = config.capability
        privateFolders = config.privateFolders
        model = config.model
        auditoryCues = config.auditoryCues
        micMode = config.micMode.rawValue
    }

    /// Rebuilds a `ChatConfig` from this snapshot. `resumeSessionID` is left
    /// at its default (`nil`) — callers set it from `Conversation.claudeSessionID`.
    func makeConfig() -> ChatConfig {
        var config = ChatConfig()
        config.ttsEngine = ttsEngine
        config.ttsVoice = ttsVoice
        config.localeID = localeID
        config.pauseSeconds = pauseSeconds
        config.newThoughtSeconds = newThoughtSeconds
        config.echoCancellation = echoCancellation
        // Pre-enum snapshots carry only the old sub-switch: "no fast VAD"
        // is exactly what .speechOnly means now, and its absence is the
        // default. A stored mode always wins over the legacy flag.
        config.bargeIn = bargeIn.flatMap(BargeInMode.init(rawValue:))
            ?? ((energyBargeIn ?? true) ? .full : .speechOnly)
        config.workspaceDirectory = workspaceDirectory
        config.capability = capability ?? .readOnly
        config.privateFolders = privateFolders ?? ChatConfig.defaultPrivateFolders
        // Pre-alias snapshots hold exact ids; fold them onto a tier so the
        // picker still has a row to select. (nil = follow the default.)
        config.model = ModelCatalog.normalized(model)
        config.auditoryCues = auditoryCues ?? true
        config.micMode = micMode.flatMap(MicMode.init(rawValue:)) ?? .open
        return config
    }
}

/// One persisted conversation: its display metadata, the claude session it
/// resumes into, and the transcript to show immediately on selection (before
/// / without re-contacting claude).
struct Conversation: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var claudeSessionID: String?
    var configSnapshot: ConversationConfigSnapshot?
    var turns: [ChatTurn]

    init(
        id: UUID = UUID(),
        title: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        claudeSessionID: String? = nil,
        configSnapshot: ConversationConfigSnapshot? = nil,
        turns: [ChatTurn] = []
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.claudeSessionID = claudeSessionID
        self.configSnapshot = configSnapshot
        self.turns = turns
    }

    /// Display title, falling back to a placeholder before auto-titling kicks in.
    var displayTitle: String {
        title.isEmpty ? "New Chat" : title
    }

    /// The automatic name for a chat nobody has named: the first user message,
    /// trimmed and capped. `nil` when there's nothing to derive one from.
    static func autoTitle(from turns: [ChatTurn]) -> String? {
        guard let firstUser = turns.first(where: { $0.role == .user }) else { return nil }
        let trimmed = firstUser.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(40))
    }

    /// Derives a title from the transcript, but only while the chat is
    /// unnamed. An empty `title` is the sentinel for "the user hasn't named
    /// this one" — so a rename (which always writes a non-empty title, or
    /// re-derives) is never clobbered by a later transcript update.
    mutating func applyAutoTitleIfNeeded(from turns: [ChatTurn]) {
        guard title.isEmpty, let auto = Self.autoTitle(from: turns) else { return }
        title = auto
    }
}

/// Loads/saves the full conversation list as JSON under Application Support.
/// Writes are debounced (~1s) so a streaming reply doesn't hit disk on every
/// delta; `saveNow` is available for an immediate flush (e.g. before quit).
@MainActor
final class ChatStore {
    private let fileURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("SpeechChat", isDirectory: true)
        self.fileURL = dir.appendingPathComponent("conversations.json")
    }

    private var saveTask: Task<Void, Never>?

    /// Loads persisted conversations, tolerating a missing or corrupt file
    /// (returns an empty array in either case rather than throwing).
    func load() -> [Conversation] {
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([Conversation].self, from: data)
        } catch {
            return []
        }
    }

    /// Schedules a debounced write; a new call within the window resets the timer.
    func scheduleSave(_ conversations: [Conversation]) {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow(conversations)
        }
    }

    /// Writes immediately, bypassing the debounce.
    func saveNow(_ conversations: [Conversation]) {
        saveTask?.cancel()
        saveTask = nil
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(conversations)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            print("ChatStore: failed to save conversations: \(error)")
        }
    }
}

import Foundation
import NatterProtocol

// Moved here from `NatterApp/ChatStore.swift` (`SpeechChatApp/` until PR 8.2) in PR 7.4b (plan §1.4, row
// "`ChatStore`/`ConversationConfigSnapshot` → `ConversationStore`"). It could not
// move before the config split: the record's config half was
// `ConversationConfigSnapshot`, whose `makeConfig()` returned a
// `SpeechChatCore.ChatConfig` and parsed a `NatterSpeech.TTSEngine`, neither of
// which NatterPersistence may import. With the config half now
// `NatterProtocol.ConversationConfig` plus raw `PersistedAudioKeys`, the whole
// record is built from NatterProtocol types and primitives, which is what §1.1
// asked for.
//
// What stayed in NatterApp: the mapping between a record and a `ChatConfig`
// (`ConversationRecordBridge.swift`), because it needs `ModelCatalog` — the app's
// own list of model tiers — and `TTSEngine`. That mapping is where it already was.
//
// The name is still `ChatStore`, not the plan's `ConversationStore`. The plan's
// `ConversationStore` is a DIFFERENT thing — per-conversation files plus an index,
// with a one-time migration off `conversations.json` — and it arrives with that
// migration at PR 8.3. Renaming the single-file store now would spend the rename
// on the type that is about to be replaced.

/// Where a conversation's current name came from.
///
/// This replaces the `title.isEmpty` sentinel the manual-rename work used,
/// which cannot survive AI titles: a generated name FILLS `title`, so under
/// the old rule the chat would instantly look user-named and could never be
/// re-titled.
///
/// Three cases rather than a plain auto/user pair, because `.generated` is
/// what makes the trigger idempotent. Titling fires from the transcript sink,
/// which runs on every reply, and restored turns come back complete
/// (`ChatEngine.normalizeRestored`) — so with no "already named" state the
/// titler would re-run on every reply and again on every relaunch.
public enum TitleSource: String, Codable, Sendable {
    /// The first-message truncation. Eligible for generation.
    case fallback
    /// A model named it. Left alone until the user asks for another.
    case generated
    /// The user named it. Final until they clear the name.
    case user
}

/// One persisted conversation: its display metadata, the claude session it
/// resumes into, and the transcript to show immediately on selection (before
/// / without re-contacting claude).
public struct Conversation: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    /// Optional so conversations saved before this field existed still decode.
    /// `nil` reads as `.fallback`, which is exactly right for them: their
    /// truncated titles are the ones worth upgrading.
    public var titleSource: TitleSource?
    public var createdAt: Date
    public var updatedAt: Date
    public var claudeSessionID: String?
    public var configSnapshot: ConversationConfigRecord?
    public var turns: [ChatTurn]

    public init(
        id: UUID = UUID(),
        title: String = "",
        titleSource: TitleSource? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        claudeSessionID: String? = nil,
        configSnapshot: ConversationConfigRecord? = nil,
        turns: [ChatTurn] = []
    ) {
        self.id = id
        self.title = title
        self.titleSource = titleSource
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.claudeSessionID = claudeSessionID
        self.configSnapshot = configSnapshot
        self.turns = turns
    }

    /// Display title, falling back to a placeholder before auto-titling kicks in.
    public var displayTitle: String {
        title.isEmpty ? "New Chat" : title
    }

    /// The automatic name for a chat nobody has named: the first user message,
    /// trimmed and capped. `nil` when there's nothing to derive one from.
    public static func autoTitle(from turns: [ChatTurn]) -> String? {
        guard let firstUser = turns.first(where: { $0.role == .user }) else { return nil }
        let trimmed = firstUser.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(40))
    }

    /// `titleSource` with the pre-existing-record default applied. Read this,
    /// never the stored optional.
    public var nameSource: TitleSource { titleSource ?? .fallback }

    /// The opening exchange to summarize, or nil when there is nothing to
    /// summarize yet. The single definition of "is this chat nameable", shared by
    /// the automatic trigger and the Regenerate command.
    ///
    /// Since #103 one reply is several complete assistant rows (one per content
    /// block, with tool notices between). The slice starts at the first complete,
    /// non-empty assistant row and joins every complete assistant row up to the
    /// next user row with a blank line, skipping notices, incomplete rows and
    /// empty ones (a reply barged in on before its first word).
    ///
    /// Honest about the timing (decided 2026-09-01 on PR #112): the automatic
    /// trigger (`AppModel.regenerateTitle`, non-forced, from the transcript sink)
    /// runs on every publish and fires as soon as this is non-nil — the FIRST
    /// sealed bubble, before the tool call — and is then blocked for good by
    /// `.generated` or `titlingFailed`, including from `settleConversation`. So a
    /// tool-using first reply is titled from its opening sentence plus the user's
    /// message, and the join changes the result ONLY for the manual Regenerate
    /// Name gesture (`force: true`) and the incidental case of a restored chat
    /// whose automatic titling failed in a previous app run.
    public var titlingSlice: (user: String, assistant: String)? {
        guard let user = turns.first(where: { $0.role == .user })?.text
            .trimmingCharacters(in: .whitespacesAndNewlines), !user.isEmpty
        else { return nil }
        guard let start = turns.firstIndex(where: {
            $0.role == .assistant && $0.isComplete
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { return nil }
        let assistant = turns[start...]
            .prefix(while: { $0.role != .user })
            .filter { $0.role == .assistant && $0.isComplete }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return (user, assistant)
    }

    /// Derives the fallback title from the transcript, but only while the chat
    /// still carries a fallback name — a generated or user-set name is never
    /// clobbered by a later transcript update. Idempotent: `autoTitle` reads
    /// the first user turn, which does not change as the chat grows.
    public mutating func applyAutoTitleIfNeeded(from turns: [ChatTurn]) {
        guard nameSource == .fallback, let auto = Self.autoTitle(from: turns) else { return }
        title = auto
    }

    /// Stores a new per-conversation config, keeping whatever pre-ADR-0011
    /// per-device audio keys this record already carried. Every write of the
    /// config goes through here: assigning a fresh record instead would drop
    /// those keys, which is what ADR 0011's reversibility rests on.
    public mutating func store(conversation config: ConversationConfig) {
        configSnapshot = configSnapshot?.updating(conversation: config)
            ?? ConversationConfigRecord(conversation: config)
    }
}

/// Loads/saves the full conversation list as JSON under Application Support.
/// Writes are debounced (~1s) so a streaming reply doesn't hit disk on every
/// delta; `saveNow` is available for an immediate flush (e.g. before quit).
///
/// A thin wrapper over `JSONFileStore` since PR 7.4a: the debounce, the atomic
/// write, the pinned encoder settings and the tolerate-a-missing-or-corrupt-file
/// policy are that type's, and the file's location — including the
/// `NATTER_CONVERSATIONS_FILE` override, new in 7.4a — is
/// `NatterSupport.AppSupportLocator`'s.
@MainActor
public final class ChatStore {
    private let file: JSONFileStore<[Conversation]>

    /// `fileURL` is for tests, the same seam and for the same reason as
    /// `PermissionRuleStore.init(fileURL:)`: a temp file beats `setenv` in a
    /// process whose other tests read the environment. Production passes nil and
    /// gets the locator's answer, override included.
    public init(fileURL: URL) {
        self.file = JSONFileStore(fileURL: fileURL, label: "ChatStore")
    }

    /// Loads persisted conversations, tolerating a missing or corrupt file
    /// (returns an empty array in either case rather than throwing). A corrupt
    /// file now says so on stdout; before PR 7.4 it became an empty chat list
    /// with no sign anything had gone wrong.
    public func load() -> [Conversation] {
        guard let loaded = file.load() else {
            if let diagnostic = file.lastLoadDiagnostic, diagnostic.isFault {
                print(diagnostic.message)
            }
            return []
        }
        return loaded
    }

    /// Schedules a debounced write; a new call within the window resets the timer.
    public func scheduleSave(_ conversations: [Conversation]) {
        file.scheduleSave(conversations)
    }

    /// Writes immediately, bypassing the debounce.
    public func saveNow(_ conversations: [Conversation]) {
        file.saveNow(conversations)
    }
}

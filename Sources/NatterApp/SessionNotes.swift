import Foundation
import NatterPersistence
import NatterSupport

/// Where Claude Code sessions are written down as notes: a folder (an Obsidian
/// vault) and the folder inside it that holds one note per day.
///
/// natter does not write the notes. The owner's Claude Code Stop hook does,
/// after every turn of every session on the machine, whoever started it. natter
/// only owns the choice of folder, so it can be made in Settings rather than by
/// editing `~/.claude/settings.json` (owner, 2026-12-15: "Can we make it
/// configurable from the app?"). The file is the interface between the two, and
/// its shape is documented in the NatterApp README, "Session notes".
struct SessionNotesSettings: Codable, Equatable, Sendable {
    /// The vault folder, as an absolute path. `nil` means logging is off.
    var vault: String?
    /// The folder inside the vault that holds the daily notes, as a relative path.
    /// Always normalised: never empty, never absolute, never leaving the vault.
    var dailyFolder: String

    static let defaultDailyFolder = "Daily"

    init(vault: String? = nil, dailyFolder: String = Self.defaultDailyFolder) {
        self.vault = vault.flatMap { $0.isEmpty ? nil : $0 }
        self.dailyFolder = Self.normalizedDailyFolder(dailyFolder)
    }

    /// Tolerant field by field, like `AppPreferences`: an unreadable
    /// `dailyFolder` must not cost the vault, nor the other way round.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let vault = (try? container.decodeIfPresent(String.self, forKey: .vault)).flatMap { $0 }
        let daily = (try? container.decodeIfPresent(String.self, forKey: .dailyFolder)).flatMap { $0 }
        self.init(vault: vault, dailyFolder: daily ?? Self.defaultDailyFolder)
    }

    /// Writes `"vault": null` rather than leaving the key out when logging is
    /// off. The hook reads a missing file as "natter has no say" and falls back
    /// to its own setting; a file whose vault is null is natter saying "off".
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(vault, forKey: .vault)
        try container.encode(dailyFolder, forKey: .dailyFolder)
    }

    private enum CodingKeys: String, CodingKey {
        case vault
        case dailyFolder
    }

    /// Trims spaces and slashes, drops `.` and `..` segments, and falls back to
    /// `Daily` when nothing is left: the hook joins this onto the vault, so it
    /// must stay inside it.
    static func normalizedDailyFolder(_ raw: String) -> String {
        let parts = raw
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return parts.isEmpty ? defaultDailyFolder : parts.joined(separator: "/")
    }
}

/// Loads and saves `SessionNotesSettings` as `session-notes.json` under
/// Application Support. This file is the only copy of the setting:
/// `AppPreferences` does not hold it, so the sheet and the hook can never
/// disagree about which folder is chosen.
///
/// Saved only when the user applies a change. Until then the file does not
/// exist, and the hook goes on using its own setting.
@MainActor
final class SessionNotesStore {
    private let file: JSONFileStore<SessionNotesSettings>

    /// `fileURL` is for tests, the same seam as `PreferencesStore`; production
    /// passes nil and gets `AppSupportLocator.sessionNotesFile`, its environment
    /// override included.
    init(fileURL: URL? = nil) {
        self.file = JSONFileStore(
            fileURL: fileURL ?? AppSupportLocator.fromProcessEnvironment().sessionNotesFile,
            label: "SessionNotesStore")
    }

    var fileURL: URL { file.fileURL }

    /// The saved choice, or nil when there is no readable file: natter has not
    /// been asked, and the hook uses its own setting. Not the same as "off",
    /// which is a file whose `vault` is null, so the sheet can tell the two apart.
    func load() -> SessionNotesSettings? {
        guard let settings = file.load() else {
            if let diagnostic = file.lastLoadDiagnostic, diagnostic.isFault {
                print(diagnostic.message)
            }
            return nil
        }
        return settings
    }

    func save(_ settings: SessionNotesSettings) {
        file.saveNow(settings)
    }
}

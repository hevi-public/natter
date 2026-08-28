import Foundation

/// App-level preferences that belong to no single conversation.
struct AppPreferences: Codable, Equatable {
    /// The model a conversation runs when it hasn't pinned one of its own
    /// (`ChatConfig.model == nil`). Always a concrete id from `ModelCatalog`.
    var defaultModel: String = ModelCatalog.fallbackDefault
}

/// Loads/saves `AppPreferences` as JSON under Application Support.
///
/// A file rather than `UserDefaults`: the app runs both bundled
/// (`dist/SpeechChat.app`, which has a bundle id) and via `swift run`, which
/// does not — the two resolve to different defaults domains, so a preference
/// set in one would silently not exist in the other. Mirrors `ChatStore`:
/// same directory, same tolerate-a-missing-or-corrupt-file policy (a broken
/// file means defaults, never a crash).
@MainActor
final class PreferencesStore {
    private let fileURL: URL

    init() {
        // Overridable so a probe can exercise the real persistence path
        // without rewriting the user's own preferences (parity with
        // SPEECHCHAT_PERMISSIONS_FILE).
        if let override = ProcessInfo.processInfo.environment["SPEECHCHAT_PREFERENCES_FILE"],
           !override.isEmpty {
            self.fileURL = URL(fileURLWithPath: override)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let dir = base.appendingPathComponent("SpeechChat", isDirectory: true)
            self.fileURL = dir.appendingPathComponent("preferences.json")
        }
    }

    func load() -> AppPreferences {
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode(AppPreferences.self, from: data)
        else { return AppPreferences() }
        var prefs = stored
        // Folds a pre-alias id (claude-sonnet-5) onto its tier; a value that
        // maps to nothing must not leave the picker with nothing selected.
        prefs.defaultModel = ModelCatalog.normalized(prefs.defaultModel) ?? ModelCatalog.fallbackDefault
        return prefs
    }

    func save(_ preferences: AppPreferences) {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(preferences).write(to: fileURL, options: .atomic)
        } catch {
            print("PreferencesStore: failed to save preferences: \(error)")
        }
    }
}

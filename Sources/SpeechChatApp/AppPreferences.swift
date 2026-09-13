import Foundation
import NatterPersistence
import NatterSupport

/// App-level preferences that belong to no single conversation.
struct AppPreferences: Codable, Equatable, Sendable {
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
    private let file: JSONFileStore<AppPreferences>

    /// `fileURL` is for tests, the same seam as `ChatStore` and
    /// `PermissionRuleStore`. Production passes nil: the path, including the
    /// `SPEECHCHAT_PREFERENCES_FILE` override a probe sets so it can exercise the
    /// real persistence path without rewriting the user's own preferences, is
    /// `NatterSupport.AppSupportLocator`'s since PR 7.4.
    init(fileURL: URL? = nil) {
        self.file = JSONFileStore(
            fileURL: fileURL ?? AppSupportLocator.fromProcessEnvironment().preferencesFile,
            label: "PreferencesStore")
    }

    func load() -> AppPreferences {
        guard var prefs = file.load() else {
            if let diagnostic = file.lastLoadDiagnostic, diagnostic.isFault {
                print(diagnostic.message)
            }
            return AppPreferences()
        }
        // Folds a pre-alias id (claude-sonnet-5) onto its tier; a value that
        // maps to nothing must not leave the picker with nothing selected.
        prefs.defaultModel = ModelCatalog.normalized(prefs.defaultModel) ?? ModelCatalog.fallbackDefault
        return prefs
    }

    func save(_ preferences: AppPreferences) {
        file.saveNow(preferences)
    }
}

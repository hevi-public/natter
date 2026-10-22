import Foundation
import NatterPersistence
import NatterSupport
import NatterApprovals
import NatterClient
import NatterComposition

/// App-level preferences that belong to no single conversation.
struct AppPreferences: Codable, Equatable, Sendable {
    /// The model a conversation runs when it hasn't pinned one of its own
    /// (`ChatConfig.model == nil`). Always a concrete id from `ModelCatalog`.
    var defaultModel: String = ModelCatalog.fallbackDefault

    /// The per-device half of the config (ADR 0011): voice, engine, locale, mic
    /// mode, timings, echo cancellation, barge-in, cues. Until PR 7.4b these were
    /// stored with each conversation, which meant a phone subscribing to one would
    /// receive this Mac's echo-cancellation and mic-mode choices.
    ///
    /// Optional, and that is load-bearing: `nil` means "this file predates the
    /// split", which is what triggers the one-time seed from the newest
    /// conversation record (`AppModel.init`) so nothing changes for the user on
    /// the launch that moves the settings. After the seed it is never nil again.
    /// Read it through `audioConfig`, never directly.
    var audio: ClientAudioConfig?

    /// The device's audio settings, defaults applied. `nil` only ever survives to
    /// here in a test that constructs `AppPreferences()` directly.
    var audioConfig: ClientAudioConfig { audio ?? ClientAudioConfig() }

    /// Open the Changes window by itself when the workspace diff changes
    /// during a conversation (ADR 0017, amended 2026-09-28). Off by default:
    /// it takes focus, which is unwelcome while typing.
    var openChangesAutomatically: Bool = false

    /// Whether Up and Down in the message field recall the messages you spoke
    /// as well as the ones you typed (`MessageDraft.recall`, natter#240).
    /// Default `true`, the behaviour recall shipped with, so nothing changes
    /// until the owner turns it off (owner, 2026-10-11, asked whether recall
    /// should skip spoken messages: "Make it configurable."). A file written
    /// before this field existed decodes as `true` for the same reason.
    var recallIncludesSpoken: Bool = true

    /// Tolerant field by field, not value by value: a corrupt or
    /// future-shaped `audio` block must not cost the user their default model,
    /// and an unreadable `defaultModel` must not cost them their voice. A single
    /// `try?` around the whole decode (which is what `JSONFileStore` falls back
    /// to) would do exactly that.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        defaultModel = (try? container.decodeIfPresent(String.self, forKey: .defaultModel))
            .flatMap { $0 } ?? ModelCatalog.fallbackDefault
        audio = try? container.decodeIfPresent(ClientAudioConfig.self, forKey: .audio)
        openChangesAutomatically = (try? container.decodeIfPresent(
            Bool.self, forKey: .openChangesAutomatically)).flatMap { $0 } ?? false
        recallIncludesSpoken = (try? container.decodeIfPresent(
            Bool.self, forKey: .recallIncludesSpoken)).flatMap { $0 } ?? true
    }

    init(defaultModel: String = ModelCatalog.fallbackDefault, audio: ClientAudioConfig? = nil) {
        self.defaultModel = defaultModel
        self.audio = audio
    }
}

/// Loads/saves `AppPreferences` as JSON under Application Support.
///
/// A file rather than `UserDefaults`: the app runs both bundled
/// (`dist/Natter.app`, which has a bundle id) and via `swift run`, which
/// does not — the two resolve to different defaults domains, so a preference
/// set in one would silently not exist in the other. Mirrors `ChatStore`:
/// same directory, same tolerate-a-missing-or-corrupt-file policy (a broken
/// file means defaults, never a crash).
@MainActor
final class PreferencesStore {
    private let file: JSONFileStore<AppPreferences>

    /// `fileURL` is for tests, the same seam as `ChatStore` and
    /// `PermissionRuleStore`. Production passes nil: the path, including the
    /// `NATTER_PREFERENCES_FILE` override a probe sets so it can exercise the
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

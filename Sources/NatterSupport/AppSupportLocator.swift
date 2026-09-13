import Foundation

/// The one owner of `~/Library/Application Support/SpeechChat` — the folder
/// name, the name of every file inside it, and every environment variable that
/// redirects one of those files somewhere else (plan §1.1, NatterSupport row:
/// "`Paths`/`AppSupportLocator` (single owner of the Application Support folder
/// name and all env overrides)").
///
/// Before PR 7.4 the folder name was spelled in five places — `ChatStore`,
/// `PreferencesStore`, `PermissionRuleStore`, `TraceConfig.defaultLegacyLogURL`
/// and `VenvSetup` — each re-deriving the same two lines. That is not merely
/// duplication: PR 8.3 has to MOVE this directory to `…/Natter/`, and a move
/// that has to find five independent copies of the path is the kind of change
/// that leaves one behind. One owner makes 8.3 a change to this file.
///
/// Shaped like `TraceConfig`, and for the same reason: the rules are a pure
/// function of an environment dictionary (`fromEnvironment(_:)`), with a
/// live-read wrapper beside them (`fromProcessEnvironment()`). A test passes a
/// dictionary and a temp directory and never touches the real `~/Library`;
/// nothing has to `setenv` in a process whose other tests read the environment
/// (the undefined behaviour recorded in `PermissionRuleStore.init`).
///
/// The process-environment read itself stays in `ProcessEnvironment.inherited`,
/// which is where `scripts/check-architecture.py` rule 6 allows it.
public struct AppSupportLocator: Sendable, Equatable {
    /// The directory's name under Application Support. Renamed by PR 8.3, in
    /// this one place.
    public static let folderName = "SpeechChat"

    /// Where `conversations.json` may be redirected to. NEW in PR 7.4: until
    /// now conversation persistence was the one store with no override, so the
    /// only way to exercise it was against the user's own chat history — which
    /// means it was never exercised by a test at all.
    public static let conversationsFileKey = ProcessEnvironment.keyPrefix + "CONVERSATIONS_FILE"
    /// Where `preferences.json` may be redirected to (PR 6.x, `PreferencesStore`).
    public static let preferencesFileKey = ProcessEnvironment.keyPrefix + "PREFERENCES_FILE"
    /// Where `tool-permissions.json` may be redirected to — the key
    /// `scripts/verify-permission.sh` sets so a probe answers real approval
    /// prompts without rewriting the user's standing rules.
    public static let permissionRulesFileKey = ProcessEnvironment.keyPrefix + "PERMISSIONS_FILE"

    /// The directory every unredirected file lives in.
    public let directory: URL
    /// The subset of the environment this type reads, kept so each accessor can
    /// apply its own override without a second environment read.
    private let overrides: [String: String]

    public init(directory: URL, overrides: [String: String] = [:]) {
        self.directory = directory
        self.overrides = overrides
    }

    /// `~/Library/Application Support/SpeechChat`, resolved exactly as the five
    /// call sites resolved it before this type existed.
    public static var userDomainDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folderName, isDirectory: true)
    }

    /// Pure: takes the environment as a dictionary so tests need no process state.
    public static func fromEnvironment(_ environment: [String: String]) -> AppSupportLocator {
        AppSupportLocator(directory: userDomainDirectory, overrides: environment)
    }

    /// The one sanctioned live read, through the leaf's single environment reader.
    public static func fromProcessEnvironment() -> AppSupportLocator {
        fromEnvironment(ProcessEnvironment.inherited)
    }

    /// The conversation list (`ChatStore`).
    public var conversationsFile: URL {
        resolve(Self.conversationsFileKey, defaultName: "conversations.json")
    }

    /// App-level preferences (`PreferencesStore`).
    public var preferencesFile: URL {
        resolve(Self.preferencesFileKey, defaultName: "preferences.json")
    }

    /// Standing "always allow" rules and the decision history (`PermissionRuleStore`).
    public var permissionRulesFile: URL {
        resolve(Self.permissionRulesFileKey, defaultName: "tool-permissions.json")
    }

    /// The prose flight-recorder log's DEFAULT location. Its own override
    /// (`NATTER_DEBUG_LOG`) stays with `TraceConfig`, which owns the rest of
    /// the tracing rules; what moved here is only the path this type is the
    /// owner of.
    public var legacyTraceLogFile: URL {
        directory.appendingPathComponent("engine-debug.log")
    }

    /// The Python virtual environment the local TTS worker runs in
    /// (`NatterSpeech.VenvSetup`). No override: it is a directory of installed
    /// wheels, not a file a probe would want to redirect.
    public var venvDirectory: URL {
        directory.appendingPathComponent("venv", isDirectory: true)
    }

    /// An override wins when it is set AND non-empty: an empty override is not a
    /// path, and treating it as one wrote to "" (the rule `PreferencesStore` and
    /// `PermissionRuleStore` each carried separately).
    ///
    /// Read through `ProcessEnvironment.renamed(_:in:)` since PR 8.2, so the
    /// pre-rename `SPEECHCHAT_*` spelling of each key still works for one release.
    private func resolve(_ key: String, defaultName: String) -> URL {
        if let value = ProcessEnvironment.renamed(key, in: overrides), !value.isEmpty {
            return URL(fileURLWithPath: value)
        }
        return directory.appendingPathComponent(defaultName)
    }
}

import Foundation

/// Where the flight recorder writes. Resolved from the process environment in
/// exactly one place — this file is the only `ProcessInfo.environment` reader
/// the architecture check (`scripts/check-architecture.py`) allows outside an
/// executable's `main` — so every other module takes URLs, never env names.
///
/// Rules mirror what `ChatEngine.openDebugLog` did before PR 0.3 (verified
/// against ChatEngine.swift:696–724 at commit 856405a, 2026-09-12):
///   - the prose log is always on: `SPEECHCHAT_DEBUG_LOG` when set and
///     non-empty, else `~/Library/Application Support/SpeechChat/engine-debug.log`;
///   - the JSONL event log is on only when `SPEECHCHAT_EVENT_LOG` names a path.
/// Directory creation and the 2 MB rotation are the sinks' business, not this
/// type's: it only decides paths.
public struct TraceConfig: Sendable, Equatable {
    /// Byte-identical prose lines (`"%8.2f <text>"`), the verify scripts' input.
    public var legacyLogURL: URL?
    /// One JSON object per event; `nil` leaves the sink off.
    public var jsonlURL: URL?

    public init(legacyLogURL: URL?, jsonlURL: URL?) {
        self.legacyLogURL = legacyLogURL
        self.jsonlURL = jsonlURL
    }

    public static let legacyLogOverrideKey = "SPEECHCHAT_DEBUG_LOG"
    public static let jsonlKey = "SPEECHCHAT_EVENT_LOG"

    /// The default prose log: shared by the GUI app and every CLI session,
    /// which is why the verify scripts override it (ADR 0006).
    ///
    /// The PATH is `AppSupportLocator`'s since PR 7.4 (one owner of the folder,
    /// so PR 8.3's move to `…/Natter/` is a change to one file); the OVERRIDE
    /// rule below stays here with the rest of the tracing rules.
    public static var defaultLegacyLogURL: URL {
        AppSupportLocator(directory: AppSupportLocator.userDomainDirectory).legacyTraceLogFile
    }

    /// Pure: takes the environment as a dictionary so tests need no process state.
    public static func fromEnvironment(_ env: [String: String]) -> TraceConfig {
        let legacy: URL
        if let override = env[legacyLogOverrideKey], !override.isEmpty {
            legacy = URL(fileURLWithPath: override)
        } else {
            legacy = defaultLegacyLogURL
        }
        var jsonl: URL?
        if let path = env[jsonlKey], !path.isEmpty {
            jsonl = URL(fileURLWithPath: path)
        }
        return TraceConfig(legacyLogURL: legacy, jsonlURL: jsonl)
    }

    /// The one sanctioned environment read for tracing.
    public static func fromProcessEnvironment() -> TraceConfig {
        fromEnvironment(ProcessInfo.processInfo.environment)
    }
}

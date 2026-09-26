import Foundation

/// Where the flight recorder writes. Resolved from the process environment in
/// exactly one place — this file is the only `ProcessInfo.environment` reader
/// the architecture check (`scripts/check-architecture.py`) allows outside an
/// executable's `main` — so every other module takes URLs, never env names.
///
/// Rules mirror what `ChatEngine.openDebugLog` did before PR 0.3 (verified
/// against ChatEngine.swift:696–724 at commit 856405a, 2026-09-12):
///   - the prose log is always on: `NATTER_DEBUG_LOG` when set and
///     non-empty, else `~/Library/Application Support/Natter/engine-debug.log`;
///   - the JSONL event log is on only when `NATTER_EVENT_LOG` names a path;
///   - the speech-timing history (natter#191, 2026-09-26) is on by default:
///     `NATTER_SPEECH_TIMING_LOG` when set and non-empty, OFF when set but
///     empty, else `~/Library/Application Support/Natter/speech-timing.jsonl`.
///     The off switch exists because, unlike the prose log, this file is never
///     rotated (review of natter#200, 2026-09-26); the probes use it so their
///     scripted runs stay out of the user's averages. Whether a session writes
///     to it at all is the composition's call (a headless run's fake
///     synthesizer must not), not this type's.
/// The first two keys were `SPEECHCHAT_*` until PR 8.2 and are still honoured
/// under that spelling for one release, through `ProcessEnvironment.renamed(_:in:)`.
/// Directory creation and the 2 MB rotation are the sinks' business, not this
/// type's: it only decides paths.
public struct TraceConfig: Sendable, Equatable {
    /// Byte-identical prose lines (`"%8.2f <text>"`), the verify scripts' input.
    public var legacyLogURL: URL?
    /// One JSON object per event; `nil` leaves the sink off.
    public var jsonlURL: URL?
    /// Speech timing only, appended across sessions; `nil` leaves it off.
    public var speechTimingURL: URL?

    public init(legacyLogURL: URL?, jsonlURL: URL?, speechTimingURL: URL? = nil) {
        self.legacyLogURL = legacyLogURL
        self.jsonlURL = jsonlURL
        self.speechTimingURL = speechTimingURL
    }

    public static let legacyLogOverrideKey = ProcessEnvironment.keyPrefix + "DEBUG_LOG"
    public static let jsonlKey = ProcessEnvironment.keyPrefix + "EVENT_LOG"
    public static let speechTimingOverrideKey = ProcessEnvironment.keyPrefix + "SPEECH_TIMING_LOG"

    /// The default prose log: shared by the GUI app and every CLI session,
    /// which is why the verify scripts override it (ADR 0006).
    ///
    /// The PATH is `AppSupportLocator`'s since PR 7.4 (one owner of the folder,
    /// which is what made PR 8.3's move to `…/Natter/` a change to one file); the
    /// OVERRIDE rule below stays here with the rest of the tracing rules.
    ///
    /// Deliberately `AppSupportLocator(base:)` and NOT `fromProcessEnvironment()`:
    /// the latter runs the 8.3 migration, and this is reached from
    /// `fromEnvironment(_:)`, which is documented pure and is called by tests
    /// with a dictionary. The migration does not need this call site anyway — it
    /// keys on its marker file, not on whether `…/Natter` exists, precisely so
    /// that the recorder creating `engine-debug.log` first cannot cancel it.
    public static var defaultLegacyLogURL: URL {
        AppSupportLocator(base: AppSupportLocator.userDomainBase).legacyTraceLogFile
    }

    /// The default speech-timing history, the locator's path for the same
    /// reason as `defaultLegacyLogURL` above.
    public static var defaultSpeechTimingURL: URL {
        AppSupportLocator(base: AppSupportLocator.userDomainBase).speechTimingFile
    }

    /// Pure: takes the environment as a dictionary so tests need no process state.
    public static func fromEnvironment(_ env: [String: String]) -> TraceConfig {
        // `renamed` so the pre-8.2 `SPEECHCHAT_*` spelling still works for one
        // release; the "set and non-empty" rule stays here, where it always was.
        let legacy: URL
        if let override = ProcessEnvironment.renamed(legacyLogOverrideKey, in: env),
           !override.isEmpty {
            legacy = URL(fileURLWithPath: override)
        } else {
            legacy = defaultLegacyLogURL
        }
        var jsonl: URL?
        if let path = ProcessEnvironment.renamed(jsonlKey, in: env), !path.isEmpty {
            jsonl = URL(fileURLWithPath: path)
        }
        // No `renamed`: the key is new since natter#191, so there is no older
        // spelling to honour. Set-but-empty is the off switch.
        let timing: URL?
        switch env[speechTimingOverrideKey] {
        case nil: timing = defaultSpeechTimingURL
        case let override? where override.isEmpty: timing = nil
        case let override?: timing = URL(fileURLWithPath: override)
        }
        return TraceConfig(legacyLogURL: legacy, jsonlURL: jsonl, speechTimingURL: timing)
    }

    /// The one sanctioned environment read for tracing.
    public static func fromProcessEnvironment() -> TraceConfig {
        fromEnvironment(ProcessInfo.processInfo.environment)
    }
}

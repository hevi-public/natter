import Foundation
import Synchronization

/// The one owner of `~/Library/Application Support/Natter` — the folder
/// name, the name of every file inside it, and every environment variable that
/// redirects one of those files somewhere else (plan §1.1, NatterSupport row:
/// "`Paths`/`AppSupportLocator` (single owner of the Application Support folder
/// name and all env overrides)").
///
/// Before PR 7.4 the folder name was spelled in five places — `ChatStore`,
/// `PreferencesStore`, `PermissionRuleStore`, `TraceConfig.defaultLegacyLogURL`
/// and `VenvSetup` — each re-deriving the same two lines. That is not merely
/// duplication: PR 8.3 had to MOVE this directory to `…/Natter/`, and a move
/// that has to find five independent copies of the path is the kind of change
/// that leaves one behind. One owner made 8.3 a change to this file — which it
/// was: the rename below, plus `migrateFromLegacyFolderIfNeeded`.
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
    public static let folderName = "Natter"
    /// What the folder was called until PR 8.3. Kept because
    /// `migrateFromLegacyFolderIfNeeded` has to find it, and because the old
    /// directory is left in place for one release rather than deleted.
    public static let legacyFolderName = "SpeechChat"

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
    /// Where `session-notes.json` may be redirected to (2026-12-15). New, so it
    /// has no pre-rename spelling; read through `resolve` like the others.
    public static let sessionNotesFileKey = ProcessEnvironment.keyPrefix + "SESSION_NOTES_FILE"
    /// Set to anything but `0` and `migrateFromLegacyFolderIfNeeded` does
    /// nothing at all (PR 8.3). The escape hatch exists because the migration
    /// MOVES a ~1 GB venv, and a person who wants to inspect or stage that by
    /// hand needs a way to stop the app doing it first. New in 8.3, so it has no
    /// pre-rename spelling and is read with a plain lookup.
    public static let noMigrateKey = ProcessEnvironment.keyPrefix + "NO_MIGRATE"

    /// The directory the folder lives IN — `~/Library/Application Support` in
    /// production, a temp directory under test. An init parameter rather than a
    /// `FileManager` read so the migration below is testable without going near
    /// the real `~/Library`: only `userDomainBase` reads `FileManager`, and only
    /// `fromProcessEnvironment()` reads the environment.
    public let base: URL
    /// The subset of the environment this type reads, kept so each accessor can
    /// apply its own override without a second environment read.
    private let overrides: [String: String]

    public init(base: URL, overrides: [String: String] = [:]) {
        self.base = base
        self.overrides = overrides
    }

    /// `<base>/Natter` — the directory every unredirected file lives in.
    public var directory: URL {
        base.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    /// `<base>/SpeechChat` — where those files lived before PR 8.3. Still read
    /// (by the migration) and never written to or removed.
    public var legacyDirectory: URL {
        base.appendingPathComponent(Self.legacyFolderName, isDirectory: true)
    }

    /// `~/Library/Application Support`.
    public static var userDomainBase: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// `~/Library/Application Support/Natter`, resolved exactly as the five
    /// call sites resolved it before this type existed.
    public static var userDomainDirectory: URL {
        AppSupportLocator(base: userDomainBase).directory
    }

    /// Pure: takes the environment as a dictionary so tests need no process
    /// state, and — unlike `fromProcessEnvironment()` — touches no disk. The
    /// migration is deliberately NOT here: `TraceConfig.fromEnvironment(_:)`
    /// reaches this type through `defaultLegacyLogURL`, and a "pure" function
    /// that moves a gigabyte of venv would be a trap.
    public static func fromEnvironment(_ environment: [String: String]) -> AppSupportLocator {
        AppSupportLocator(base: userDomainBase, overrides: environment)
    }

    /// The one sanctioned live read, through the leaf's single environment
    /// reader — and the production trigger for the PR 8.3 migration, which is
    /// why every store resolves its path through here rather than building a
    /// locator itself.
    public static func fromProcessEnvironment() -> AppSupportLocator {
        let locator = fromEnvironment(ProcessEnvironment.inherited)
        locator.migrateFromLegacyFolderIfNeeded()
        return locator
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

    /// Where Claude Code sessions are logged as notes (`SessionNotesStore`, 2026-12-15).
    /// Read by a program outside natter: the owner's Claude Code Stop hook, which
    /// appends each session to a daily note in the folder named here. That reader
    /// is why this file has a fixed name and a small, documented shape (the
    /// NatterApp README, "Session notes"), and why it is not part of
    /// `preferences.json`. Not in the PR 8.3 migration: it is newer than the move.
    public var sessionNotesFile: URL {
        resolve(Self.sessionNotesFileKey, defaultName: "session-notes.json")
    }

    /// The prose flight-recorder log's DEFAULT location. Its own override
    /// (`NATTER_DEBUG_LOG`) stays with `TraceConfig`, which owns the rest of
    /// the tracing rules; what moved here is only the path this type is the
    /// owner of.
    public var legacyTraceLogFile: URL {
        directory.appendingPathComponent("engine-debug.log")
    }

    /// The speech-timing history's DEFAULT location (natter#191): every live
    /// session's `tts.synth`/`tts.play` events, appended, never rotated. Its
    /// override (`NATTER_SPEECH_TIMING_LOG`) lives with `TraceConfig`, like the
    /// prose log's.
    public var speechTimingFile: URL {
        directory.appendingPathComponent("speech-timing.jsonl")
    }

    /// Per-session JSONL traces (ADR 0006). Named here because the migration
    /// has to know about it; nothing else asks this type for it yet.
    public var tracesDirectory: URL {
        directory.appendingPathComponent("traces", isDirectory: true)
    }

    /// The Python virtual environment the local TTS worker runs in
    /// (`NatterSpeech.VenvSetup`). No override: it is a directory of installed
    /// wheels, not a file a probe would want to redirect.
    public var venvDirectory: URL {
        directory.appendingPathComponent("venv", isDirectory: true)
    }

    /// Written by the migration once it has finished, and the thing that makes a
    /// second launch a no-op. `{ "from": "<old path>", "at": "<ISO date>" }`.
    public var migrationMarkerFile: URL {
        directory.appendingPathComponent("migrated-from.json")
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

    /// True when `key`'s file is NOT redirected, i.e. the migration's
    /// destination for it is inside `directory`.
    private func isRedirected(_ key: String) -> Bool {
        if let value = ProcessEnvironment.renamed(key, in: overrides), !value.isEmpty {
            return true
        }
        return false
    }
}

// MARK: - The PR 8.3 move from …/SpeechChat to …/Natter

extension AppSupportLocator {
    /// What one call to `migrateFromLegacyFolderIfNeeded` did. Returned (and
    /// `@discardableResult`) so a test can assert the DECISION and not only its
    /// file-system traces: "nothing happened" and "everything was already there"
    /// look identical on disk and are different facts.
    public enum MigrationOutcome: Sendable, Equatable {
        /// `NATTER_NO_MIGRATE` is set.
        case disabled
        /// `migrated-from.json` is already there: this has run before.
        case alreadyMigrated
        /// No `…/SpeechChat` to migrate from — a fresh install. Writes no marker,
        /// so it stays cheap-and-silent rather than leaving a puzzling file in a
        /// folder nothing was ever moved into.
        case nothingToMigrate
        /// `names` are the entries copied or moved, in the order they were done.
        /// An entry already present at the destination is not listed: the
        /// migration never overwrites.
        case migrated(copied: [String], movedVenv: Bool)
        /// Something threw. The old directory is untouched, no marker is
        /// written, and the next launch tries again. Never fatal: losing the
        /// migration costs a re-provisioned venv and a visit to the old folder;
        /// crashing on launch costs the app.
        case failed(String)
    }

    /// The files copied, in order. Copied and not moved (ADR 0004 item 3, and
    /// plan §4 item 5): if 8.3 has to be reverted, or the old build reopened,
    /// the data it reads is still where it left it. The old directory is left in
    /// place for one release and NOTHING here ever deletes.
    private static let migratedFileNames = [
        "conversations.json", "preferences.json", "tool-permissions.json", "engine-debug.log",
    ]

    /// Serialises the whole migration within a process. Two stores resolving
    /// their paths on two threads at first launch would otherwise both see an
    /// absent marker and copy the same files.
    private static let migrationLock = Mutex(())

    /// Copies the four state files (and `traces/`) out of `…/SpeechChat` and
    /// MOVES `venv/`, then writes `migrated-from.json`. Idempotent: a second
    /// call sees the marker and returns `.alreadyMigrated`.
    ///
    /// **Why the venv moves rather than being copied.** It is ~1 GB of
    /// torch/mlx wheels and it is regenerable (`VenvSetup` builds it from
    /// nothing), so two copies buy nothing and cost a gigabyte. A venv survives
    /// a same-volume rename for the way this app uses it — `bin/python` plus
    /// `-m mlx_audio.tts.generate` and `Resources/tts_worker.py`, verified in
    /// `LocalTTS.swift` and `TTSWorker.swift`, 2026-09-13. `pyvenv.cfg`'s
    /// absolute `home =` points at the BASE interpreter, not at the venv, and is
    /// unaffected; the `bin/python` symlink is absolute into that interpreter
    /// and is unaffected too. What a rename does break is the console scripts in
    /// `bin/` (`pip`, `python -m`-less entry points), whose shebang hard-codes
    /// the old absolute interpreter path — and this app invokes none of them. It
    /// is also always a same-volume rename: source and destination are siblings
    /// in one Application Support directory.
    ///
    /// **Why the decision rule is the marker and not "`…/Natter` is absent".**
    /// The latter is what plan §3 8.3 says, and it is order-dependent in a way
    /// that loses the migration silently: the flight recorder resolves
    /// `TraceConfig.defaultLegacyLogURL` and CREATES `…/Natter/engine-debug.log`
    /// at session start, which on a first launch can happen before any store
    /// asks for its file — after which "the directory is absent" is false
    /// forever and nothing is ever migrated. Keying on the marker instead, and
    /// never overwriting a destination that already exists, is idempotent,
    /// resumable after an interruption, and cannot clobber newer Natter data
    /// with older SpeechChat data.
    @discardableResult
    public func migrateFromLegacyFolderIfNeeded() -> MigrationOutcome {
        Self.migrationLock.withLock { _ in migrateLocked() }
    }

    private func migrateLocked() -> MigrationOutcome {
        let manager = FileManager.default
        if let flag = overrides[Self.noMigrateKey], !flag.isEmpty, flag != "0" {
            return .disabled
        }
        if manager.fileExists(atPath: migrationMarkerFile.path) { return .alreadyMigrated }
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: legacyDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else { return .nothingToMigrate }

        var copied: [String] = []
        var movedVenv = false
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)

            // The three overridable files are skipped when they ARE overridden:
            // a probe that pointed `NATTER_PERMISSIONS_FILE` at a temp file did
            // not ask for the user's standing rules to be put anywhere, and
            // writing the default copy beside it would be a file nobody wanted.
            // `engine-debug.log` answers to `TraceConfig`'s key, same reasoning.
            let skipped: Set<String> = Set(
                [
                    isRedirected(Self.conversationsFileKey) ? "conversations.json" : nil,
                    isRedirected(Self.preferencesFileKey) ? "preferences.json" : nil,
                    isRedirected(Self.permissionRulesFileKey) ? "tool-permissions.json" : nil,
                    isRedirected(TraceConfig.legacyLogOverrideKey) ? "engine-debug.log" : nil,
                ].compactMap { $0 })

            for name in Self.migratedFileNames where !skipped.contains(name) {
                if try copyIfAbsent(name, using: manager) { copied.append(name) }
            }
            // The traces directory is a tree, but `copyItem` handles that and
            // there is no per-file override to honour: ADR 0006's JSONL files
            // are addressed as a directory or not at all.
            if try copyIfAbsent(tracesDirectory.lastPathComponent, using: manager) {
                copied.append(tracesDirectory.lastPathComponent)
            }

            // Last, because it is the one irreversible step. An interruption
            // before here leaves the venv where it was and the marker unwritten,
            // so the next launch finishes the job; an interruption after here
            // costs at worst a re-provisioned venv, never any conversation.
            let legacyVenv = legacyDirectory.appendingPathComponent("venv", isDirectory: true)
            if manager.fileExists(atPath: legacyVenv.path),
               !manager.fileExists(atPath: venvDirectory.path) {
                try manager.moveItem(at: legacyVenv, to: venvDirectory)
                movedVenv = true
            }

            try writeMarker(using: manager)
        } catch {
            return .failed("\(error)")
        }
        return .migrated(copied: copied, movedVenv: movedVenv)
    }

    /// Copies `<legacyDirectory>/<name>` to `<directory>/<name>`, unless the
    /// source is missing or the destination already exists. Returns whether it
    /// copied. Never overwrites — that is what makes a resumed or re-run
    /// migration safe.
    private func copyIfAbsent(_ name: String, using manager: FileManager) throws -> Bool {
        let source = legacyDirectory.appendingPathComponent(name)
        let destination = directory.appendingPathComponent(name)
        guard manager.fileExists(atPath: source.path),
              !manager.fileExists(atPath: destination.path)
        else { return false }
        try manager.copyItem(at: source, to: destination)
        return true
    }

    /// `{ "from": "<old path>", "at": "<ISO date>" }`, sorted keys so the file a
    /// person opens reads the same way every time.
    private func writeMarker(using manager: FileManager) throws {
        struct Marker: Encodable {
            let from: String
            let at: String
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(
            Marker(from: legacyDirectory.path, at: ISO8601DateFormatter().string(from: Date())))
        try data.write(to: migrationMarkerFile, options: .atomic)
    }
}

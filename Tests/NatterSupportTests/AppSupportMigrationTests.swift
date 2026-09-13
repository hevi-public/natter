import Foundation
import NatterSupport
import Testing

/// PR 8.3: the one-time move of `~/Library/Application Support/SpeechChat` to
/// `…/Natter`. Every row runs against a temp directory standing in for
/// Application Support — the locator takes its base as an init parameter for
/// exactly this reason, and nothing here reads the process environment or goes
/// near the real `~/Library`.
///
/// What is worth asserting is not "it copies files": it is the three ways a
/// migration goes wrong. It can run twice and overwrite newer data with older;
/// it can delete the original before anyone has checked the copy; or it can fire
/// inside a probe that had redirected the very file being copied. Each has a row.
struct AppSupportMigrationTests {
    // MARK: - Fixtures

    private static let fileNames = [
        "conversations.json", "preferences.json", "tool-permissions.json", "engine-debug.log",
    ]

    /// A temp directory standing in for `~/Library/Application Support`, removed
    /// afterwards whether the body throws or not.
    private func withBase<T>(_ body: (URL) throws -> T) throws -> T {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("natter-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        return try body(base)
    }

    /// A populated `…/SpeechChat`: the four state files with distinguishable
    /// contents, a `traces/` tree, and a fake venv whose `bin/python` is a
    /// SYMLINK — the thing a naive copy-then-delete would silently turn into a
    /// regular file or a broken link.
    @discardableResult
    private func makeLegacyFolder(in base: URL, withVenv: Bool = true) throws -> URL {
        let manager = FileManager.default
        let legacy = base.appendingPathComponent("SpeechChat", isDirectory: true)
        try manager.createDirectory(at: legacy, withIntermediateDirectories: true)
        for name in Self.fileNames {
            try Data("contents of \(name)".utf8)
                .write(to: legacy.appendingPathComponent(name))
        }
        let traces = legacy.appendingPathComponent("traces/2026-09-13", isDirectory: true)
        try manager.createDirectory(at: traces, withIntermediateDirectories: true)
        try Data(#"{"kind":"tickAlive"}"#.utf8)
            .write(to: traces.appendingPathComponent("session.jsonl"))
        guard withVenv else { return legacy }
        let bin = legacy.appendingPathComponent("venv/bin", isDirectory: true)
        try manager.createDirectory(at: bin, withIntermediateDirectories: true)
        // Absolute, like a real venv's `bin/python` → the base interpreter, so it
        // keeps resolving after the rename. The assertion below is that it is
        // still a SYMLINK and still points at the same place.
        try manager.createSymbolicLink(
            atPath: bin.appendingPathComponent("python").path,
            withDestinationPath: "/usr/bin/true")
        try Data("home = /opt/homebrew/opt/python@3.12\n".utf8)
            .write(to: legacy.appendingPathComponent("venv/pyvenv.cfg"))
        return legacy
    }

    private func contents(of url: URL) throws -> Data {
        try Data(contentsOf: url)
    }

    private func modificationDates(under directory: URL) throws -> [String: Date] {
        let manager = FileManager.default
        var result: [String: Date] = [:]
        guard let walker = manager.enumerator(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return result
        }
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
            result[url.path] = values.contentModificationDate
        }
        return result
    }

    // MARK: - Rows

    @Test("a fresh install copies nothing and writes no marker")
    func freshInstallDoesNothing() throws {
        try withBase { base in
            let locator = AppSupportLocator(base: base)
            #expect(locator.migrateFromLegacyFolderIfNeeded() == .nothingToMigrate)
            // Not even the directory: a fresh install has no business being told
            // where it was migrated from, and a marker in a folder nothing moved
            // into is a puzzle for whoever opens it next.
            #expect(!FileManager.default.fileExists(atPath: locator.migrationMarkerFile.path))
            let entries = try FileManager.default.contentsOfDirectory(atPath: base.path)
            #expect(entries.isEmpty)
        }
    }

    @Test("the old folder's files are copied byte-identically and the venv is moved")
    func migratesEverything() throws {
        try withBase { base in
            let legacy = try makeLegacyFolder(in: base)
            let locator = AppSupportLocator(base: base)

            let outcome = locator.migrateFromLegacyFolderIfNeeded()
            #expect(outcome == .migrated(
                copied: Self.fileNames + ["traces"], movedVenv: true))

            for name in Self.fileNames {
                let new = locator.directory.appendingPathComponent(name)
                #expect(try contents(of: new) == Data("contents of \(name)".utf8))
                // COPIED, not moved (plan §4 item 5): a revert of 8.3, or the
                // previous build, must still find its data where it left it.
                #expect(try contents(of: legacy.appendingPathComponent(name))
                    == (try contents(of: new)))
            }
            let trace = locator.tracesDirectory
                .appendingPathComponent("2026-09-13/session.jsonl")
            #expect(try contents(of: trace) == Data(#"{"kind":"tickAlive"}"#.utf8))

            // The venv MOVED: gone from the old folder, present in the new one.
            #expect(!FileManager.default.fileExists(
                atPath: legacy.appendingPathComponent("venv").path))
            #expect(FileManager.default.fileExists(atPath: locator.venvDirectory.path))
        }
    }

    @Test("the moved venv's bin/python is still a symlink to the same interpreter")
    func venvSymlinkSurvivesTheMove() throws {
        // The property the move depends on, and the reason the app can get away
        // with a rename rather than a rebuild: `bin/python` is an absolute
        // symlink into the base interpreter, so the only thing a rename could
        // break — a shebang pinned to the old venv path — belongs to console
        // scripts this app never invokes (it runs `bin/python -m …` and
        // `bin/python tts_worker.py`).
        try withBase { base in
            try makeLegacyFolder(in: base)
            let locator = AppSupportLocator(base: base)
            locator.migrateFromLegacyFolderIfNeeded()

            let python = locator.venvDirectory.appendingPathComponent("bin/python").path
            let attributes = try FileManager.default.attributesOfItem(atPath: python)
            #expect(attributes[.type] as? FileAttributeType == .typeSymbolicLink)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: python)
                == "/usr/bin/true")
            // And it still resolves: the point of an absolute link.
            #expect(FileManager.default.isExecutableFile(atPath: python))
        }
    }

    @Test("the marker names the old folder and an ISO date")
    func markerContents() throws {
        try withBase { base in
            let legacy = try makeLegacyFolder(in: base)
            let locator = AppSupportLocator(base: base)
            locator.migrateFromLegacyFolderIfNeeded()

            let marker = try JSONSerialization.jsonObject(
                with: try contents(of: locator.migrationMarkerFile)) as? [String: String]
            #expect(marker?["from"] == legacy.path)
            let at = marker?["at"] ?? ""
            #expect(ISO8601DateFormatter().date(from: at) != nil, "not an ISO date: \(at)")
        }
    }

    @Test("a second run changes nothing at all")
    func secondRunIsANoOp() throws {
        try withBase { base in
            try makeLegacyFolder(in: base)
            let locator = AppSupportLocator(base: base)
            locator.migrateFromLegacyFolderIfNeeded()
            let before = try modificationDates(under: base)

            // Idempotence is the property that makes this safe to call on EVERY
            // path resolution, which is how it gets to be "on first launch"
            // without anything having to know which launch is the first.
            #expect(locator.migrateFromLegacyFolderIfNeeded() == .alreadyMigrated)
            #expect(locator.migrateFromLegacyFolderIfNeeded() == .alreadyMigrated)
            #expect(try modificationDates(under: base) == before)
        }
    }

    @Test("a second run cannot overwrite newer Natter data with older SpeechChat data")
    func neverOverwrites() throws {
        try withBase { base in
            let legacy = try makeLegacyFolder(in: base)
            let locator = AppSupportLocator(base: base)
            locator.migrateFromLegacyFolderIfNeeded()

            // Simulate a month of use after the migration, then a state where the
            // marker is gone (hand-deleted, or an interrupted first attempt) so
            // the migration runs again. It must not put the stale copy back.
            let live = locator.directory.appendingPathComponent("conversations.json")
            try Data("newer".utf8).write(to: live)
            try FileManager.default.removeItem(at: locator.migrationMarkerFile)

            let outcome = locator.migrateFromLegacyFolderIfNeeded()
            #expect(outcome == .migrated(copied: [], movedVenv: false))
            #expect(try contents(of: live) == Data("newer".utf8))
            #expect(try contents(of: legacy.appendingPathComponent("conversations.json"))
                == Data("contents of conversations.json".utf8))
        }
    }

    @Test("NATTER_NO_MIGRATE leaves both folders untouched")
    func escapeHatch() throws {
        try withBase { base in
            try makeLegacyFolder(in: base)
            let locator = AppSupportLocator(
                base: base, overrides: [AppSupportLocator.noMigrateKey: "1"])
            let before = try modificationDates(under: base)

            #expect(locator.migrateFromLegacyFolderIfNeeded() == .disabled)
            #expect(try modificationDates(under: base) == before)
            #expect(!FileManager.default.fileExists(atPath: locator.directory.path))
        }
    }

    @Test("NATTER_NO_MIGRATE=0 is not a switch-off")
    func escapeHatchNeedsARealValue() throws {
        // Otherwise a script that exports the variable as "0" to mean "no"
        // silently gets the opposite of the behaviour the rest of the project's
        // 0/1 flags give it.
        try withBase { base in
            try makeLegacyFolder(in: base, withVenv: false)
            let locator = AppSupportLocator(
                base: base, overrides: [AppSupportLocator.noMigrateKey: "0"])
            #expect(locator.migrateFromLegacyFolderIfNeeded()
                == .migrated(copied: Self.fileNames + ["traces"], movedVenv: false))
        }
    }

    @Test("a redirected file is not migrated, and its override is not written to", arguments: [
        (AppSupportLocator.conversationsFileKey, "conversations.json"),
        (AppSupportLocator.preferencesFileKey, "preferences.json"),
        (AppSupportLocator.permissionRulesFileKey, "tool-permissions.json"),
        (TraceConfig.legacyLogOverrideKey, "engine-debug.log"),
    ])
    func overriddenFilesAreLeftAlone(key: String, name: String) throws {
        // `scripts/verify-permission.sh` points NATTER_PERMISSIONS_FILE at a temp
        // file it expects to be absent; a migration that wrote the user's real
        // rules there would make the probe pass for the wrong reason, and one
        // that copied them to the default path beside it would leave a file
        // nobody asked for.
        try withBase { base in
            try makeLegacyFolder(in: base, withVenv: false)
            let redirect = base.appendingPathComponent("elsewhere.json")
            let locator = AppSupportLocator(base: base, overrides: [key: redirect.path])

            let outcome = locator.migrateFromLegacyFolderIfNeeded()
            let expected = Self.fileNames.filter { $0 != name } + ["traces"]
            #expect(outcome == .migrated(copied: expected, movedVenv: false))
            #expect(!FileManager.default.fileExists(atPath: redirect.path))
            #expect(!FileManager.default.fileExists(
                atPath: locator.directory.appendingPathComponent(name).path))
        }
    }

    @Test("the old directory is never deleted, and neither is anything in it")
    func nothingIsEverDeleted() throws {
        try withBase { base in
            let legacy = try makeLegacyFolder(in: base)
            let before = try modificationDates(under: legacy)
            let locator = AppSupportLocator(base: base)
            locator.migrateFromLegacyFolderIfNeeded()

            #expect(FileManager.default.fileExists(atPath: legacy.path))
            // Everything that was there is still there, except the venv, which
            // MOVED on purpose (~1 GB, regenerable) — and the plan says so.
            let after = try modificationDates(under: legacy)
            let vanished = Set(before.keys).subtracting(after.keys)
            #expect(vanished.allSatisfy { $0.contains("/venv") })
            for name in Self.fileNames {
                #expect(FileManager.default.fileExists(
                    atPath: legacy.appendingPathComponent(name).path))
            }
            #expect(FileManager.default.fileExists(
                atPath: legacy.appendingPathComponent("traces/2026-09-13/session.jsonl").path))
        }
    }

    @Test("an old folder with only some of the files migrates just those")
    func partialLegacyFolder() throws {
        // The realistic shape: a machine that never opened the settings sheet has
        // no preferences.json, and one that never approved a tool has no
        // tool-permissions.json. A missing source is not an error.
        try withBase { base in
            let legacy = base.appendingPathComponent("SpeechChat", isDirectory: true)
            try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: legacy.appendingPathComponent("conversations.json"))

            let locator = AppSupportLocator(base: base)
            #expect(locator.migrateFromLegacyFolderIfNeeded()
                == .migrated(copied: ["conversations.json"], movedVenv: false))
            #expect(FileManager.default.fileExists(atPath: locator.migrationMarkerFile.path))
        }
    }

    @Test("a legacy path that is a FILE rather than a directory is not migrated")
    func legacyPathIsNotADirectory() throws {
        // Defensive, and cheap: `copyItem` into a path whose parent is a regular
        // file throws, and a migration is the worst place to learn that at launch.
        try withBase { base in
            try Data("not a folder".utf8)
                .write(to: base.appendingPathComponent("SpeechChat"))
            let locator = AppSupportLocator(base: base)
            #expect(locator.migrateFromLegacyFolderIfNeeded() == .nothingToMigrate)
        }
    }
}

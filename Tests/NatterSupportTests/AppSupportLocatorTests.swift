import Foundation
import NatterSupport
import Testing

/// `AppSupportLocator` is the single owner of the Application Support folder
/// name and of the three file overrides (plan §1.1). What is worth pinning is
/// exactly that: the names, the override rule, and the fact that nothing here
/// reads the process environment on its own — every rule is a function of a
/// dictionary, which is what lets a test assert it without `setenv`.
struct AppSupportLocatorTests {
    /// The Application Support directory's stand-in: the locator takes the BASE
    /// and appends its own folder name, so the name under test is the type's and
    /// not the test's (PR 8.3 — before it, the test handed in the folder itself
    /// and could not have noticed a wrong folder name at all).
    private static let base = URL(fileURLWithPath: "/tmp/app-support-locator", isDirectory: true)
    private static let directory = base.appendingPathComponent("Natter", isDirectory: true)

    private static func locator(_ environment: [String: String] = [:]) -> AppSupportLocator {
        AppSupportLocator(base: base, overrides: environment)
    }

    @Test("with no overrides, every file sits in the one directory under its own name")
    func defaultNames() {
        let locator = Self.locator()
        #expect(locator.conversationsFile.path == "/tmp/app-support-locator/Natter/conversations.json")
        #expect(locator.preferencesFile.path == "/tmp/app-support-locator/Natter/preferences.json")
        #expect(locator.permissionRulesFile.path == "/tmp/app-support-locator/Natter/tool-permissions.json")
        #expect(locator.legacyTraceLogFile.path == "/tmp/app-support-locator/Natter/engine-debug.log")
        #expect(locator.speechTimingFile.path == "/tmp/app-support-locator/Natter/speech-timing.jsonl")
        #expect(locator.venvDirectory.path == "/tmp/app-support-locator/Natter/venv")
        #expect(locator.sessionNotesFile.path == "/tmp/app-support-locator/Natter/session-notes.json")
    }

    @Test("each of the file keys redirects its own file and nothing else", arguments: [
        (AppSupportLocator.conversationsFileKey, "conversations.json"),
        (AppSupportLocator.preferencesFileKey, "preferences.json"),
        (AppSupportLocator.permissionRulesFileKey, "tool-permissions.json"),
        (AppSupportLocator.sessionNotesFileKey, "session-notes.json"),
    ])
    func overrideIsPerFile(key: String, defaultName: String) {
        let locator = Self.locator([key: "/elsewhere/redirected.json"])
        let paths = [
            locator.conversationsFile, locator.preferencesFile, locator.permissionRulesFile,
            locator.sessionNotesFile,
        ].map(\.path)
        #expect(paths.filter { $0 == "/elsewhere/redirected.json" }.count == 1)
        #expect(!paths.contains("/tmp/app-support-locator/Natter/" + defaultName))
    }

    /// The rule each store carried separately before PR 7.4: an empty override
    /// is not a path, and treating it as one wrote to "".
    @Test("an override set to the empty string is ignored, not treated as a path")
    func emptyOverrideIgnored() {
        let locator = Self.locator([
            AppSupportLocator.conversationsFileKey: "",
            AppSupportLocator.preferencesFileKey: "",
            AppSupportLocator.permissionRulesFileKey: "",
            AppSupportLocator.sessionNotesFileKey: "",
        ])
        #expect(locator.conversationsFile.path == "/tmp/app-support-locator/Natter/conversations.json")
        #expect(locator.preferencesFile.path == "/tmp/app-support-locator/Natter/preferences.json")
        #expect(locator.permissionRulesFile.path == "/tmp/app-support-locator/Natter/tool-permissions.json")
        #expect(locator.sessionNotesFile.path == "/tmp/app-support-locator/Natter/session-notes.json")
    }

    /// The venv and the trace log are paths, not overridable files, here: the
    /// venv is a directory of installed wheels and the log's own override
    /// (`NATTER_DEBUG_LOG`) belongs to `TraceConfig` with the rest of the
    /// tracing rules. A file-override key must not move either by accident.
    @Test("the venv and the default trace log ignore the three file overrides")
    func unredirectedPaths() {
        let locator = Self.locator([
            AppSupportLocator.conversationsFileKey: "/elsewhere/a.json",
            AppSupportLocator.preferencesFileKey: "/elsewhere/b.json",
            AppSupportLocator.permissionRulesFileKey: "/elsewhere/c.json",
            "NATTER_DEBUG_LOG": "/elsewhere/d.log",
        ])
        #expect(locator.legacyTraceLogFile.path == "/tmp/app-support-locator/Natter/engine-debug.log")
        #expect(locator.venvDirectory.path == "/tmp/app-support-locator/Natter/venv")
    }

    /// PR 8.3 renamed this folder, and the point of one owner is that it was one
    /// edit. Pinned so a second spelling cannot reappear quietly — and so can the
    /// OLD name, which the migration still has to find for one release.
    @Test("the folder name is Natter and lives in exactly one place")
    func folderName() {
        #expect(AppSupportLocator.folderName == "Natter")
        #expect(AppSupportLocator.legacyFolderName == "SpeechChat")
        #expect(AppSupportLocator.userDomainDirectory.lastPathComponent == "Natter")
        #expect(AppSupportLocator.userDomainBase.path.hasSuffix("Application Support"))
        #expect(
            AppSupportLocator.userDomainDirectory.deletingLastPathComponent()
                == AppSupportLocator.userDomainBase)
    }

    /// `TraceConfig.defaultLegacyLogURL` is the locator's `legacyTraceLogFile`
    /// since PR 7.4; the probe scripts read that path when they do not override
    /// it, so the two must not drift.
    @Test("TraceConfig's default prose log is the locator's trace log path")
    func traceConfigAgrees() {
        #expect(
            TraceConfig.defaultLegacyLogURL
                == AppSupportLocator(base: AppSupportLocator.userDomainBase)
                    .legacyTraceLogFile)
        #expect(TraceConfig.fromEnvironment([:]).legacyLogURL == TraceConfig.defaultLegacyLogURL)
    }
}

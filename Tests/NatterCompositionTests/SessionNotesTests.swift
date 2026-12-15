import Foundation
@testable import NatterApp
import NatterSupport
import Testing

// `session-notes.json` is read by a program natter does not own: the owner's
// Claude Code Stop hook (NatterApp README, "Session notes"). These tests pin
// the parts of the file that reader depends on, and the one rule that keeps
// natter from silently turning the hook off: no file is written until the user
// actually chooses or clears a folder.

struct SessionNotesSettingsCodingTests {
    private func json(_ settings: SessionNotesSettings) throws -> [String: Any] {
        let data = try JSONEncoder().encode(settings)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("the file names the vault and the daily folder under the keys the hook reads")
    func keysTheHookReads() throws {
        let object = try json(SessionNotesSettings(vault: "/v", dailyFolder: "Daily"))
        #expect(object["vault"] as? String == "/v")
        #expect(object["dailyFolder"] as? String == "Daily")
    }

    @Test("logging off is written as an explicit null vault, never as a missing key")
    func offIsAnExplicitNull() throws {
        let object = try json(SessionNotesSettings(vault: nil))
        #expect(object.keys.contains("vault"))
        #expect(object["vault"] is NSNull)
    }

    @Test("an unreadable daily folder costs only itself, not the vault")
    func tolerantFieldByField() throws {
        let data = Data(#"{"vault": "/v", "dailyFolder": 42}"#.utf8)
        let settings = try JSONDecoder().decode(SessionNotesSettings.self, from: data)
        #expect(settings == SessionNotesSettings(vault: "/v", dailyFolder: "Daily"))
    }

    @Test("the daily folder always stays inside the vault", arguments: [
        ("Daily", "Daily"), ("  Work / Daily/ ", "Work/Daily"), ("/abs/path", "abs/path"),
        ("../../etc", "etc"), ("", "Daily"), ("./..", "Daily"),
    ])
    func dailyFolderNormalised(raw: String, expected: String) {
        #expect(SessionNotesSettings.normalizedDailyFolder(raw) == expected)
        #expect(SessionNotesSettings(vault: "/v", dailyFolder: raw).dailyFolder == expected)
    }
}

struct SessionNotesApplyTests {
    @Test("applying a sheet that never had a folder and still has none writes nothing")
    func untouchedWritesNothing() {
        #expect(SettingsSheet.appliedSessionNotes(initial: nil, vault: nil, dailyFolder: "Daily") == nil)
        #expect(SettingsSheet.appliedSessionNotes(initial: nil, vault: nil, dailyFolder: "Other") == nil)
    }

    @Test("choosing a folder hands it back with the daily folder normalised")
    func chosenFolder() {
        #expect(
            SettingsSheet.appliedSessionNotes(initial: nil, vault: "/v", dailyFolder: "Work/")
                == SessionNotesSettings(vault: "/v", dailyFolder: "Work"))
    }

    @Test("clearing a folder that was saved hands back off, not 'leave it'")
    func clearedIsOff() {
        let saved = SessionNotesSettings(vault: "/v")
        #expect(
            SettingsSheet.appliedSessionNotes(initial: saved, vault: nil, dailyFolder: "Daily")
                == SessionNotesSettings(vault: nil))
    }
}

@MainActor
struct AppModelSessionNotesTests {
    @Test("with no file, the model reports 'not asked' and applying nothing creates no file")
    func noFileStaysNoFile() async {
        let support = TempAppSupport()
        let file = support.locator.sessionNotesFile
        await support.withModel { model, _ in
            #expect(model.sessionNotes == nil)
            model.setSessionNotes(nil)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test("a chosen folder is saved to session-notes.json in the given folder and read back by the next model")
    func savedAndReloaded() async {
        let support = TempAppSupport()
        let file = support.locator.sessionNotesFile
        let chosen = SessionNotesSettings(vault: "/tmp/vault-\(UUID().uuidString)", dailyFolder: "Journal")
        await support.withModel { model, _ in
            model.setSessionNotes(chosen)
            #expect(model.sessionNotes == chosen)
            #expect(SessionNotesStore(fileURL: file).load() == chosen)
            let (next, _) = support.makeModel()
            #expect(next.sessionNotes == chosen)
            next.flushStoreNow()
        }
    }

    @Test("applying the value already saved does not rewrite the file")
    func unchangedIsNotRewritten() async throws {
        let support = TempAppSupport()
        let file = support.locator.sessionNotesFile
        let chosen = SessionNotesSettings(vault: "/v")
        SessionNotesStore(fileURL: file).save(chosen)
        await support.withModel { model, _ in
            try? FileManager.default.removeItem(at: file)
            model.setSessionNotes(chosen)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            model.setSessionNotes(SessionNotesSettings(vault: nil))
            let written = SessionNotesStore(fileURL: file).load()
            #expect(written == SessionNotesSettings(vault: nil))
        }
    }
}

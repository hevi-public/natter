import Foundation
import Testing
@testable import NatterApp
import NatterClient
import NatterPersistence

/// `AppModel.init` loads the chat list and the preferences, may save the
/// preferences at once (ADR 0011's seed), and schedules a debounced save of the
/// chat list. Until 2026-09-24 a test could inject only the permission store,
/// so every `AppModel` built under test read the developer's real
/// `conversations.json` and could write it back a second later (noted in natter
/// PR #176). These tests pin that a model built over `TempAppSupport` reads from
/// and writes to that folder and nothing else.
///
/// What they cannot do is watch the real folder for writes that did not
/// happen: the owner's own Natter build may be writing there during the run, so
/// such a check would fail for reasons that have nothing to do with the test.
/// The guarantee rests on construction instead. `AppModel` holds one store per
/// file, each keeps the URL it was built with, and a store passed to `init`
/// means that store's default — `AppSupportLocator.fromProcessEnvironment()`,
/// the one path to the real folder — is never evaluated. So reading the seeded
/// values back, and finding the debounced write in the temp folder, shows
/// which file each store is.
@MainActor
struct AppModelStoreLocationTests {
    @Test("a model reads its conversations and its preferences from the folder it was given")
    func readsFromTheGivenFolder() async throws {
        let support = TempAppSupport()
        // Values the real files cannot hold: a fresh id and a made-up voice.
        let seeded = Conversation(title: "seeded \(UUID().uuidString)")
        ChatStore(fileURL: support.locator.conversationsFile).saveNow([seeded])
        let voice = "voice-\(UUID().uuidString)"
        var audio = ClientAudioConfig()
        audio.ttsVoice = voice
        PreferencesStore(fileURL: support.locator.preferencesFile)
            .save(AppPreferences(defaultModel: "haiku", audio: audio))

        await support.withModel { model, _ in
            #expect(model.conversations.map(\.id) == [seeded.id])
            #expect(model.preferences.audio?.ttsVoice == voice)
            #expect(model.preferences.defaultModel == "haiku")
        }
    }

    @Test("the chat list init saves after its debounce lands in the given folder, and nothing else is written")
    func writesOnlyToTheGivenFolder() async throws {
        let support = TempAppSupport()
        let conversationsFile = support.locator.conversationsFile

        try await support.withModel { model, _ in
            // An empty folder: init starts one fresh conversation, seeds the
            // preferences' audio block (saved at once) and schedules the chat
            // list's save, which is the write this test waits for. 1 s debounce.
            let deadline = Date().addingTimeInterval(10)
            while !FileManager.default.fileExists(atPath: conversationsFile.path),
                  Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }

            #expect(support.filesWritten() == ["Natter/conversations.json", "Natter/preferences.json"])
            let saved = ChatStore(fileURL: conversationsFile).load()
            #expect(saved.map(\.id) == model.conversations.map(\.id))
            #expect(saved.count == 1)
            let prefs = PreferencesStore(fileURL: support.locator.preferencesFile).load()
            #expect(prefs.audio != nil)
        }
    }
}

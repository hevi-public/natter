import Foundation
import NatterAudio
import NatterPersistence
import NatterSpeech
import NatterSupport
import NatterTestSupport
import NatterTrace
import Synchronization
import Testing
@testable import NatterApp
import NatterClient
@testable import NatterComposition
import NatterProtocol

/// natter#22: "per-chat model selection doesn't persist across app restart".
///
/// Walks the whole path a model choice takes, using the same calls `AppModel`
/// makes at each step (read in `AppModel.swift` and `QuickConfigBar.swift`,
/// 2026-09-24):
///
///  1. **select** — the quick picker's binding stores `nil` for the row that is
///     the default and the id otherwise, and `applyToSelectedChat` writes the
///     per-conversation half onto the record with `Conversation.store(conversation:)`;
///  2. **persist** — `updateConversation` schedules a debounced `ChatStore` write
///     and every quit path flushes it with `saveNow` (`AppModel.flushStoreNow`);
///  3. **relaunch** — a FRESH `ChatStore` over the same file loads the list, and
///     `AppModel.engineConfig(for:base:)` builds the engine's config from
///     `ConversationConfigRecord.normalizedConversation`, which is what
///     `makeConfig(audio:)` returns;
///  4. **launch** — `VoiceSession.start()` hands that config to the harness
///     factory, whose `model` becomes `claude --model` (`PipelineBackends.live`;
///     the argv itself is pinned by `LaunchArgumentsTests`).
///
/// Since `TempAppSupport` (PR #180) an `AppModel` can be built over a temp folder,
/// so `relaunchedAppModelShowsThePick` also drives steps 1–3 through `AppModel`
/// itself and reads the pick back the way the quick picker does.
///
/// Not exercised: `AppModel.engineReadyConfig`'s `nil → preferences.defaultModel`
/// substitution, which is private and a no-op for a pinned model, and the launch
/// from `AppModel`: it builds its engine with the live backends, so the harness
/// config it would start with cannot be captured without starting `claude`.
struct ChatModelPersistsTests {
    /// Every harness launch's `model`, in order.
    private final class Launches: Sendable {
        private let models = Mutex<[String?]>([])
        var launched: [String?] { models.withLock { $0 } }

        var backends: PipelineBackends {
            PipelineBackends(
                microphoneAuthorization: {},
                provisionsLocalVoices: false,
                speechSource: { _ in NullSpeechSource() },
                audio: { NullAudioBackend() },
                harness: { [self] config in
                    models.withLock { $0.append(config.model) }
                    return ScriptedHarness { _, turn in
                        turn == 0 ? [.ready(session: "S1", model: config.model ?? "default")] : []
                    }
                },
                synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: 0.05) })
        }
    }

    /// The quick picker's setter, as `QuickConfigBar.modelBinding` spells it: the
    /// row that IS the default stores nil, so the chat keeps following it.
    private func pick(_ id: String, default defaultModel: String, on convo: inout Conversation) {
        var conversation = convo.configSnapshot?.normalizedConversation ?? ConversationConfig()
        conversation.model = id == defaultModel ? nil : id
        convo.store(conversation: conversation)
    }

    /// Save through one store, load through a new one — what a quit and a
    /// relaunch do to `conversations.json`.
    @MainActor
    private func relaunch(_ conversations: [Conversation]) -> [Conversation] {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-model-persists-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let before = ChatStore(fileURL: url)
        before.scheduleSave(conversations)
        before.saveNow(conversations)
        return ChatStore(fileURL: url).load()
    }

    /// What the engine for this record is started with, and what the harness saw.
    private func launchedModel(for convo: Conversation) async throws -> String? {
        let record = try #require(convo.configSnapshot)
        var config = record.makeConfig(audio: ClientAudioConfig())
        config.auditoryCues = false        // no NSSound in a test process
        let launches = Launches()
        let engine = VoiceSession(
            config: config, clock: ManualClock(), tickSource: ManualTickSource(),
            backends: launches.backends, traceSinks: [InMemorySink()])
        await engine.start()
        _ = await engine.stop()
        #expect(launches.launched.count == 1)
        return try #require(launches.launched.first)
    }

    @Test("a chat set to a non-default model starts on that model after a relaunch")
    func pinnedModelSurvivesRelaunch() async throws {
        var chat = Conversation(configSnapshot: ConversationConfigRecord(conversation: ConversationConfig()))
        pick("fable", default: ModelCatalog.fallbackDefault, on: &chat)
        let other = Conversation()

        let loaded = await relaunch([chat, other])
        let restored = try #require(loaded.first { $0.id == chat.id })
        #expect(restored.configSnapshot?.conversation.model == "fable")
        #expect(restored.configSnapshot?.normalizedConversation.model == "fable")
        #expect(try await launchedModel(for: restored) == "fable")
    }

    @Test("every catalog model a chat can be set to survives a relaunch", arguments: ModelCatalog.all.map(\.id))
    func everyCatalogModelSurvivesRelaunch(_ id: String) async throws {
        // A default the picked row is not, so the pick is an explicit pin.
        let defaultModel = ModelCatalog.all.first { $0.id != id }!.id
        var chat = Conversation(configSnapshot: ConversationConfigRecord(conversation: ConversationConfig()))
        pick(id, default: defaultModel, on: &chat)

        let restored = try #require(await relaunch([chat]).first)
        #expect(try await launchedModel(for: restored) == id)
    }

    @Test("a chat never set to a model stores no model, so it follows the default after a relaunch")
    func unpinnedChatFollowsDefault() async throws {
        var chat = Conversation(configSnapshot: ConversationConfigRecord(conversation: ConversationConfig()))
        pick(ModelCatalog.fallbackDefault, default: ModelCatalog.fallbackDefault, on: &chat)

        let restored = try #require(await relaunch([chat]).first)
        #expect(restored.configSnapshot?.conversation.model == nil)
        // nil reaches the engine as "not pinned"; `AppModel.engineReadyConfig`
        // resolves it against the app default at construction.
        #expect(try await launchedModel(for: restored) == nil)
    }

    @Test("changing a pinned chat's model persists the latest choice, not the first")
    func latestPickWins() async throws {
        var chat = Conversation(configSnapshot: ConversationConfigRecord(conversation: ConversationConfig()))
        pick("fable", default: "sonnet", on: &chat)
        pick("haiku", default: "sonnet", on: &chat)

        let restored = try #require(await relaunch([chat]).first)
        #expect(try await launchedModel(for: restored) == "haiku")
    }

    @Test("a model picked through AppModel is the one a relaunched AppModel shows for that chat")
    @MainActor
    func relaunchedAppModelShowsThePick() async throws {
        let support = TempAppSupport()
        // A default the pick is not, so the pick is stored as a pin.
        PreferencesStore(fileURL: support.locator.preferencesFile)
            .save(AppPreferences(defaultModel: "haiku"))

        try await support.withModel { first, _ in
            let chat = try #require(first.selectedConversationID)
            let unpicked = first.engine
            // `QuickConfigBar.modelBinding`'s setter.
            var cfg = first.effectiveConfig
            cfg.model = "fable"
            first.applyToSelectedChat(cfg)
            // The rebuild is queued on the lifecycle chain. Let it finish before the
            // flush, so nothing it does lands after the folder is removed. ~1s cap.
            for _ in 0..<200 where first.engine === unpicked {
                try? await Task.sleep(for: .milliseconds(5))
            }
            first.flushStoreNow()   // what every quit path does

            let (relaunched, _) = support.makeModel()
            defer { relaunched.flushStoreNow() }
            #expect(relaunched.selectedConversationID == chat)
            #expect(relaunched.selectedConversation?.configSnapshot?.conversation.model == "fable")
            // `QuickConfigBar.modelBinding`'s getter: what the picker shows.
            #expect((relaunched.effectiveConfig.model ?? relaunched.preferences.defaultModel) == "fable")
        }
    }
}

import Foundation
import Combine
import SpeechChatCore

/// Owns the conversation list and the single live `ChatEngine` for whichever
/// conversation is currently selected. Switching selection stops the old
/// engine and creates a new one, resuming the claude session (if any) and
/// pre-populating the transcript from what was persisted.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var conversations: [Conversation] = []
    @Published private(set) var selectedConversationID: UUID?
    @Published private(set) var engine: ChatEngine?
    /// The engine's MainActor mirror — the only thing views observe. Always
    /// assigned in the same synchronous stretch as `engine`; the pair must
    /// never be updated independently. (G8)
    @Published private(set) var viewModel: EngineViewModel?

    /// Base config used for brand-new conversations and as the settings
    /// sheet's starting point; conversations with their own `configSnapshot`
    /// override it when their engine is created.
    @Published private(set) var config: ChatConfig

    private let store: ChatStore
    private var transcriptSink: AnyCancellable?
    private var sessionIDSink: AnyCancellable?
    /// AirPods stem / media-key routing for gated mic modes. Activated while
    /// the engine runs with a non-open mic mode, released otherwise.
    private let stemControl = StemControl()
    /// EXPERIMENT: keeps the suppressed event loop turning while a
    /// conversation runs (see EventLoopWaker). Delete after bundling.
    private let waker = EventLoopWaker()
    /// Mic mode of the config the live engine was built with (ChatEngine
    /// doesn't expose its config).
    private(set) var currentMicMode: MicMode = .open

    /// Suppresses the store-write that a freshly-bound `$transcript` sink
    /// fires immediately (Combine replays the current value to a new
    /// subscriber) so restoring a conversation doesn't re-save it right away.
    private var isRestoring = false

    /// Conversations for display, most recently updated first.
    var sortedConversations: [Conversation] {
        conversations.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The config the settings sheet should present: the selected
    /// conversation's own `configSnapshot` when it has one (i.e. what its
    /// engine is actually running with), otherwise the base config. Using the
    /// bare `config` here would show stale values after switching to a
    /// conversation with per-chat settings — and Apply would then silently
    /// overwrite them.
    var effectiveConfig: ChatConfig {
        guard let id = selectedConversationID,
              let convo = conversations.first(where: { $0.id == id }),
              let snapshot = convo.configSnapshot else {
            return config
        }
        return snapshot.makeConfig()
    }

    init(config: ChatConfig = ChatConfig()) {
        self.config = config
        let store = ChatStore()
        self.store = store

        var loaded = store.load()
        if loaded.isEmpty {
            loaded = [Conversation()]
        }
        self.conversations = loaded

        let initial = loaded[0]
        selectedConversationID = initial.id
        let initialConfig = Self.engineConfig(for: initial, base: config)
        let (newEngine, newVM) = ChatEngine.make(config: initialConfig, restoredTranscript: initial.turns)
        engine = newEngine
        viewModel = newVM
        currentMicMode = initialConfig.micMode

        isRestoring = true
        bindEngine(to: initial.id)
        isRestoring = false

        store.scheduleSave(conversations)
    }

    // MARK: - Engine lifecycle

    func start() {
        guard let engine else { return }
        if currentMicMode != .open {
            stemControl.activate { [weak self] in self?.engine?.micToggle() }
        }
        // Waker delivery stats land in the engine's flight recorder so the
        // freeze forensics stay on one timeline.
        waker.onStats = { line in
            Task { @MainActor [weak self] in self?.engine?.noteExternal(line) }
        }
        waker.start()
        Task { await engine.start() }
    }

    /// ChatView's event monitor proves waker-event delivery through here.
    func noteWakerReceived() {
        waker.noteReceived()
    }

    func stop() {
        waker.stop()
        stemControl.deactivate()
        if let engine { Task { _ = await engine.stop() } }  // TEMP step-2 shim — replaced in step 3
    }

    /// Cleanup at app quit: stops the engine (shutting down the persistent
    /// claude/TTS subprocesses so they aren't orphaned) and flushes any
    /// debounced store write so the last transcript/session-id update isn't
    /// lost to the ~1s save window. Called from
    /// `AppDelegate.applicationWillTerminate`.
    func prepareForTermination() {
        waker.stop()
        stemControl.deactivate()
        if let engine { Task { _ = await engine.stop() } }  // TEMP: cannot block; step 3 moves this
        store.saveNow(conversations)                        // to applicationShouldTerminate
    }

    /// Settings sheet Apply: the new config becomes the global base (used by
    /// new conversations) and is applied to the selected conversation.
    func apply(config newConfig: ChatConfig) {
        config = newConfig
        applyToSelectedChat(newConfig)
    }

    /// Stops the current engine and replaces it with a fresh one built from
    /// `newConfig`, preserving the selected conversation's session/transcript
    /// and restarting the engine if it was running. Leaves the global base
    /// config untouched — used by the per-chat quick selectors.
    func applyToSelectedChat(_ newConfig: ChatConfig) {
        guard let id = selectedConversationID,
              let convo = conversations.first(where: { $0.id == id }) else {
            return
        }

        let wasRunning: Bool
        switch viewModel?.status {  // TEMP mirror read — step 3 replaces with desiredRunning intent
        case .none, .idle, .failed: wasRunning = false
        default: wasRunning = true
        }

        transcriptSink?.cancel()
        sessionIDSink?.cancel()
        waker.stop()
        stemControl.deactivate()
        // Recognized-but-unsent speech lives only in the engine; stop()
        // destroys it. Carry it into the replacement engine so a mid-utterance
        // settings tweak doesn't eat the user's words (audit finding).
        let pendingSpeech = viewModel?.pendingSpeechText  // TEMP mirror read — step 3 uses EngineFinalState
        if let old = engine { Task { _ = await old.stop() } }  // TEMP: unordered vs start() — step 3 serializes

        var cfg = newConfig
        cfg.resumeSessionID = convo.claudeSessionID
        let (newEngine, newVM) = ChatEngine.make(
            config: Self.withDefaultWorkspace(cfg),
            restoredTranscript: convo.turns,
            restoredPendingSpeech: pendingSpeech
        )
        engine = newEngine
        viewModel = newVM
        currentMicMode = cfg.micMode

        isRestoring = true
        bindEngine(to: id)
        isRestoring = false

        updateConversation(id) { $0.configSnapshot = ConversationConfigSnapshot(newConfig) }

        if wasRunning { start() }
    }

    // MARK: - Conversation management

    /// Creates a new empty conversation and selects it (engine gets no
    /// resumeSessionID, so claude starts a fresh session).
    func newConversation() {
        let convo = Conversation()
        conversations.insert(convo, at: 0)
        store.scheduleSave(conversations)
        select(convo.id)
    }

    /// Selects a conversation (or clears the selection when `id` is `nil` or
    /// unknown), discarding the old engine and creating a new one resumed
    /// from the conversation's stored session id and transcript.
    func select(_ id: UUID?) {
        guard id != selectedConversationID else { return }

        transcriptSink?.cancel()
        sessionIDSink?.cancel()
        waker.stop()
        // Switching conversations can't carry unsent speech forward (it
        // belongs to the OLD chat) — preserve it visibly there instead of
        // silently destroying it (audit finding). After the sink cancel, so
        // the stopping engine's last transcript write can't overwrite it.
        if let pendingSpeech = viewModel?.pendingSpeechText, let oldID = selectedConversationID {  // TEMP
            updateConversation(oldID) { convo in
                convo.turns.append(ChatTurn(
                    id: UUID(), role: .notice,
                    text: "[unsent speech: \(pendingSpeech)]", isComplete: true
                ))
            }
        }
        stemControl.deactivate()
        if let old = engine { Task { _ = await old.stop() } }  // TEMP

        guard let id, let convo = conversations.first(where: { $0.id == id }) else {
            engine = nil
            viewModel = nil
            selectedConversationID = nil
            return
        }

        let engineConfig = Self.engineConfig(for: convo, base: config)
        let (newEngine, newVM) = ChatEngine.make(config: engineConfig, restoredTranscript: convo.turns)
        engine = newEngine
        viewModel = newVM
        currentMicMode = engineConfig.micMode
        selectedConversationID = id

        isRestoring = true
        bindEngine(to: id)
        isRestoring = false
    }

    /// Deletes a conversation, stopping its engine first if it's the
    /// selected one, then falls back to another conversation if available.
    func delete(_ id: UUID) {
        if id == selectedConversationID {
            transcriptSink?.cancel()
            sessionIDSink?.cancel()
            waker.stop()
            stemControl.deactivate()
            if let old = engine { Task { _ = await old.stop() } }  // TEMP
            engine = nil
            viewModel = nil
            selectedConversationID = nil
        }

        conversations.removeAll { $0.id == id }
        store.scheduleSave(conversations)

        if selectedConversationID == nil, let next = sortedConversations.first {
            select(next.id)
        }
    }

    // MARK: - Engine <-> store binding

    private func bindEngine(to conversationID: UUID) {
        guard let viewModel else { return }

        transcriptSink = viewModel.$transcript
            .sink { [weak self] turns in
                guard let self, !self.isRestoring else { return }
                self.updateConversation(conversationID) { convo in
                    convo.turns = turns
                    convo.updatedAt = Date()
                    if convo.title.isEmpty,
                       let firstUser = turns.first(where: { $0.role == .user }) {
                        let trimmed = firstUser.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            convo.title = String(trimmed.prefix(40))
                        }
                    }
                }
            }

        sessionIDSink = viewModel.$claudeSessionID
            .compactMap { $0 }
            .sink { [weak self] sessionID in
                guard let self else { return }
                self.updateConversation(conversationID) { $0.claudeSessionID = sessionID }
            }
    }

    private func updateConversation(_ id: UUID, mutate: (inout Conversation) -> Void) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        mutate(&conversations[index])
        store.scheduleSave(conversations)
    }

    private static func engineConfig(for conversation: Conversation, base: ChatConfig) -> ChatConfig {
        var cfg = conversation.configSnapshot?.makeConfig() ?? base
        cfg.resumeSessionID = conversation.claudeSessionID
        return withDefaultWorkspace(cfg)
    }

    /// The claude subprocess keys its session store to its working
    /// directory. `swift run` sessions inherited the project root; the
    /// BUNDLED app launched via `open` starts at "/" — resuming any
    /// existing conversation there died instantly ("exit status 1" a
    /// second after start, field report). When the user hasn't chosen a
    /// workspace, pin claude's cwd to the project root (walk up from the
    /// executable, past dist/SpeechChat.app, to Package.swift), falling
    /// back to the user's home. Applied to the ENGINE's config only —
    /// the stored per-chat snapshot still shows "no workspace chosen".
    static func withDefaultWorkspace(_ config: ChatConfig) -> ChatConfig {
        guard config.workspaceDirectory == nil else { return config }
        var cfg = config
        var dir = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
            .deletingLastPathComponent()
        for _ in 0..<6 {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) {
                cfg.workspaceDirectory = dir.path
                return cfg
            }
            dir.deleteLastPathComponent()
        }
        cfg.workspaceDirectory = NSHomeDirectory()
        return cfg
    }
}

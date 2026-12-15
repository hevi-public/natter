import Foundation
import Combine
import os
import NatterPersistence
import NatterAgent
import NatterApprovals
import NatterCanvas
import NatterClient
import NatterComposition
import NatterProtocol
import NatterSupport

/// Owns the conversation list and the single live `VoiceSession` for whichever
/// conversation is currently selected. Switching selection stops the old
/// engine and creates a new one, resuming the claude session (if any) and
/// pre-populating the transcript from what was persisted.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var conversations: [Conversation] = []
    @Published private(set) var selectedConversationID: UUID?
    @Published private(set) var engine: VoiceSession?
    /// The engine's MainActor mirror — the only thing views observe. Always
    /// assigned in the same synchronous stretch as `engine`; the pair must
    /// never be updated independently. (G8)
    @Published private(set) var viewModel: ConversationViewModel?

    /// True while a chat-name field holds focus (a sidebar row, or the
    /// in-chat title header). Purely a UI signal — the only such state on
    /// this model — but it has to live where BOTH the sidebar and ChatView's
    /// NSEvent key monitor can see it, and that monitor already resolves
    /// everything through the model because it outlives engine swaps.
    /// Without it, a Space typed into a rename field is eaten by the talk
    /// key / Send Now shortcut instead of reaching the field. (handleSpaceKey)
    @Published var isRenamingChat = false

    /// The find bars of the chats on screen (natter#244), for the Edit menu's
    /// Find commands: each `ChatView` registers its bar while it is on screen.
    /// More than one chat can be (File ▸ New Window opens another window over the
    /// same model), and the commands must reach the one in the key window, so
    /// this is a list and not a single reference. Weak, and not published: a chat
    /// owns its bar and nothing renders this.
    ///
    /// Why the commands reach a chat through the model and not through a
    /// focused scene object, which was the first design. Built and run in a
    /// scratch harness (2026-10-10, macOS 27.0.1, key events sent with
    /// `NSApp.sendEvent`, not typed): the Commands body did see the object, but
    /// the menu item's enabled state and its action stayed as they were when the
    /// item was made, until something asked the menu's delegate for
    /// `menuNeedsUpdate` (opening the menu does). So ⌘F, cold, did nothing, and
    /// an action that read the object found nil. Items that act on this model
    /// have the shape `Toggle Barge-in` and `Show Display` already have, and
    /// the same ⌘F, cold, opened the bar.
    private var chatFinds: [WeakFind] = []

    private struct WeakFind {
        weak var find: TranscriptFind?
    }

    func register(find: TranscriptFind) {
        chatFinds.removeAll { $0.find == nil || $0.find === find }
        chatFinds.append(WeakFind(find: find))
    }

    func unregister(find: TranscriptFind) {
        chatFinds.removeAll { $0.find == nil || $0.find === find }
    }

    /// The find bar the Find commands act on: that of the chat whose window is
    /// the key window. With the Display window or a sheet in front, there is
    /// none and ⌘F does nothing, rather than open a bar nobody can see.
    var keyChatFind: TranscriptFind? {
        chatFinds.lazy.compactMap(\.find).first { $0.isInKeyWindow }
    }

    /// Base config used for brand-new conversations and as the settings
    /// sheet's starting point; conversations with their own `configSnapshot`
    /// override it when their engine is created.
    ///
    /// Only its `conversation` half is load-bearing since ADR 0011: the `audio`
    /// half is always overridden from `preferences` by `effectiveConfig` and
    /// `engineConfig(for:base:)`, and survives as the seed of last resort for the
    /// first launch (`init`) and for a test that constructs an `AppModel` with a
    /// config of its own. PR 8.1 expected it to go with the façade and it did not:
    /// `ChatConfig` is a real composition type (NatterComposition), not a re-export,
    /// and this property is still what seeds the first engine of a launch.
    @Published private(set) var config: ChatConfig

    /// The conversation list on disk. Injectable like `permissions` and
    /// `preferencesStore` (see `init`).
    private let store: ChatStore
    /// Standing "always allow" rules and the decision history behind the
    /// settings list. Global, per tool name — see PermissionRuleStore.
    /// Injectable (PR 7.6) so a test can point it at a temp file instead of
    /// the real Application Support one; every real caller gets today's
    /// default by leaving the `init` parameter unset.
    let permissions: PermissionRuleStore
    /// App-level preferences — which model "Default" maps to. Published so
    /// the model pickers re-render when it changes; `preferencesStore` owns
    /// the on-disk copy.
    @Published private(set) var preferences: AppPreferences
    private let preferencesStore: PreferencesStore
    /// Where Claude Code sessions are logged as notes, or nil when natter has
    /// never been asked (no `session-notes.json`). Published for the Settings
    /// sheet; `sessionNotesStore` owns the file, which is the only copy.
    @Published private(set) var sessionNotes: SessionNotesSettings?
    private let sessionNotesStore: SessionNotesStore
    private var transcriptSink: AnyCancellable?
    private var sessionIDSink: AnyCancellable?
    private var workspaceRefreshSink: AnyCancellable?
    private var changesAutoOpenSink: AnyCancellable?
    /// The agent's own display requests, forwarded into
    /// `workspaceDiffSelectionRequest` (ADR 0018, natter#202 phase B).
    private var displayRequestSink: AnyCancellable?
    /// The workspace diff and the edit calls, into their diff panels (natter#214).
    private var workspaceDiffSink: AnyCancellable?
    private var fileEditsSink: AnyCancellable?
    private var displayRequestToken = 0
    /// The previous display request this engine binding handled, for
    /// `displayRequestEffects`; reset by `bindEngine`.
    private var lastDisplayCommand: DisplayCommand?
    /// The bound engine's workspace and private folders, for natter's own
    /// reads for the display (`show_file`, natter#205; the Workspace tab's
    /// diff takes the same pair, natter#223); set by `bindEngine` from the
    /// config the engine runs with.
    private var displayReadWorkspace: String?
    private var displayReadPrivateFolders: [String] = []

    /// The selected conversation's working tree as `git diff` sees it — the
    /// Changes window's Workspace tab (ADR 0017, amended 2026-09-28). Follows
    /// the selection: `bindEngine` points it at each new engine's workspace.
    let workspaceChanges = WorkspaceChanges()
    /// Bumped when the Changes window should open by itself: the workspace diff
    /// changed, the preference is on, and the window is not already showing.
    /// `ChatView` watches it, because only a view can call `openWindow`.
    @Published private(set) var changesOpenRequest = 0
    /// The agent's latest "show this" request, or nil (ADR 0018,
    /// natter#202 phase B): `ChangesWindowRoot` switches
    /// to the Workspace tab when this changes; since natter#214 the diff
    /// template selects and scrolls to `path` (nil = the whole diff),
    /// through `workspaceDiffPanel.step`. `token` makes two requests for the SAME
    /// path distinct, since an equal `Equatable` value does not by itself
    /// re-fire a SwiftUI `onChange`.
    @Published private(set) var workspaceDiffSelectionRequest: WorkspaceDiffSelectionRequest?
    /// Kept by the Changes window's `onAppear`/`onDisappear`, so an auto-open
    /// never re-fronts a window that is already on screen.
    var changesWindowVisible = false
    /// The agent's canvas panels (ADR 0019, natter#206 phase B): one tab each
    /// in the Display window, closed when a new engine is bound and at quit.
    let canvasPanels: CanvasPanels
    /// The canvas tab the agent's latest `show` should select, or nil.
    /// `token` makes a repeat `show` of the same panel a new event.
    @Published private(set) var canvasSelectionRequest: CanvasSelectionRequest?
    /// The Display window's Workspace tab, rendered by the `diff` template
    /// (natter#214): fed `workspaceChanges`' parsed diff, and driven by
    /// `show_diff` and each `present` step through the template's `step`.
    let workspaceDiffPanel: DiffCanvasPanel
    /// The Agent edits tab (ADR 0017's per-call diffs), through the same
    /// template since natter#214, so both diff tabs look and behave alike.
    let agentEditsPanel: DiffCanvasPanel
    /// AirPods stem / media-key routing for gated mic modes. Activated while
    /// the engine runs with a non-open mic mode, released otherwise.
    private let stemControl = StemControl()
    /// Keeps the suppressed event loop turning while a conversation runs (see
    /// EventLoopWaker). Carrier for the UI rescue path (ChatView drains the
    /// snapshot mirror on each waker event) — do NOT delete until the freeze
    /// family is cured at the OS level.
    private let waker = EventLoopWaker()
    /// Mic mode of the config the live engine was built with (VoiceSession
    /// doesn't expose its config).
    private(set) var currentMicMode: MicMode = .open

    /// Suppresses the store-write that a freshly-bound `$transcript` sink
    /// fires immediately (Combine replays the current value to a new
    /// subscriber) so restoring a conversation doesn't re-save it right away.
    private var isRestoring = false

    /// The engine-lifecycle state machine: the FIFO chain, the swap epoch, the
    /// user's last run intent, the quit flag and the unsent-speech stash, with
    /// the hazard ledger rows that constrain them (G6/H10, R3, R4, R6, R7).
    /// Extracted in PR 7.1 — everything below delegates to it and supplies the
    /// app-shaped halves (which record a final state settles into, how a
    /// replacement engine is built) as closures.
    private let lifecycle = EngineLifecycleCoordinator<VoiceSession>()

    /// The Stop button's acknowledgement (natter#43): `.stopping` from the tap until
    /// the engine's `stop()` returns, `.timedOut` if that outlives the coordinator's
    /// deadline. A display mirror of `lifecycle.stopPhase` and written only by it —
    /// the state itself is the coordinator's (ADR 0015).
    @Published private(set) var stopPhase: StopPhase = .none

    /// Where a stop that outlived its deadline is recorded. Not the flight recorder:
    /// the engine that owns it is the one wedged in teardown, and it closes its
    /// recorder before touching the audio graph, so the line would have nowhere to go.
    private static let lifecycleLog = Logger(subsystem: "local.natter.app", category: "lifecycle")

    /// Chats with a titler running right now. Published because the views
    /// show a "Naming…" placeholder while it is: without one, clearing a name
    /// puts the old truncation back on screen for the ~3s the call takes and
    /// then swaps it, which reads as a glitch rather than as work in progress.
    @Published private(set) var titlingInFlight: Set<UUID> = []

    /// Chats whose titler failed this session. The trigger sites fire on every
    /// transcript update, so without this a titler that fails FAST (claude
    /// unreachable) would respawn on every delta for as long as a reply
    /// streams. Only an explicit regenerate clears it.
    private var titlingFailed: Set<UUID> = []

    /// Writes an engine's authoritative final state into a conversation
    /// record — same semantics as the transcript/session sinks (updatedAt
    /// bump, title derivation), but only when something actually changed, so
    /// a stop with a caught-up mirror doesn't reorder the sidebar.
    private func settleConversation(_ id: UUID, from final: EngineFinalState) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        let convo = conversations[index]
        let turnsChanged = convo.turns != final.transcript
        let sessionChanged = final.claudeSessionID != nil
            && convo.claudeSessionID != final.claudeSessionID
        guard turnsChanged || sessionChanged else { return }
        updateConversation(id) { convo in
            if turnsChanged {
                convo.turns = final.transcript
                convo.updatedAt = Date()
                convo.applyAutoTitleIfNeeded(from: final.transcript)
            }
            if sessionChanged { convo.claudeSessionID = final.claudeSessionID }
        }
        if turnsChanged { regenerateTitle(id) }
    }

    /// Conversations for display, most recently updated first.
    var sortedConversations: [Conversation] {
        conversations.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The config the settings sheet and the quick pickers should present: the
    /// selected conversation's own per-conversation half when it has one (i.e.
    /// what its engine is actually running with), plus this DEVICE's audio
    /// settings. Using the bare `config` for the first half would show stale
    /// values after switching to a conversation with its own settings — and Apply
    /// would then silently overwrite them.
    ///
    /// The audio half always comes from preferences since ADR 0011, never from the
    /// record: a record may still carry audio keys (they are preserved so a veto
    /// is a small revert) and reading them would resurrect whatever that one
    /// conversation was last saved with.
    var effectiveConfig: ChatConfig {
        var cfg = config
        cfg.audio = preferences.audioConfig
        if let record = selectedConversation?.configSnapshot {
            cfg.conversation = record.normalizedConversation
        }
        return cfg
    }

    /// The selected conversation record, or nil when nothing is selected.
    var selectedConversation: Conversation? {
        guard let id = selectedConversationID else { return nil }
        return conversations.first { $0.id == id }
    }

    /// Every store is injectable, and every real caller leaves all four unset
    /// to get today's Application Support files. A test must set all four:
    /// one left unset resolves the developer's real file, and for the chat list
    /// that means loading their conversations and, one debounce after this init,
    /// writing them back (`AppModelStoreLocationTests`).
    init(
        config: ChatConfig = ChatConfig(),
        permissions: PermissionRuleStore? = nil,
        store: ChatStore? = nil,
        preferencesStore: PreferencesStore? = nil,
        sessionNotesStore: SessionNotesStore? = nil,
        canvasPanels: CanvasPanels? = nil,
        workspaceDiffPanel: DiffCanvasPanel? = nil,
        agentEditsPanel: DiffCanvasPanel? = nil
    ) {
        self.config = config
        // natter#206 phase B: a test passes a store over stand-in panels, so
        // no WebContent process starts; nil is the real one. The same for
        // the two diff panels (natter#214).
        self.canvasPanels = canvasPanels ?? CanvasPanels()
        self.workspaceDiffPanel = workspaceDiffPanel ?? DiffCanvasPanel(name: "workspace")
        self.agentEditsPanel = agentEditsPanel ?? DiffCanvasPanel(name: "agent-edits")
        // `permissions: PermissionRuleStore = PermissionRuleStore()` as the
        // parameter's own default cannot be written here: default-argument
        // expressions are evaluated outside this init's @MainActor isolation,
        // and every store's initializer is MainActor-isolated.
        self.permissions = permissions ?? PermissionRuleStore()
        let store = store ?? ChatStore.atDefaultLocation()
        self.store = store
        let preferencesStore = preferencesStore ?? PreferencesStore()
        self.preferencesStore = preferencesStore
        let sessionNotesStore = sessionNotesStore ?? SessionNotesStore()
        self.sessionNotesStore = sessionNotesStore
        self.sessionNotes = sessionNotesStore.load()

        var loaded = store.load()
        if loaded.isEmpty {
            loaded = [Conversation()]
        }
        self.conversations = loaded

        // ADR 0011's one-time seed. A preferences file with no `audio` block
        // predates the split, so the device adopts whatever the most recently
        // used conversation was running with and the user sees no change at all
        // on the launch that moves these settings out of the conversation. The old
        // keys are left in the records they are in (they are ignored from here on),
        // which is what keeps a veto of ADR 0011 a small revert.
        var prefs = preferencesStore.load()
        if prefs.audio == nil {
            let newestFirst = loaded.sorted { $0.updatedAt > $1.updatedAt }
            prefs.audio = newestFirst
                .lazy
                .compactMap { $0.configSnapshot?.seedAudioConfig }
                .first
                ?? config.audio
            preferencesStore.save(prefs)
        }
        self.preferences = prefs

        let initial = loaded[0]
        selectedConversationID = initial.id
        let initialConfig = engineConfig(for: initial, base: config)
        let (newEngine, newVM) = InProcessComposition.make(
            config: initialConfig, restoredTranscript: initial.turns,
            onApprovalResolved: approvalRecorder(for: initialConfig.harness)
        )
        engine = newEngine
        viewModel = newVM
        currentMicMode = initialConfig.micMode

        isRestoring = true
        bindEngine(to: initial.id)
        isRestoring = false

        store.scheduleSave(conversations)

        // natter#214: every diff read reaches the Workspace tab's template.
        // Only a loaded diff: the other states are native messages.
        workspaceDiffSink = workspaceChanges.$state
            .sink { [weak self] state in
                guard case .loaded(let files) = state else { return }
                self?.workspaceDiffPanel.setDocument(DiffTemplateData.workspace(files))
            }

        changesAutoOpenSink = workspaceChanges.$changeCount
            .dropFirst()
            .sink { [weak self] _ in
                guard let self, self.preferences.openChangesAutomatically,
                      !self.changesWindowVisible else { return }
                self.changesOpenRequest += 1
            }

        lifecycle.onStopPhaseChange = { [weak self] phase in self?.stopPhase = phase }
        lifecycle.onStopTimedOut = { deadline in
            Self.lifecycleLog.error(
                "stop not confirmed after \(deadline, privacy: .public); showing stopped, teardown still queued")
        }
    }

    // MARK: - Engine lifecycle

    func start() {
        guard engine != nil, !lifecycle.isTerminating else { return }
        if currentMicMode != .open {
            stemControl.activate { [weak self] in self?.engine?.micToggle() }
        }
        // Waker delivery stats land in the engine's flight recorder so the
        // freeze forensics stay on one timeline.
        waker.onStats = { line in
            Task { @MainActor [weak self] in self?.engine?.noteExternal(line) }
        }
        waker.start()
        // The engine is resolved by the closure INSIDE the chain op, at
        // execution time: if a swap was enqueued between this gesture and that
        // op, FIFO order guarantees the swap already published its replacement,
        // and we start the CURRENT engine — never a torn-down instance.
        // (The run intent, its re-read at op time and the fast-bounded
        // `beginStart` are the coordinator's; see its `start`.)
        lifecycle.start { [weak self] in self?.engine }
    }

    /// ChatView's event monitor proves waker-event delivery through here.
    func noteWakerReceived() {
        waker.noteReceived()
    }

    func stop() {
        waker.stop()
        stemControl.deactivate()
        let convoID = selectedConversationID   // captured at gesture time
        // Sinks stay BOUND here (unlike select/apply/delete): the engine
        // survives and may be restarted — cancelling would orphan future
        // updates. Safe because stop()'s field-capture order makes
        // final.transcript identical to the mirror's terminal frame, so
        // settle and the late sink write are content-idempotent and the
        // settle's change guard suppresses the double updatedAt bump. (P6)
        lifecycle.stop(engine) { [weak self] final in
            guard let self, let convoID else { return }
            // The Combine mirror may be one drain behind; settle the record
            // from the authoritative final read. (H5)
            self.settleConversation(convoID, from: final)
        }
    }

    /// Synchronous, idempotent store flush — callable from any termination path.
    func flushStoreNow() {
        store.saveNow(conversations)
    }

    /// Stops the non-engine machinery synchronously (both are sync APIs).
    func stopAncillary() {
        waker.stop()
        stemControl.deactivate()
        canvasPanels.closeAll()
        workspaceDiffPanel.close()
        agentEditsPanel.close()
    }

    /// Terminal engine shutdown: joins the FIFO chain (so an in-flight swap
    /// finishes its teardown first), stops the live engine, settles its final
    /// state into the store record, then drains the whole chain. (G7, F9 — both
    /// in the coordinator's `shutdownForTermination`.)
    func shutdownForTermination() async {
        let convoID = selectedConversationID
        await lifecycle.shutdownForTermination(stopping: engine) { [weak self] final in
            guard let self, let convoID else { return }
            self.settleConversation(convoID, from: final)
        }
    }

    /// Settings sheet Apply: the chosen default model is recorded FIRST, so
    /// the engine rebuild triggered below already resolves "Default" to it;
    /// then the per-device half lands in preferences (ADR 0011), the new config
    /// becomes the global base (used by new conversations), and the
    /// per-conversation half is applied to the selected conversation.
    func apply(config newConfig: ChatConfig, defaultModel: String) {
        // Read BEFORE anything is written: `effectiveConfig`'s audio half comes
        // from preferences, so saving the new audio settings first would make the
        // comparison below compare the draft against itself and never rebuild.
        let before = effectiveConfig
        if defaultModel != preferences.defaultModel, ModelCatalog.isKnown(defaultModel) {
            preferences.defaultModel = defaultModel
            preferencesStore.save(preferences)
        }
        // ADR 0011: the audio half is this device's, so it goes to preferences
        // rather than onto the conversation. Written here and not in
        // `applyToSelectedChat`, because the barge-in-only path below returns
        // before reaching it.
        if newConfig.audio != before.audio {
            preferences.audio = newConfig.audio
            preferencesStore.save(preferences)
        }
        // Barge-in is the one field the engine takes live, so a sheet whose
        // ONLY change is barge-in must not restart the session. `sameSettings`
        // rather than `==` because a `resumeSessionID` or an always-allow seed
        // differing between a draft and the live config is not a settings change;
        // before PR 7.4b this was a comparison of two throwaway
        // `ConversationConfigSnapshot`s, for want of `ChatConfig: Equatable`.
        var withoutBargeIn = newConfig
        withoutBargeIn.bargeIn = before.bargeIn
        if withoutBargeIn.sameSettings(as: before) {
            config = newConfig
            setBargeIn(newConfig.bargeIn)
            return
        }
        config = newConfig
        applyToSelectedChat(newConfig)
    }

    /// The barge-in setting the UI must show and toggle from.
    ///
    /// Deliberately the CONFIG, not `viewModel.bargeIn`: the engine's live
    /// value only moves while an engine is running, so a picker bound to it
    /// is frozen at the seed in a stopped chat and snaps back on every
    /// selection (field bug). `setBargeIn` writes the config synchronously
    /// and the engine follows, so this is correct in both states — and it is
    /// what the mic-mode / model / capability pickers already read.
    var currentBargeIn: BargeInMode { effectiveConfig.bargeIn }

    /// The Changes window's "open automatically" setting (Hevi, 2026-09-28:
    /// "should be configurable"). Off by default.
    func setOpenChangesAutomatically(_ on: Bool) {
        guard preferences.openChangesAutomatically != on else { return }
        preferences.openChangesAutomatically = on
        preferencesStore.save(preferences)
    }

    /// Whether Up/Down recall offers spoken messages too (owner, 2026-10-11:
    /// "Make it configurable."). On by default; see
    /// `AppPreferences.recallIncludesSpoken`.
    func setRecallIncludesSpoken(_ on: Bool) {
        guard preferences.recallIncludesSpoken != on else { return }
        preferences.recallIncludesSpoken = on
        preferencesStore.save(preferences)
    }

    /// Where Claude Code sessions are logged as notes (owner, 2026-12-15). Writes
    /// `session-notes.json` only when the choice differs from what is there, so
    /// applying the sheet untouched never creates the file and the hook keeps
    /// its own setting until a folder is actually chosen or cleared here.
    func setSessionNotes(_ settings: SessionNotesSettings?) {
        guard let settings, settings != sessionNotes else { return }
        sessionNotes = settings
        sessionNotesStore.save(settings)
    }

    /// ⌘B / menu: straight to off and back, skipping `.speechOnly` — the
    /// picker in the controls row is right there for the middle setting, and
    /// the shortcut exists for the moment the room gets loud mid-reply.
    func toggleBargeIn() {
        setBargeIn(currentBargeIn == .off ? .full : .off)
    }

    /// The one config field with a live path: the engine takes it through its
    /// event stream, so barge-in flips mid-reply with no teardown, no claude
    /// restart, and no lost speech. Everything else costs an engine swap —
    /// which is precisely the experience issue #18 asked us to avoid for the
    /// setting you reach for when the room suddenly gets noisy.
    func setBargeIn(_ mode: BargeInMode) {
        config.bargeIn = mode                     // the base new chats inherit
        engine?.setBargeIn(mode)
        // Per-device since ADR 0011: it lands in preferences, not on the
        // conversation. Which is also what ⌘B has always MEANT — "the room just
        // got loud" is a fact about the room, not about this chat.
        guard preferences.audioConfig.bargeIn != mode else { return }
        preferences.audio = {
            var audio = preferences.audioConfig
            audio.bargeIn = mode
            return audio
        }()
        preferencesStore.save(preferences)
    }

    /// The mic mode picker in the controls row. Per-device since ADR 0011, so it
    /// now applies to every conversation rather than only this one — but it still
    /// costs an engine rebuild, because the mode is wired into the audio graph and
    /// the gate at construction.
    func setMicMode(_ mode: MicMode) {
        guard preferences.audioConfig.micMode != mode else { return }
        preferences.audio = {
            var audio = preferences.audioConfig
            audio.micMode = mode
            return audio
        }()
        preferencesStore.save(preferences)
        applyToSelectedChat(effectiveConfig)
    }

    /// Stops the current engine and replaces it with a fresh one built from
    /// `newConfig`, preserving the selected conversation's session/transcript
    /// and restarting the engine if it was running. Leaves the global base
    /// config untouched — used by the per-chat quick selectors.
    func applyToSelectedChat(_ newConfig: ChatConfig) {
        guard let id = selectedConversationID,
              conversations.contains(where: { $0.id == id }) else {
            return
        }
        // ---- SYNCHRONOUS PHASE (one MainActor stretch, before any await) ----
        // Cancel first: the dying engine's late mirror updates must never
        // write the store again (they'd race the settle below).
        transcriptSink?.cancel()
        sessionIDSink?.cancel()
        waker.stop()
        stemControl.deactivate()
        let oldEngine = engine
        // Read before the store below: a session id belongs to the agent that
        // minted it, so a chat that changes agent starts a new session rather
        // than handing Copilot a Claude id to load (ADR 0023 decision 7).
        let harnessChanged = effectiveConfig.harness != newConfig.harness
        currentMicMode = newConfig.micMode
        // Store the config NOW so effectiveConfig (and the quick pickers bound to
        // it) reflect the change without flicker. Only the per-conversation half
        // (ADR 0011); `store(conversation:)` keeps whatever pre-split audio keys
        // the record already had, so a veto stays a small revert.
        updateConversation(id) { $0.store(conversation: newConfig.conversation) }
        // ---- ASYNC PHASE (FIFO; old teardown strictly before new startup) ----
        // The epoch bump, the stop → settle → stash → veto order, the
        // supersession and quit checks and the restart decision are the
        // coordinator's `reconfigure`; the three closures are the app-shaped
        // halves it cannot know: which record settles, how an engine is built,
        // and what a Start gesture means here.
        lifecycle.reconfigure(
            stopping: oldEngine,
            conversation: id,
            settle: { [weak self] final in self?.settleConversation(id, from: final) },
            build: { [weak self] final, carriedSpeech in
                guard let self,
                      let convo = self.conversations.first(where: { $0.id == id })
                else { return false }
                var cfg = newConfig
                // Session id from the authoritative read first — the record can
                // miss a .claudeReady still in flight through the mirror. (H5)
                cfg.resumeSessionID = Self.resumeSessionID(
                    harnessChanged: harnessChanged, final: final?.claudeSessionID, stored: convo.claudeSessionID)
                if harnessChanged {
                    // After `settle`, which may just have written the old id back.
                    self.updateConversation(id) { $0.claudeSessionID = nil }
                }
                let (newEngine, newVM) = InProcessComposition.make(
                    config: self.engineReadyConfig(cfg),
                    restoredTranscript: convo.turns,
                    restoredPendingSpeech: carriedSpeech,
                    onApprovalResolved: self.approvalRecorder(for: cfg.harness)
                )
                self.engine = newEngine
                self.viewModel = newVM
                self.isRestoring = true
                self.bindEngine(to: id)
                self.isRestoring = false
                return true
            },
            // start() enqueues its own op AFTER the swap op — FIFO — and
            // re-checks the intent there, so even a Stop landing in between is
            // honored. It also re-arms the side-cars (waker, AirPods stem) the
            // synchronous phase above shut down.
            restart: { [weak self] in self?.start() }
        )
    }

    /// The session a rebuilt engine resumes: the authoritative read, else the
    /// stored one — and none at all when the chat just changed agent, because
    /// the id is the other agent's.
    nonisolated static func resumeSessionID(harnessChanged: Bool, final: String?, stored: String?) -> String? {
        harnessChanged ? nil : final ?? stored
    }

    // MARK: - Tool permissions

    /// Answers a pending approval prompt: the engine unblocks the parked claude
    /// turn and reports the settled ask back through `approvalRecorder`, which
    /// is what writes it to the store.
    ///
    /// It used to call `permissions.record` here. That was the bug: this function
    /// is only reached by the approval card's buttons, so an "always allow" said
    /// out loud or typed never reached the store and was forgotten at the next
    /// launch (PR 5.2b; the Phase 0.1 red test). Recording from the engine's
    /// `.decided` report instead makes all three channels identical — and means
    /// a decision for an ask the engine has already dropped (a double click, a
    /// card the CLI withdrew) is no longer recorded as though it had happened.
    func decide(_ ask: PermissionAsk, _ decision: PermissionDecision) {
        engine?.decidePermission(requestID: ask.requestID, decision)
    }

    /// The one recording path, handed to every engine this model builds.
    ///
    /// A closure over the store rather than over `self`: it is called from the
    /// engine's actor, and capturing the store (a `@MainActor final class`, so
    /// Sendable) keeps the hop to one `Task` that touches nothing else here.
    ///
    /// Not `private` (PR 7.6): `AppModelApprovalRecordingTests` calls it
    /// directly through `@testable import`, the same way the engine-level
    /// `AlwaysAllowPersistsTests` drives `onApprovalResolved` — exercising the
    /// wiring without standing up a live pipeline. Still unreachable from
    /// outside this module.
    ///
    /// `harness` is the agent of the engine the closure is handed to: an
    /// "always allow" becomes that agent's rule and no other's (ADR 0023
    /// decision 8). A chat that changes agent gets a new engine, and with it
    /// a new recorder.
    func approvalRecorder(for harness: HarnessKind) -> @Sendable (NatterApprovals.ApprovalResolved) -> Void {
        let store = permissions
        return { resolved in
            Task { @MainActor in
                store.record(resolved.ask, decision: resolved.decision, harness: harness)
            }
        }
    }

    /// Drops a standing rule. Engines already running keep their in-session
    /// copy — the settings UI says so rather than forcing an engine swap.
    func revokeAlwaysAllow(_ toolName: String, harness: HarnessKind) {
        permissions.revoke(toolName, harness: harness)
    }

    // MARK: - Conversation management

    /// Creates a new empty conversation and selects it (engine gets no
    /// resumeSessionID, so claude starts a fresh session). It starts on the
    /// default model whatever the base config carries: the settings draft is
    /// seeded from the SELECTED chat's config, so an Apply made while a chat
    /// is pinned to one model would otherwise leak that pin into every
    /// conversation created afterwards.
    func newConversation() {
        var base = config
        base.model = nil
        let convo = Conversation(
            configSnapshot: ConversationConfigRecord(conversation: base.conversation))
        conversations.insert(convo, at: 0)
        store.scheduleSave(conversations)
        select(convo.id)
    }

    /// Gives a conversation a user-chosen name, and marks it `.user` so no
    /// titler ever overwrites it. Submitting an empty name clears the claim:
    /// the chat drops back to `.fallback` with the first-message truncation,
    /// and is immediately offered to the titler again — "clear the name" means
    /// "let the app name it", not "leave it blank".
    ///
    /// Deliberately does NOT bump `updatedAt`: `sortedConversations` orders
    /// the sidebar by it, so bumping would yank the row to the top of the
    /// list while the user is still looking at the field they typed into.
    ///
    /// Single entry point for every rename path (sidebar, in-chat header,
    /// and the voice "rename this chat to X" follow-up in issue #11).
    func rename(_ id: UUID, to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        updateConversation(id) { convo in
            if trimmed.isEmpty {
                convo.title = Conversation.autoTitle(from: convo.turns) ?? ""
                convo.titleSource = .fallback
            } else {
                convo.title = String(trimmed.prefix(80))
                convo.titleSource = .user
            }
        }
        // force: clearing the name is an explicit "you name it" — it must
        // retry even if an earlier attempt failed and blocked this chat.
        if trimmed.isEmpty { regenerateTitle(id, force: true) }
    }

    /// Names a conversation with a small model, in its own short-lived claude
    /// process (see `ChatTitler`). Fire-and-forget: a failure leaves whatever
    /// title the chat already has and is never surfaced to the user.
    ///
    /// Called from the transcript sinks on every update, so the guards do the
    /// real work — only a chat that still carries a fallback name and has a
    /// complete, non-empty assistant bubble spawns anything. Since #103 that is
    /// the first sealed bubble, which for a tool-using reply is its opening
    /// sentence (accepted 2026-09-01). Later calls, including
    /// `settleConversation`'s, are blocked by `.generated`/`titlingFailed`;
    /// `Conversation.titlingSlice` says which paths its join does and does not
    /// help (manual Regenerate only, plus a restored chat whose titling failed
    /// in an earlier run). That is also what upgrades chats saved before
    /// titling existed: they stay truncated until the next reply lands in them.
    ///
    /// `force` is the explicit "Regenerate Name" gesture — the only thing
    /// allowed to overwrite a name the user typed.
    func regenerateTitle(_ id: UUID, force: Bool = false) {
        if force { titlingFailed.remove(id) }
        guard !titlingInFlight.contains(id), !titlingFailed.contains(id),
              let convo = conversations.first(where: { $0.id == id }),
              force || convo.nameSource == .fallback,
              // Cheap guards first: this runs on every streaming delta, and
              // only a chat still eligible for a name pays for the scan.
              let slice = convo.titlingSlice
        else { return }
        let sourceAtLaunch = convo.nameSource
        titlingInFlight.insert(id)
        Task { [weak self] in
            let generated = await ChatTitler.generateTitle(
                userText: slice.user,
                assistantText: slice.assistant
            )
            guard let self else { return }
            self.titlingInFlight.remove(id)
            guard let generated else {
                self.titlingFailed.insert(id)
                return
            }
            // Anything that changed the name while the call was in flight — a
            // rename, a competing regenerate — wins over a result computed
            // before it happened. Not a failure: nothing is blocked.
            guard let current = self.conversations.first(where: { $0.id == id }),
                  current.nameSource == sourceAtLaunch
            else { return }
            self.updateConversation(id) { convo in
                convo.title = generated
                convo.titleSource = .generated
            }
        }
    }

    /// True while a titler is running for this chat. The name on screen is
    /// about to be replaced, so the views say so instead of showing it.
    func isTitling(_ id: UUID) -> Bool { titlingInFlight.contains(id) }

    /// Selects a conversation (or clears the selection when `id` is `nil` or
    /// unknown), discarding the old engine and creating a new one resumed
    /// from the conversation's stored session id and transcript.
    func select(_ id: UUID?) {
        guard id != selectedConversationID else { return }
        // ---- SYNCHRONOUS PHASE ----
        transcriptSink?.cancel()
        sessionIDSink?.cancel()
        waker.stop()
        stemControl.deactivate()
        let oldEngine = engine
        let oldID = selectedConversationID
        // Detail pane shows a neutral placeholder (see 3b, review F4) until
        // the op publishes the new pair — never the OLD conversation's
        // transcript under the NEW selection.
        engine = nil
        viewModel = nil
        // An unknown id clears the selection: same teardown, nothing built.
        var newID: UUID?
        if let id, conversations.contains(where: { $0.id == id }) { newID = id }
        selectedConversationID = newID
        // ---- ASYNC PHASE ----
        // Stop-first-unconditionally, settle-before-notices and the
        // supersession/quit checks are the coordinator's `switchSelection`;
        // `desiredRunning = false` (a fresh selection never auto-starts —
        // parity with today) goes with it.
        lifecycle.switchSelection(
            stopping: oldEngine,
            from: oldID,
            to: newID,
            settle: { [weak self] convoID, final in
                self?.settleConversation(convoID, from: final)
            },
            drainUnsentSpeech: { [weak self] convoID, carried, pending in
                self?.appendUnsentSpeechNotices(carried: carried, pending: pending, to: convoID)
            },
            build: { [weak self] convoID in
                guard let self,
                      let convo = self.conversations.first(where: { $0.id == convoID })
                else { return }
                let engineConfig = self.engineConfig(for: convo, base: self.config)
                // The coordinator passes no carried speech here, deliberately:
                // it is a SAME-conversation config-swap mechanism. Selection
                // changes surface unsent words as a notice in the conversation
                // they belong to (the drain above) — never silently re-arm them
                // for auto-send on a later re-selection. (F2)
                let (newEngine, newVM) = InProcessComposition.make(
                    config: engineConfig,
                    restoredTranscript: convo.turns,
                    restoredPendingSpeech: nil,
                    onApprovalResolved: self.approvalRecorder(for: engineConfig.harness)
                )
                self.engine = newEngine
                self.viewModel = newVM
                self.currentMicMode = engineConfig.micMode
                self.isRestoring = true
                self.bindEngine(to: convoID)
                self.isRestoring = false
            }
        )
    }

    /// Switching conversations can't carry unsent speech forward (it belongs
    /// to the OLD chat) — preserve it visibly there instead of silently
    /// destroying it (audit finding), including words stranded in the
    /// carried stash by a superseded swap (review F2).
    private func appendUnsentSpeechNotices(carried: String?, pending: String?, to conversationID: UUID) {
        let texts = [carried, pending].compactMap { $0 }
        guard !texts.isEmpty else { return }
        updateConversation(conversationID) { convo in
            for text in texts {
                // The one row appended outside the engine, so no injected clock
                // reaches it: `Date()`, as this file reads `updatedAt` (natter#245).
                // `ChatTurn` cuts it to the whole second the others carry.
                convo.turns.append(ChatTurn(
                    id: UUID(), role: .notice,
                    text: "[unsent speech: \(text)]", isComplete: true,
                    createdAt: Date()
                ))
            }
        }
    }

    /// Deletes a conversation, stopping its engine first if it's the
    /// selected one, then falls back to another conversation if available.
    func delete(_ id: UUID) {
        if id == selectedConversationID {
            transcriptSink?.cancel()
            sessionIDSink?.cancel()
            waker.stop()
            stemControl.deactivate()
            let oldEngine = engine
            engine = nil
            viewModel = nil
            selectedConversationID = nil
            // Record is being deleted — stop only, nothing to settle, and the
            // carried stash for it dies with it (the coordinator's `discard`).
            lifecycle.discard(oldEngine, conversationID: id)
        }

        conversations.removeAll { $0.id == id }
        store.scheduleSave(conversations)

        if conversations.isEmpty {
            // Parity with init, which seeds a conversation when the store is
            // empty: deleting the last chat must not leave the app in a
            // chat-less state that only exists mid-session. Also covers the
            // list emptying while nothing is selected, which the fallback
            // below silently does nothing for.
            newConversation()
        } else if selectedConversationID == nil, let next = sortedConversations.first {
            select(next.id)   // its op enqueues AFTER the stop op above — FIFO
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
                    convo.applyAutoTitleIfNeeded(from: turns)
                }
                self.regenerateTitle(conversationID)
            }

        sessionIDSink = viewModel.$claudeSessionID
            .compactMap { $0 }
            .sink { [weak self] sessionID in
                guard let self else { return }
                self.updateConversation(conversationID) { $0.claudeSessionID = sessionID }
            }

        // The Changes window's Workspace tab. Every tool call and reply moves the
        // transcript, so its updates are the refresh signal; `refreshSoon`
        // coalesces a streaming reply's burst into one git run. It reads under
        // the same private folders `show_file` does (natter#223), from the same
        // config at the same moment: a change of them rebuilds the engine,
        // which comes through here.
        let readScope = Self.withDefaultWorkspace(effectiveConfig)
        workspaceChanges.setDirectory(readScope.workspaceDirectory, privateFolders: readScope.privateFolders)
        displayReadWorkspace = readScope.workspaceDirectory
        displayReadPrivateFolders = readScope.privateFolders
        workspaceRefreshSink = viewModel.$transcript
            .dropFirst()
            .sink { [weak self] _ in self?.workspaceChanges.refreshSoon() }
        // The Agent edits tab follows this engine's edit calls (natter#214).
        fileEditsSink = viewModel.$fileEdits
            .sink { [weak self] edits in self?.agentEditsPanel.setDocument(DiffTemplateData.edits(edits)) }

        // The agent's own display requests (ADR 0018, natter#202 phase B).
        // Every one selects, REGARDLESS of "Open automatically": that
        // preference gates a passive signal (the working tree changed); this
        // is the agent explicitly asking to show something, which the user's
        // "don't pop this open on every Bash-made change" preference was
        // never about. Opening and re-reading the diff are rarer since
        // natter#204's QA (2026-09-28), because a presentation sends one
        // request per step — see `displayRequestEffects`.
        lastDisplayCommand = nil
        // natter#206 phase B: panels belong to the engine that showed them.
        canvasPanels.closeAll()
        canvasSelectionRequest = nil
        displayRequestSink = viewModel.$displayRequest
            .compactMap { $0 }
            .sink { [weak self] request in self?.show(request) }
    }

    /// One agent display request: select (and highlight) always; refresh and
    /// open as `displayRequestEffects` decides.
    private func show(_ request: DisplayRequest) {
        // natter#205: a step for a panel the app does not have is ignored —
        // no selection, no window. The server cannot know which panels exist.
        if case .step(let panel, _) = request.command, !canvasPanels.contains(panel) { return }
        displayRequestToken += 1
        switch request.command {
        case .showDiff(let path, let lines):
            // natter#204: a presentation step's range travels with its path,
            // as one request, to the diff that highlights it.
            workspaceDiffSelectionRequest = WorkspaceDiffSelectionRequest(
                path: path, lines: lines.map { $0.start...$0.end }, token: displayRequestToken)
            // natter#214: the template selects, highlights and scrolls. A
            // `present` step lands here at its playback start, as before.
            workspaceDiffPanel.step(DiffStep.payload(path: path, lines: lines))
        case .show, .showElided, .showFile, .step:
            showOnCanvas(request)
        }
        let effects = Self.displayRequestEffects(
            for: request.command, previous: lastDisplayCommand,
            diffLoaded: workspaceChanges.hasLoadedDiff, windowVisible: changesWindowVisible)
        if case .showDiff = request.command { lastDisplayCommand = request.command }
        if effects.refresh { workspaceChanges.refreshNow() }
        if effects.open { changesOpenRequest += 1 }
    }

    /// natter's theme tokens to every canvas page: the agent's panels and
    /// the two diff tabs (natter#214). The Display window calls it when it
    /// appears and when the appearance changes.
    func applyCanvasTheme() {
        canvasPanels.applyTheme()
        workspaceDiffPanel.applyTheme()
        agentEditsPanel.applyTheme()
    }

    /// A canvas `show` (natter#206 phase B): render it in its panel and
    /// select that panel's tab.
    private func showOnCanvas(_ request: DisplayRequest) {
        switch request.command {
        case .show(let template, let data, let title):
            canvasPanels.show(request.panel, template: template, data: data, title: title)
        case .showElided(let template, let title):
            canvasPanels.showElided(request.panel, template: template, title: title)
        case .showFile(let path, let lines):
            showFile(path, lines: lines, in: request.panel)
        case .step(let panel, let focus):
            canvasPanels.step(panel, focus: focus)
        case .showDiff:
            return
        }
        canvasSelectionRequest = CanvasSelectionRequest(panel: request.panel, token: displayRequestToken)
    }

    /// `show_file` (natter#205): a code panel titled by the file's name, its
    /// data natter's own read of the file, through the conversation's read
    /// rules again (`WorkspaceFile.read`, off the main actor).
    private func showFile(_ path: String, lines: LineRange?, in panel: PanelID) {
        let workspace = displayReadWorkspace
        let privateFolders = displayReadPrivateFolders
        canvasPanels.show(panel, template: .code, title: (path as NSString).lastPathComponent) {
            await Task.detached {
                WorkspaceFile.templateData(path: path, lines: lines, contents: WorkspaceFile.read(
                    path, workspaceDirectory: workspace, privateFolders: privateFolders))
            }.value
        }
    }

    /// What an agent display request does besides selecting (natter#204 QA,
    /// 2026-09-28). A presentation sends one request per step, and until then
    /// each one re-ran `git diff` and re-fronted the Changes window.
    struct DisplayRequestEffects: Equatable {
        /// Re-read the workspace diff now.
        let refresh: Bool
        /// Ask for the Changes window (`changesOpenRequest`).
        let open: Bool
    }

    /// Refresh only when the request names a different path from the
    /// previous one, or no diff has been read yet. Otherwise the diff is
    /// already current, because the transcript sink in `bindEngine` refreshes
    /// it on the agent's activity: every tool call, the display call itself
    /// included, appends a transcript row (`Projection.apply`'s
    /// `.toolActivity` case, NatterProtocol; the MCP call parses as ordinary
    /// tool activity, `ClaudeCLIHarnessParseTests
    /// .mcpToolUseParsesAsOrdinaryToolActivity`), and every row moves
    /// `viewModel.$transcript`, which calls `refreshSoon()`. Open only when the
    /// window is not already showing, so a presentation does not pull it
    /// forward on every step — the same rule the auto-open sink follows.
    ///
    /// A canvas `show` (natter#206 phase B) never re-reads the diff, and
    /// opens on the same rule. `previous` is the previous `showDiff`: `show`
    /// does not move it.
    nonisolated static func displayRequestEffects(
        for command: DisplayCommand, previous: DisplayCommand?, diffLoaded: Bool, windowVisible: Bool
    ) -> DisplayRequestEffects {
        let pathChanged: Bool
        switch (command, previous) {
        case (.show, _), (.showElided, _), (.showFile, _), (.step, _):
            return DisplayRequestEffects(refresh: false, open: !windowVisible)
        case (_, nil):
            pathChanged = true
        case (.showDiff(let path, _), .showDiff(let previousPath, _)?):
            pathChanged = path != previousPath
        case (.showDiff, _?):
            pathChanged = true
        }
        return DisplayRequestEffects(refresh: pathChanged || !diffLoaded, open: !windowVisible)
    }

    private func updateConversation(_ id: UUID, mutate: (inout Conversation) -> Void) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        mutate(&conversations[index])
        store.scheduleSave(conversations)
    }

    private func engineConfig(for conversation: Conversation, base: ChatConfig) -> ChatConfig {
        // ADR 0011: the conversation contributes its own half, the DEVICE always
        // contributes the audio half — a conversation last saved on a machine with
        // a different voice must not bring that voice here.
        var cfg = base
        cfg.audio = preferences.audioConfig
        if let record = conversation.configSnapshot {
            cfg.conversation = record.normalizedConversation
        }
        cfg.resumeSessionID = conversation.claudeSessionID
        return engineReadyConfig(cfg)
    }

    /// The last stop before an engine is built: workspace defaulting, the
    /// default model, and the standing permission rules. EVERY construction
    /// site goes through here, so none can forget them. Deliberately not part
    /// of `ConversationConfigRecord` — a stale per-chat record must never
    /// resurrect rules the user has since revoked.
    ///
    /// Not `private` since 2026-12-02: `AppModelApprovalRecordingTests` reads
    /// which agent's rules a config is seeded with.
    func engineReadyConfig(_ config: ChatConfig) -> ChatConfig {
        var cfg = Self.withDefaultWorkspace(config)
        // The rules of the agent this config launches, and no other's.
        cfg.alwaysAllowedTools = permissions.alwaysAllowed(for: cfg.harness)
        // A nil model means "follow the app default", resolved here rather
        // than stored: the snapshot keeps saying "not pinned", so the chat
        // follows a later change of the default instead of freezing today's.
        if cfg.model == nil { cfg.model = preferences.defaultModel }
        // ADR 0018, natter#202 phase B: same "nil means follow the
        // platform default" rule as `model` above — a caller (a test) that
        // sets `displayOptions` explicitly is never overridden.
        if cfg.displayOptions == nil { cfg.displayOptions = Self.defaultDisplayOptions() }
        return cfg
    }

    /// The display channel options every real app launch uses: a per-app
    /// socket directory under Application Support (`AppSupportLocator`,
    /// mode 0700, minted per session inside it — see `DisplayChannel`) and
    /// the `natter-display-mcp` helper built alongside this executable
    /// (`.build/debug/`, or `Contents/MacOS/` inside the bundle — both are
    /// "next to `Bundle.main.executableURL`"). nil — no display channel for
    /// the session — when the helper is not there or is not executable
    /// (a `swift test`/`swift run` dev build, most CI): ADR 0018's rule
    /// that a display-channel failure never becomes a voice failure starts
    /// here, before there is even an attempt.
    private static func defaultDisplayOptions() -> DisplayOptions? {
        guard let helperURL = Bundle.main.executableURL?
            .deletingLastPathComponent()
            .appendingPathComponent("natter-display-mcp"),
            FileManager.default.isExecutableFile(atPath: helperURL.path)
        else { return nil }
        let socketDirectory = AppSupportLocator.fromProcessEnvironment().directory
            .appendingPathComponent("display", isDirectory: true).path
        return DisplayOptions(socketDirectory: socketDirectory, helperExecutablePath: helperURL.path)
    }

    /// The claude subprocess keys its session store to its working
    /// directory. `swift run` sessions inherited the project root; the
    /// BUNDLED app launched via `open` starts at "/" — resuming any
    /// existing conversation there died instantly ("exit status 1" a
    /// second after start, field report). When the user hasn't chosen a
    /// workspace, pin claude's cwd to the project root (walk up from the
    /// executable, past dist/Natter.app, to Package.swift), falling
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

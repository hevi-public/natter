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

    /// True while a chat-name field holds focus (a sidebar row, or the
    /// in-chat title header). Purely a UI signal — the only such state on
    /// this model — but it has to live where BOTH the sidebar and ChatView's
    /// NSEvent key monitor can see it, and that monitor already resolves
    /// everything through the model because it outlives engine swaps.
    /// Without it, a Space typed into a rename field is eaten by the talk
    /// key / Send Now shortcut instead of reaching the field. (handleSpaceKey)
    @Published var isRenamingChat = false

    /// Base config used for brand-new conversations and as the settings
    /// sheet's starting point; conversations with their own `configSnapshot`
    /// override it when their engine is created.
    @Published private(set) var config: ChatConfig

    private let store: ChatStore
    /// Standing "always allow" rules and the decision history behind the
    /// settings list. Global, per tool name — see ToolPermissionStore.
    let permissions = ToolPermissionStore()
    /// App-level preferences — which model "Default" maps to. Published so
    /// the model pickers re-render when it changes; `preferencesStore` owns
    /// the on-disk copy.
    @Published private(set) var preferences: AppPreferences
    private let preferencesStore: PreferencesStore
    private var transcriptSink: AnyCancellable?
    private var sessionIDSink: AnyCancellable?
    /// AirPods stem / media-key routing for gated mic modes. Activated while
    /// the engine runs with a non-open mic mode, released otherwise.
    private let stemControl = StemControl()
    /// Keeps the suppressed event loop turning while a conversation runs (see
    /// EventLoopWaker). Carrier for the UI rescue path (ChatView drains the
    /// snapshot mirror on each waker event) — do NOT delete until the freeze
    /// family is cured at the OS level.
    private let waker = EventLoopWaker()
    /// Mic mode of the config the live engine was built with (ChatEngine
    /// doesn't expose its config).
    private(set) var currentMicMode: MicMode = .open

    /// Suppresses the store-write that a freshly-bound `$transcript` sink
    /// fires immediately (Combine replays the current value to a new
    /// subscriber) so restoring a conversation doesn't re-save it right away.
    private var isRestoring = false

    /// FIFO chain of engine lifecycle operations. EVERY engine start/stop in
    /// the app flows through this chain, so teardown of one engine strictly
    /// precedes startup of its successor even across rapid gestures. Ops
    /// must be fast-bounded (stop / beginStart / construct) — never a whole
    /// pipeline startup. (G6, review P2)
    private var lifecycleChain: Task<Void, Never>?
    /// Bumped by every enqueue; shutdownForTermination uses it to detect the
    /// chain growing while being drained. (review F9)
    private var chainGeneration = 0
    /// Bumped synchronously by every swap gesture; an op re-checks it before
    /// constructing anything, so a superseded swap can never build (or
    /// resurrect) an obsolete engine.
    private var swapEpoch = 0
    /// The user's last lifecycle intent, written SYNCHRONOUSLY at gesture
    /// time: Start → true; Stop, select, delete → false. Ops RE-READ it at
    /// execution time, so a queue of ops converges on the LAST gesture
    /// regardless of interleaving — the sole authority for whether a config
    /// swap auto-restarts its replacement. (review P3/F1)
    private var desiredRunning = false
    /// Quit in progress: no op may start or auto-restart an engine, and no
    /// superseded swap may construct one. (review F9)
    private var isTerminating = false
    /// Unsent speech harvested from a stopped engine whose replacement swap
    /// was superseded before construction — consumed by the next swap that
    /// builds an engine for the SAME conversation. It must never outlive the
    /// selection that produced it: select()/delete() drain it into the
    /// visible `[unsent speech: …]` notice path, or hour-old words could
    /// resurface on a later re-config and auto-send in open mic. (review F2/P5)
    private var carriedSpeech: (conversationID: UUID, text: String)?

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

    /// Enqueues an engine lifecycle op strictly after all previously enqueued
    /// ops. Called synchronously on the MainActor, so chain order == gesture
    /// order.
    private func enqueueLifecycle(_ op: @escaping @MainActor () async -> Void) {
        chainGeneration += 1
        let previous = lifecycleChain
        lifecycleChain = Task { @MainActor in
            await previous?.value
            await op()
        }
    }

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

    private func takeCarriedSpeech(for id: UUID) -> String? {
        guard let carried = carriedSpeech, carried.conversationID == id else { return nil }
        carriedSpeech = nil
        return carried.text
    }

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
        guard let snapshot = selectedConversation?.configSnapshot else { return config }
        return snapshot.makeConfig()
    }

    /// The selected conversation record, or nil when nothing is selected.
    var selectedConversation: Conversation? {
        guard let id = selectedConversationID else { return nil }
        return conversations.first { $0.id == id }
    }

    init(config: ChatConfig = ChatConfig()) {
        self.config = config
        let store = ChatStore()
        self.store = store
        let preferencesStore = PreferencesStore()
        self.preferencesStore = preferencesStore
        self.preferences = preferencesStore.load()

        var loaded = store.load()
        if loaded.isEmpty {
            loaded = [Conversation()]
        }
        self.conversations = loaded

        let initial = loaded[0]
        selectedConversationID = initial.id
        let initialConfig = engineConfig(for: initial, base: config)
        let (newEngine, newVM) = InProcessComposition.make(
            config: initialConfig, restoredTranscript: initial.turns,
            onApprovalResolved: approvalRecorder()
        )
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
        guard engine != nil, !isTerminating else { return }
        desiredRunning = true
        if currentMicMode != .open {
            stemControl.activate { [weak self] in self?.engine?.micToggle() }
        }
        // Waker delivery stats land in the engine's flight recorder so the
        // freeze forensics stay on one timeline.
        waker.onStats = { line in
            Task { @MainActor [weak self] in self?.engine?.noteExternal(line) }
        }
        waker.start()
        // The engine reference is resolved INSIDE the op, at execution time:
        // if a swap was enqueued between this gesture and this op running,
        // FIFO order guarantees the swap already published its replacement,
        // and we start the CURRENT engine — never a torn-down instance.
        // desiredRunning is re-read then too: a Stop gesture landing after
        // this Start but before the op runs must win (last-gesture intent).
        // beginStart, not start(): the op must stay fast-bounded — the
        // pipeline startup (permission dialog, model download) runs in an
        // engine-owned task and never wedges the chain. (review P2)
        enqueueLifecycle { [weak self] in
            guard let self, self.desiredRunning, !self.isTerminating,
                  let engine = self.engine else { return }
            await engine.beginStart()
        }
    }

    /// ChatView's event monitor proves waker-event delivery through here.
    func noteWakerReceived() {
        waker.noteReceived()
    }

    func stop() {
        desiredRunning = false   // gesture intent: any queued start op skips (review P3)
        waker.stop()
        stemControl.deactivate()
        guard let engine else { return }
        let convoID = selectedConversationID   // captured at gesture time
        // Sinks stay BOUND here (unlike select/apply/delete): the engine
        // survives and may be restarted — cancelling would orphan future
        // updates. Safe because stop()'s field-capture order makes
        // final.transcript identical to the mirror's terminal frame, so
        // settle and the late sink write are content-idempotent and the
        // settle's change guard suppresses the double updatedAt bump. (P6)
        enqueueLifecycle { [weak self] in
            let final = await engine.stop()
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
    }

    /// Terminal engine shutdown: joins the FIFO chain (so an in-flight swap
    /// finishes its teardown first), stops the live engine, settles its final
    /// state into the store record, then drains the whole chain. (G7)
    func shutdownForTermination() async {
        isTerminating = true      // no op may start/auto-restart/construct from here on (F9)
        desiredRunning = false
        if let engine {
            let convoID = selectedConversationID
            enqueueLifecycle { [weak self] in
                let final = await engine.stop()
                guard let self, let convoID else { return }
                self.settleConversation(convoID, from: final)
            }
        }
        // An op already executing while we drain may enqueue further ops (a
        // mid-flight swap's stop/settle). Auto-restart is gated off by
        // isTerminating, so the chain quiesces — drain until it stops
        // growing rather than awaiting one stale head. (review F9)
        while true {
            let observed = chainGeneration
            await lifecycleChain?.value
            if chainGeneration == observed { break }
        }
    }

    /// Settings sheet Apply: the chosen default model is recorded FIRST, so
    /// the engine rebuild triggered below already resolves "Default" to it;
    /// then the new config becomes the global base (used by new
    /// conversations) and is applied to the selected conversation.
    func apply(config newConfig: ChatConfig, defaultModel: String) {
        if defaultModel != preferences.defaultModel, ModelCatalog.isKnown(defaultModel) {
            preferences.defaultModel = defaultModel
            preferencesStore.save(preferences)
        }
        // Barge-in is the one field the engine takes live, so a sheet whose
        // ONLY change is barge-in must not restart the session. Compared via
        // the snapshot because ChatConfig isn't Equatable — and the snapshot
        // is exactly the set of fields the sheet can edit.
        var withoutBargeIn = newConfig
        withoutBargeIn.bargeIn = effectiveConfig.bargeIn
        if ConversationConfigSnapshot(withoutBargeIn) == ConversationConfigSnapshot(effectiveConfig) {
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
        guard let id = selectedConversationID else { return }
        updateConversation(id) { convo in
            var cfg = convo.configSnapshot?.makeConfig() ?? config
            cfg.bargeIn = mode
            convo.configSnapshot = ConversationConfigSnapshot(cfg)
        }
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
        swapEpoch += 1
        let myEpoch = swapEpoch
        // desiredRunning is deliberately NOT touched: a config change
        // preserves the current run intent (running stays running, stopped
        // stays stopped); the op re-reads it at execution time.
        // Cancel first: the dying engine's late mirror updates must never
        // write the store again (they'd race the settle below).
        transcriptSink?.cancel()
        sessionIDSink?.cancel()
        waker.stop()
        stemControl.deactivate()
        let oldEngine = engine
        currentMicMode = newConfig.micMode
        // Snapshot the config NOW so effectiveConfig (and the quick pickers
        // bound to it) reflect the change without flicker.
        updateConversation(id) { $0.configSnapshot = ConversationConfigSnapshot(newConfig) }
        // ---- ASYNC PHASE (FIFO; old teardown strictly before new startup) ----
        enqueueLifecycle { [weak self] in
            guard let self else { return }
            var final: EngineFinalState?
            if let oldEngine { final = await oldEngine.stop() }
            if let final {
                self.settleConversation(id, from: final)
                // Recognized-but-unsent speech lives only in the engine;
                // stop() destroyed it. Stash it BEFORE the supersession check
                // so a follow-on swap of this conversation still restores it
                // (audit finding: a mid-utterance settings tweak must not eat
                // the user's words).
                if let pending = final.pendingSpeechText {
                    self.carriedSpeech = (id, pending)
                }
                // An engine that died on its own is never resurrected by a
                // config tweak: veto the standing intent. Written BEFORE the
                // supersession check so the veto also survives into a
                // follow-on swap's restart decision. A later explicit Start
                // resets it. (H5's coalesced-.failed hazard, closed without
                // consulting the stale mirror.)
                if case .failed = final.status { self.desiredRunning = false }
            }
            guard self.swapEpoch == myEpoch else { return }   // superseded: never build/start
            guard !self.isTerminating else { return }          // quitting: never construct (F9)
            guard let convo = self.conversations.first(where: { $0.id == id }) else { return }
            var cfg = newConfig
            // Session id from the authoritative read first — the record can
            // miss a .claudeReady still in flight through the mirror. (H5)
            cfg.resumeSessionID = final?.claudeSessionID ?? convo.claudeSessionID
            let (newEngine, newVM) = InProcessComposition.make(
                config: self.engineReadyConfig(cfg),
                restoredTranscript: convo.turns,
                restoredPendingSpeech: self.takeCarriedSpeech(for: id),
                onApprovalResolved: self.approvalRecorder()
            )
            self.engine = newEngine
            self.viewModel = newVM
            self.isRestoring = true
            self.bindEngine(to: id)
            self.isRestoring = false
            // Restart decision = the user's LAST lifecycle gesture, re-read
            // NOW (op time): supersession cannot lose it (review F1 — a
            // superseded op's final.status knowledge dies with it, but the
            // intent doesn't), an intervening Stop press wins over an
            // earlier Apply (review P3), and the .failed veto above already
            // excluded a self-died engine. start() re-checks the intent in
            // its own op too, so even a Stop landing between here and that
            // op's execution is honored.
            if self.desiredRunning { self.start() }   // enqueues the start op AFTER this one — FIFO
        }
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
    private func approvalRecorder() -> @Sendable (ApprovalResolved) -> Void {
        let store = permissions
        return { resolved in
            Task { @MainActor in
                store.record(resolved.ask, decision: resolved.decision)
            }
        }
    }

    /// Drops a standing rule. Engines already running keep their in-session
    /// copy — the settings UI says so rather than forcing an engine swap.
    func revokeAlwaysAllow(_ toolName: String) {
        permissions.revoke(toolName)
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
        let convo = Conversation(configSnapshot: ConversationConfigSnapshot(base))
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
    /// real work — only the first COMPLETE assistant reply in a chat that
    /// still carries a fallback name actually spawns anything. That is also
    /// what upgrades chats saved before titling existed: they stay truncated
    /// until the next reply lands in them.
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
        swapEpoch += 1
        let myEpoch = swapEpoch
        desiredRunning = false   // a fresh selection never auto-starts (parity with today)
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
        guard let id, conversations.contains(where: { $0.id == id }) else {
            selectedConversationID = nil
            enqueueLifecycle { [weak self] in
                // Stop FIRST, unconditionally — never gated on self/oldID,
                // or a nil guard could leak a running engine.
                var final: EngineFinalState?
                if let oldEngine { final = await oldEngine.stop() }
                guard let self, let oldID else { return }
                if let final { self.settleConversation(oldID, from: final) }
                // Drain the stash too: a superseded swap may hold words the
                // (already stopped) engine no longer knows about. (F2)
                self.appendUnsentSpeechNotices(
                    carried: self.takeCarriedSpeech(for: oldID),
                    pending: final?.pendingSpeechText,
                    to: oldID
                )
            }
            return
        }
        selectedConversationID = id
        // ---- ASYNC PHASE ----
        enqueueLifecycle { [weak self] in
            // Stop FIRST, unconditionally — never gated on self/oldID.
            var final: EngineFinalState?
            if let oldEngine { final = await oldEngine.stop() }
            guard let self else { return }
            if let oldID {
                if let final {
                    // Settle FIRST, then the notices — the settle writes
                    // final.transcript wholesale and would clobber a notice
                    // appended before it (the exact ordering bug the old
                    // sink-cancel comment guarded).
                    self.settleConversation(oldID, from: final)
                }
                // Both sources, oldest first: the stash (a superseded swap's
                // harvest — the engine just stopped was built AFTER that
                // harvest, or is nil entirely) and the engine's own final
                // words. In practice at most one is non-nil. Draining here is
                // what keeps carriedSpeech from outliving its selection. (F2/P5)
                self.appendUnsentSpeechNotices(
                    carried: self.takeCarriedSpeech(for: oldID),
                    pending: final?.pendingSpeechText,
                    to: oldID
                )
            }
            guard self.swapEpoch == myEpoch, !self.isTerminating else { return }
            guard let convo = self.conversations.first(where: { $0.id == id }) else { return }
            let engineConfig = self.engineConfig(for: convo, base: self.config)
            // restoredPendingSpeech is deliberately nil: carried speech is a
            // SAME-conversation config-swap mechanism. Selection changes
            // surface unsent words as a notice in the conversation they
            // belong to (the drain above) — never silently re-arm them for
            // auto-send on a later re-selection. (F2)
            let (newEngine, newVM) = InProcessComposition.make(
                config: engineConfig,
                restoredTranscript: convo.turns,
                restoredPendingSpeech: nil,
                onApprovalResolved: self.approvalRecorder()
            )
            self.engine = newEngine
            self.viewModel = newVM
            self.currentMicMode = engineConfig.micMode
            self.isRestoring = true
            self.bindEngine(to: id)
            self.isRestoring = false
        }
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
                convo.turns.append(ChatTurn(
                    id: UUID(), role: .notice,
                    text: "[unsent speech: \(text)]", isComplete: true
                ))
            }
        }
    }

    /// Deletes a conversation, stopping its engine first if it's the
    /// selected one, then falls back to another conversation if available.
    func delete(_ id: UUID) {
        if id == selectedConversationID {
            swapEpoch += 1
            desiredRunning = false
            transcriptSink?.cancel()
            sessionIDSink?.cancel()
            waker.stop()
            stemControl.deactivate()
            let oldEngine = engine
            engine = nil
            viewModel = nil
            selectedConversationID = nil
            // Record is being deleted — stop only, nothing to settle, and
            // the carried stash for it dies with it. (F2/P5. A still-queued
            // superseded op can re-stash for the dead UUID afterwards; that
            // single-slot entry is unreachable garbage — UUIDs are never
            // reused — and is overwritten by the next stash. Ignore.)
            _ = takeCarriedSpeech(for: id)
            enqueueLifecycle { _ = await oldEngine?.stop() }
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
    }

    private func updateConversation(_ id: UUID, mutate: (inout Conversation) -> Void) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        mutate(&conversations[index])
        store.scheduleSave(conversations)
    }

    private func engineConfig(for conversation: Conversation, base: ChatConfig) -> ChatConfig {
        var cfg = conversation.configSnapshot?.makeConfig() ?? base
        cfg.resumeSessionID = conversation.claudeSessionID
        return engineReadyConfig(cfg)
    }

    /// The last stop before an engine is built: workspace defaulting, the
    /// default model, and the standing permission rules. EVERY construction
    /// site goes through here, so none can forget them. Deliberately not part
    /// of `ConversationConfigSnapshot` — a stale per-chat snapshot must never
    /// resurrect rules the user has since revoked.
    private func engineReadyConfig(_ config: ChatConfig) -> ChatConfig {
        var cfg = Self.withDefaultWorkspace(config)
        cfg.alwaysAllowedTools = permissions.alwaysAllowed
        // A nil model means "follow the app default", resolved here rather
        // than stored: the snapshot keeps saying "not pinned", so the chat
        // follows a later change of the default instead of freezing today's.
        if cfg.model == nil { cfg.model = preferences.defaultModel }
        return cfg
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

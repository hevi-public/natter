import AVFoundation
import Foundation
import NatterAgent
import NatterApprovals
import NatterAudio
import NatterConversation
import NatterCues
import NatterProtocol
import NatterServer
import NatterSpeech
import NatterSupport
import NatterTrace
import NatterUtterance
import NatterVoiceGate
import Speech

// MARK: - public contract types (see docs/ChatEngineAPI.md)

public struct ChatConfig: Sendable {
    public var ttsEngine: TTSEngine = .kokoro    // PR 4.4: was a bare String
    public var ttsVoice: String? = nil            // engine-specific voice name
    public var localeID: String? = nil            // STT locale, nil = current
    public var micMode: MicMode = .open           // open mic / push-to-talk / toggle
    public var pauseSeconds: Double = 1.4         // silence that ends an utterance
    public var newThoughtSeconds: Double = 4.0    // continuation window after a send
    public var echoCancellation: Bool = true      // voice processing on the input node
    public var bargeIn: BargeInMode = .full       // may the MIC interrupt the assistant
    public var model: String? = nil               // exact claude model id; nil = the
                                                  // caller's default (CLI: no --model
                                                  // flag; app: the configured default)
    public var auditoryCues: Bool = true          // soft sounds for the conversation states
    public var resumeSessionID: String? = nil     // resume an existing claude session
    public var workspaceDirectory: String? = nil  // pins the claude subprocess cwd
    public var capability: CapabilityLevel = .readOnly
    /// Tools the user has already chosen "always allow" for. Seed only —
    /// the engine keeps its own copy and grows it during the session; the
    /// app owns persistence (see ToolPermissionStore).
    public var alwaysAllowedTools: Set<String> = []
    /// Folders the claude session may never read, at any capability level.
    /// Enforced via permission deny rules (Read tool) and, for the full-agent
    /// level, additionally via the OS sandbox's denyRead (shell commands).
    public var privateFolders: [String] = ChatConfig.defaultPrivateFolders
    public init() {}

    public static let defaultPrivateFolders: [String] = [
        "~/Documents",
        "~/Desktop",
        "~/Downloads",
        "~/Pictures",
        "~/Library",
        "~/.ssh",
        "~/.aws",
        "~/.gnupg",
        "~/.kube",
        "~/.zsh_history",
        "~/.bash_history",
    ]
}

// `MicMode`, `BargeInMode`, `CapabilityLevel`, `ChatStatus` and `ChatTurn`
// moved to NatterProtocol in PR 2.1 (plan §3); re-exported below as
// `public typealias`es (ProtocolReexports.swift) so every call site in this
// file, and in speechtest/SpeechChatApp, compiles unchanged.

// MARK: - engine

/// The voice-conversation pipeline as one observable object:
///   mic → SpeechAnalyzer → claude (stream-json) → sentence-chunked TTS → speakers
///
/// One `claude` process lives for the whole conversation (context carries over).
/// Reply text streams in as deltas; each completed sentence is synthesized while
/// the previous one is still playing, so speech starts before the reply is done.
/// The TTS plays through the same AVAudioEngine that captures the mic, with
/// voice processing (echo cancellation) enabled — talk over the bot to interrupt.
///
/// All state changes flow through one event stream consumed by a single loop
/// on this actor (cooperative pool); the MainActor only ever sees coalesced
/// UISnapshot values — no shared mutable state across tasks.
public actor ChatEngine {
    public private(set) var status: ChatStatus = .idle { didSet { uiDirty = true } }
    /// The server. It owns the conversation (`ConversationState` + the reducer),
    /// the agent harness, the audio lease, the replay ring and the subscriber
    /// table — everything plan §1.1 gives `NatterServer` — since PR 6.1. Every
    /// event that moves the conversation goes through `conversationEvent(_:)`,
    /// which asks the server to reduce it and applies the effects it hands back;
    /// the engine keeps the client half of the same turn (the chunker, the cues,
    /// playback, the mic) until 6.2, and becomes a façade over the two halves in
    /// 6.3.
    ///
    /// Built in `init` and not in `startPipeline`, against the plan's wording. It
    /// holds the conversation, and the conversation exists before the pipeline
    /// does: `seedSnapshot`/`makeSnapshot` read the restored transcript, and
    /// `stop()` on a never-started engine must still return it. Two owners of one
    /// transcript for the length of a start is exactly the drift this move is
    /// removing. What `startPipeline` does own is the HARNESS (`launchHarness`)
    /// and the in-process client's lease claim — both of which need a live
    /// pipeline.
    private let server: SessionServer
    /// The version the last published snapshot was built from. `ConversationState`
    /// used to be a field here with `didSet { uiDirty = true }`; with the value
    /// inside the server, the same signal is a monotone counter compared here —
    /// see `flushSnapshotIfDirty`, which already does exactly this for
    /// `TranscriptLog.revision`, and `SessionServer.stateVersion` for why it is a
    /// counter rather than a callback.
    private var lastPublishedStateVersion: UInt64 = 0
    /// Read-only view for the snapshot, `stop()` and the dirty check. Every
    /// mutation goes through the reducer or `ConversationState`'s own transcript
    /// operations, which is what keeps the revisions honest.
    private var transcriptLog: TranscriptLog { server.transcript }
    private var partialText: String = "" { didSet { uiDirty = true } }
    /// Whether the mic is currently live. Always true in `.open` mode; in
    /// push-to-talk / toggle it tracks press state (drives the talk button).
    private var micOpen = true { didSet { uiDirty = true } }
    /// The claude session id backing this conversation (set once the session's
    /// init event arrives — same id when resuming) and what the CLI resolved
    /// this session's model to. Both are the harness's own facts and both live
    /// in `ConversationState` since PR 5.3; they reach the app through
    /// UISnapshot / EngineFinalState exactly as before.
    private var claudeSessionID: String? { server.claudeSessionID }
    private var activeModel: String? { server.activeModel }
    /// The tool-permission state machine: asks parked on the user (oldest
    /// first), the standing "always allow" rules, the own-announcement echo
    /// window and which ask the in-flight narration belongs to. A value in
    /// NatterApprovals since PR 5.2 (plan §3 Phase 5), hosted inside
    /// `ConversationState` since PR 5.3; the engine supplies the four things
    /// only it has — the harness handle, the cue player, the TTS pipeline and
    /// the recorder — by applying the returned effects in order (see
    /// `apply(_ effects: [ApprovalEffect])`).
    ///
    /// Reads through to the queue so the ~10 call sites below, the snapshot and
    /// the two cue schedulers keep their spelling.
    private var pendingApprovals: [PermissionAsk] { server.pendingApprovals }
    /// Every settled ask leaves the engine through here (PR 5.2b), which is what
    /// lets the app and the CLI persist an "always allow" whichever channel
    /// answered it. Before this, only the card's buttons reached
    /// `PermissionRuleStore.record`, so a rule said out loud lived for one
    /// session and the tool prompted again at the next launch.
    ///
    /// A `nonisolated let` callback and NOT a field on `UISnapshot`: snapshots
    /// coalesce, and the view model's rescue drain deliberately applies only the
    /// newest frame (H2/H8, `EngineViewModel.drainLatest`). Two decisions close
    /// together — parallel tool calls, or a decision landing while the MainActor
    /// is in one of the freezes the whole rescue path exists for — would lose
    /// one, and the thing lost would be a persisted rule: silently, which is the
    /// failure mode this commit is fixing. A callback cannot drop one.
    ///
    /// Called synchronously from inside `handle`, so it must not block and must
    /// not await; the app's implementation hops to the MainActor with a `Task`,
    /// exactly as `viewModel.diagnostics` does in the other direction.
    private nonisolated let onApprovalResolved: (@Sendable (ApprovalResolved) -> Void)?
    /// "Still waiting on you" and "still working", both pure state machines in
    /// NatterCues since PR 1.3 (their state, their durations and the reasoning
    /// for every number moved with them). The engine keeps the two seams that
    /// are genuinely its own: it reads the facts off itself each tick, and it
    /// applies the returned `CueAction`s — see `apply(_:)`.
    private var approvalHoldCue = ApprovalHoldCueScheduler(timings: ChatEngine.cueTimings)
    private var thinkingCue = ThinkingCueScheduler(timings: ChatEngine.cueTimings)
    /// Probe seam, in the same spirit as `SPEECHCHAT_NO_NARRATOR`: one factor
    /// scaling every thinking-cue duration in `CueTimings` (see `scaled(by:)`
    /// there for which ones, and why the rest are left alone), so a script can
    /// compress the whole ladder and still be testing its shape.
    ///
    /// It exists because the escalation is 45 seconds into an UNBROKEN think,
    /// and no probe can summon that from a live model on demand. Measured while
    /// building this: asking for `sleep 60` gets the command backgrounded and
    /// the turn ENDED at 14.7s — correct behaviour, and useless as a fixture;
    /// asking harder just reached for tools that needed approval, which
    /// suppresses this cue by design. Waiting on real agent latency would make
    /// the probe slow and flaky forever.
    ///
    /// 1.0 in every real session. Only the escalation ladder is run scaled —
    /// the "an ordinary turn stays silent" contract is checked at true timings,
    /// since that one is about the real numbers being right.
    private static let thinkingCueScale: Double = {
        guard let raw = ProcessInfo.processInfo.environment["SPEECHCHAT_THINK_CUE_SCALE"],
              let value = Double(raw), value > 0 else { return 1.0 }
        return value
    }()
    /// The scale applied once, at composition time, to the values that carry
    /// their own reasoning in `CueTimings`. One multiplication here replaces the
    /// twelve `N * thinkingCueScale` spellings this block used to hold.
    private static let cueTimings = CueTimings.production.scaled(by: thinkingCueScale)
    /// Lazily resolved announcement voice (see voice(for:)). Config is fixed
    /// for an engine's lifetime, so one resolution per engine is enough.
    private var announcementVoice: String?
    private var announcementVoiceResolved = false
    /// Paraphrases a tool argument into words the announcement can speak. On
    /// device, so a file path or a file's contents never leaves the machine
    /// to become a sentence.
    private lazy var narrator = ApprovalNarrator(log: { [weak self] line in
        Task { await self?.log(line) }
    })
    /// The in-flight narration's `Task`. WHICH ask it belongs to is state and
    /// lives in `approvals.narratingRequestID` (PR 5.2); a running task is not
    /// state, so it stayed here and `.cancelNarration` is how the queue reaches
    /// it. The queue has already decided whether this cancel is the right one —
    /// the engine just cancels what it holds.
    ///
    /// Kept here rather than in `tasks`: that array lives for the whole
    /// session and would collect one dead entry per approval.
    private var narration: Task<Void, Never>?
    /// How long the announcement waits on the narrator before speaking the
    /// deterministic line instead. Measured warm latency is ~0.3-0.75s, and
    /// the `approvalNeeded` cue has already sounded at t=0, so this is a
    /// pause after a signal rather than silence. It is a ceiling, not a
    /// delay: a phrase that arrives in 300ms is spoken at 300ms.
    private static let narrationDeadline = 0.8

    // MARK: snapshot stream (see UIBridge.swift)
    public nonisolated let snapshots: AsyncStream<UISnapshot>
    private nonisolated let snapshotOut: AsyncStream<UISnapshot>.Continuation
    /// Newest emitted snapshot, for the MainActor rescue path (see
    /// EngineViewModel.drainLatest). Written on every emission; internal so
    /// make() can hand it to the VM. Cheap: one NSLock + a COW struct copy.
    nonisolated let latestSnapshot = LockedBox<UISnapshot?>(nil)
    private var uiDirty = false
    private var lastPublishedRevision: UInt64 = 0
    private var snapshotSeq: UInt64 = 0

    private let config: ChatConfig
    private let clock: any EngineClock
    private let tickSource: any TickSource
    private let backends: PipelineBackends
    private let traceSinks: [any TraceSink]?
    private let cues: any CuePlayer

    /// `restoredTranscript` pre-populates the transcript for display; it is
    /// not re-sent to claude. `restoredPendingSpeech` restores speech captured
    /// from a torn-down engine (config-change swaps) so the user's words
    /// survive the swap — it reappears on the preview line as an unsent
    /// utterance, ready to send.
    /// `clock` is every time read the engine makes (stamps, idle timers, cue
    /// deadlines); `tickSource` produces the 250 ms tick. Defaults are the
    /// production pair; tests pass `ManualClock` + `ManualTickSource`.
    /// `backends` builds the audio graph, recognizer, synthesizer and harness
    /// (`.live` today's devices and processes; `.headless` for a Mac without
    /// audio; tests mix nulls with a `ScriptedHarness`). `traceSinks` replaces
    /// the environment-resolved recorder sinks when given (a test's
    /// `InMemorySink`); nil keeps `TraceConfig.fromProcessEnvironment()`.
    /// `cues` plays the soft session/turn/approval sounds (`config.auditoryCues`
    /// gates most call sites, as before); defaults to `SystemCuePlayer()`
    /// (NSSound), tests pass a `RecordingCuePlayer`.
    /// `onApprovalResolved` is called once for every ask the user settles,
    /// whatever answered it — a spoken "always allow", a typed one, or the card's
    /// buttons — so the standing rule is persisted the same way in all three
    /// cases (PR 5.2b; ADR 0010 §4). See the property for why it is a callback
    /// rather than a field on the snapshot.
    public init(config: ChatConfig,
                restoredTranscript: [ChatTurn] = [],
                restoredPendingSpeech: String? = nil,
                clock: any EngineClock = SystemClock(),
                tickSource: any TickSource = ThreadTickSource(),
                backends: PipelineBackends = .live,
                traceSinks: [any TraceSink]? = nil,
                cues: any CuePlayer = SystemCuePlayer(),
                onApprovalResolved: (@Sendable (ApprovalResolved) -> Void)? = nil) {
        self.onApprovalResolved = onApprovalResolved
        self.config = config
        self.clock = clock
        self.tickSource = tickSource
        self.backends = backends
        self.traceSinks = traceSinks
        self.cues = cues
        self.startedAt = clock.now
        self.utteranceAssembler = UtteranceAssembler(now: clock.now)
        self.bargeInMode = config.bargeIn
        // The harness factory, not a harness: `startPipeline` asks the server to
        // launch one (and `stopInternal` to shut it down), so the server owns the
        // agent session for the whole of its life (§1.4).
        self.server = SessionServer(
            conversation: ConversationState(
                restoredTranscript: Self.normalizeRestored(restoredTranscript),
                alwaysAllowedTools: config.alwaysAllowedTools
            ),
            harnessFactory: { try backends.harness(config) }
        )
        let (stream, continuation) =
            AsyncStream<UISnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.snapshots = stream
        self.snapshotOut = continuation
        if let pending = Self.normalizePending(restoredPendingSpeech) {
            utteranceAssembler.finals = [pending]  // property observers do not fire in init;
            partialText = pending                  // the VM seed carries the same values.
        }
    }

    deinit {
        // The runtime does NOT finish an AsyncStream when its continuation
        // is released — finish explicitly, or a consumer parked on
        // `snapshots` after this engine dies waits forever, pinning the
        // stream storage and its last buffered snapshot (a full transcript
        // copy). Empirically verified on this toolchain. (H2)
        snapshotOut.finish()
    }

    /// Shared with the VM seed: restored turns are forced complete.
    public nonisolated static func normalizeRestored(_ turns: [ChatTurn]) -> [ChatTurn] {
        turns.map { turn in
            var complete = turn
            complete.isComplete = true
            return complete
        }
    }

    /// Shared with the VM seed: same trim/empty-drop the old
    /// restorePendingSpeech(_:) applied.
    public nonisolated static func normalizePending(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// The snapshot a fresh engine's view model must be seeded with —
    /// byte-equal to the engine's own initial state (same normalization, same
    /// zero revisions), so the VM's revision guard suppresses the first
    /// re-publish and AppModel's isRestoring window keeps working. (H9)
    /// claudeSessionID is deliberately nil (the engine's init never sets it;
    /// a non-nil seed would push a redundant store write on every selection).
    public nonisolated static func seedSnapshot(
        restoredTranscript: [ChatTurn],
        restoredPendingSpeech: String?,
        bargeIn: BargeInMode = .full
    ) -> UISnapshot {
        let pending = normalizePending(restoredPendingSpeech)
        return UISnapshot(
            status: .idle,
            transcript: normalizeRestored(restoredTranscript),
            transcriptRevision: 0,
            structureRevision: 0,
            partialText: pending ?? "",
            micOpen: true,
            bargeIn: bargeIn,
            claudeSessionID: nil,
            activeModel: nil,
            pendingApprovals: [],
            pendingSpeechText: pending,
            seq: 0,                    // first real emission is 1 (see apply's seq guard)
            emittedAt: Date()
        )
    }

    /// The only sanctioned construction path outside tests: engine + seeded
    /// view model built together, pump attached, impossible to mis-pair.
    @MainActor
    public static func make(
        config: ChatConfig,
        restoredTranscript: [ChatTurn] = [],
        restoredPendingSpeech: String? = nil,
        clock: any EngineClock = SystemClock(),
        tickSource: any TickSource = ThreadTickSource(),
        backends: PipelineBackends = .live,
        traceSinks: [any TraceSink]? = nil,
        cues: any CuePlayer = SystemCuePlayer(),
        onApprovalResolved: (@Sendable (ApprovalResolved) -> Void)? = nil
    ) -> (engine: ChatEngine, viewModel: EngineViewModel) {
        let viewModel = EngineViewModel(seed: seedSnapshot(
            restoredTranscript: restoredTranscript,
            restoredPendingSpeech: restoredPendingSpeech,
            bargeIn: config.bargeIn
        ))
        let engine = ChatEngine(
            config: config,
            restoredTranscript: restoredTranscript,
            restoredPendingSpeech: restoredPendingSpeech,
            clock: clock,
            tickSource: tickSource,
            backends: backends,
            traceSinks: traceSinks,
            cues: cues,
            onApprovalResolved: onApprovalResolved
        )
        viewModel.attach(to: engine.snapshots, rescue: engine.latestSnapshot)
        // The VM's UI-lag instrumentation lands in the SAME flight recorder as
        // the engine's own lines. noteExternal is nonisolated and yields an
        // .appNote, whose handler only log()s — no UI state touched, so no
        // snapshot emission and no feedback loop. Lines yielded while the
        // engine is not running are dropped, as for the waker's stats.
        viewModel.diagnostics = { [weak engine] line in engine?.noteExternal(line) }
        return (engine, viewModel)
    }

    // MARK: events

    private enum Event {
        case transcript(text: String, isFinal: Bool)
        case micLevel(Float)
        case tick(produced: Date)
        case forceSend
        case manualInterrupt
        case setBargeIn(BargeInMode)
        case micPress
        case micRelease
        case micToggle
        case userText(String)
        case claudeReady(session: String, model: String?)
        case claudeDelta(String)
        case claudeBlockDone
        case claudeToolUse(name: String)
        case permissionAsk(PermissionAsk)
        case permissionCancelled(requestID: String)
        case permissionDecision(requestID: String, decision: PermissionDecision)
        case claudeTurnDone(isError: Bool, message: String?)
        case claudeFailed(String)
        case sttFailed(String)
        case audioConfigChanged
        case spokenStart
        case spokenEnd(cancelled: Bool, type: SpeechType)
        case appNote(String)
        /// Quiescence sentinel for `drain()` — carries no state and is never
        /// logged (see the seam at the end of this file).
        case drainMarker(UInt64)
    }

    // MARK: pipeline objects (nil while stopped)

    private var running = false
    /// Bumped by every start() and stopInternal(). Lets code that resumes after
    /// an await (startPipeline's setup steps, the event-loop task) detect that
    /// the pipeline it belongs to has been stopped or superseded in the
    /// meantime, so an in-flight start can never wire up a mic tap or the
    /// claude/TTS subprocesses on an engine that was already stopped.
    private var generation = 0
    /// The four backends, built by `backends` in startPipeline (PR 0.6). The
    /// audio graph, player, tap and device-change observer live behind
    /// `audioBackend`; the analyzer, transcriber and their input stream
    /// behind `speechSource`. The agent session is `harness` since PR 2.2 —
    /// it is one `AgentHarness` among possible others, not "the claude".
    private var audioBackend: (any AudioBackend)?
    private var speechSource: (any SpeechSource)?
    /// The agent session moved into `SessionServer` in PR 6.1 (§1.4: "`claude:
    /// ClaudeStream?` → `HarnessSession` owned per conversation — the thing that
    /// becomes plural"). `startPipeline` still builds the pump around the stream
    /// `server.launchHarness()` returns, so the events reach this actor in exactly
    /// the order and on exactly the task they always did.
    private var synthesizer: (any Synthesizer)?
    /// This process's client identity. One client, in-process, holding the audio
    /// lease for the session (plan §1.5: "a lone client claims on start and
    /// behaves exactly as today"). Per-install persistence is the app's when there
    /// is a second device to tell apart from this one.
    private let clientID = ClientID()
    /// The Event-stream continuation, boxed so the nonisolated control funcs
    /// can yield without touching the actor. Set in startPipeline, cleared in
    /// stopInternal; yield on a finished/cleared stream is a safe no-op. (G1)
    private nonisolated let eventBox = LockedBox<AsyncStream<Event>.Continuation?>(nil)
    /// `drain()` callers waiting on their sentinel, by id (the seam at the
    /// bottom of this file). Nonisolated and lock-guarded for the same reason
    /// `eventBox` is: the caller is not on the actor.
    private nonisolated let drainWaiters =
        LockedBox<[UInt64: CheckedContinuation<Void, Never>]>([:])
    private nonisolated let drainCounter = LockedBox<UInt64>(0)
    /// The two-stage TTS pipeline (`NatterSpeech.SpeechPipeline`), built in
    /// `startPipeline` and torn down in `stopInternal`. Moved from a bare
    /// `sentenceBuilder` continuation in PR 4.2 (plan §3 Phase 4); `speak()`
    /// still does its own `turnSentenceCount` accounting and just calls
    /// `enqueue(_:)`.
    private var speechPipeline: SpeechPipeline?
    private var tasks: [Task<Void, Never>] = []
    /// Interruption epoch: bumping it invalidates every queued/playing sentence.
    private let epoch = Epoch()
    private var aecActive = false
    /// The running tick stream (cancelled on stop).
    private var tickHandle: TickHandle?
    private var tickCount = 0
    /// App Nap / timer-coalescing suppression for the engine's lifetime.
    private var activityToken: NSObjectProtocol?

    // MARK: conversation state (mutated only from the event loop / actor)

    /// Finals/volatile/lastActivity/lastSentUtterance/lastSentFinals — moved
    /// to NatterUtterance as `UtteranceAssembler` in PR 3.2 (plan §3). See its
    /// type doc for why `lastActivity` moved in alongside the text state.
    private var utteranceAssembler: UtteranceAssembler
    private var speaking = false
    /// `inTurn`, `turnEpoch`, `turnStartedAt`, `turnSentenceCount`,
    /// `turnAudioFinishedCount`, `endOfSpeechCuePending`, `turnsAppended`, the
    /// two current turn ids and `pendingInterruptAcks` moved into
    /// `ConversationState` in PR 5.3 (plan §3 Phase 5.3). The ~20 `inTurn` reads
    /// below keep their spelling through this; the rest read `conversation.*`.
    private var inTurn: Bool { server.inTurn }
    /// The sentence buffer the chunker consumes. Deliberately NOT in
    /// `ConversationState`: plan §1.4 puts `SentenceChunker` on the client
    /// ("`replyBuffer`, sentence extraction → `SentenceChunker` on
    /// `replyDelta`/`replyBlockDone` | C") and §1.2 forbids a server module
    /// importing NatterSpeech, so the reducer emits `.replyText`/`.replyFlush`/
    /// `.replyDiscard` and this is what they act on. 6.2 moves it to the client
    /// with the chunker, where the wire's `replyDelta` already puts it.
    private var replyBuffer = ""
    // Without echo cancellation, transcripts of the bot's own voice keep
    // arriving for a while after playback ends (recognition lags the audio).
    // Stays here (not NatterVoiceGate): it gates a transcript event, paired
    // with announcementEcho, and touches no mic-level/threshold math — see
    // VoiceGate's type doc for the same call on `echoCooldownUntil`.
    private var echoCooldownUntil = Date.distantPast
    /// Noise floor / speech-sample calibration and the two-signal endpoint
    /// arbiter — moved to NatterVoiceGate as `VoiceGate` in PR 3.3 (plan §3).
    private var voiceGate = VoiceGate()

    /// Mic gate for push-to-talk / toggle: when closed, the tap drops buffers
    /// before STT and level metering (read on the audio thread, flipped on
    /// the engine actor). Always open in `.open` mode.
    ///
    /// TWO independent reasons close it, combined in `refreshMicGate()`:
    /// `micArmed` (the user's mic mode) and `speechMuted` (barge-in off, reply
    /// audio playing). Never write the gate directly — the other reason would
    /// be silently dropped. The audio-thread ground truth stays here (plan §3
    /// PR 3.5); `micArmed`/`speechMuted`/`speechMuteUntil` moved to
    /// NatterVoiceGate as `MicGatePolicy`, which only ChatEngine's
    /// `refreshMicGate()`/`openMic()`/`closeMicAndSend()` call into.
    private let micGate = GateFlag(open: true)
    private var micGatePolicy = MicGatePolicy()
    /// Live barge-in policy. Seeded from `config.bargeIn` and then owned here:
    /// the app flips it mid-session through `setBargeIn`, without the engine
    /// rebuild a config change would cost. (Same seed-only contract as
    /// `alwaysAllowedTools`.) Named `bargeInMode` because `bargeIn(cause:)` is
    /// a method on this type.
    private var bargeInMode: BargeInMode { didSet { uiDirty = true } }
    /// Set when a gated-mode close requested a send. The tick loop flushes it
    /// once the recognizer's tail has settled (or a ceiling passes) — a
    /// state-checked flush instead of the audited fire-and-forget 600ms timer
    /// that couldn't be cancelled by a reopen and was silently dropped
    /// whenever a turn happened to be in flight.
    private var micClosePendingAt: Date?
    private var lastTranscriptEventAt = Date.distantPast
    private var lastFinalAt = Date.distantPast
    /// Event-loop latency watchdog: ticks arrive every 250ms, so a large gap
    /// between consecutive tick *handlings* means the MainActor was blocked
    /// (observed in the field: a 13.5s stall queued every event, then burst).
    private var lastTickAt = Date.distantPast
    private var lastHoldLogAt = Date.distantPast
    private var lastLagLogAt = Date.distantPast
    /// Rate limit for "the mic said something and barge-in off dropped it" —
    /// one line per couple of seconds is enough to diagnose "it stopped
    /// hearing me" without burying the trace under a noisy room.
    private var lastBargeOffLogAt = Date.distantPast

    // MARK: debug log
    //
    // Every meaningful event and state transition, one compact line each, so
    // intermittent field bugs ("it stopped hearing me") can be diagnosed from
    // a real trace instead of guesses. Rotates at ~2MB on engine start.

    /// Open between commitStart and stopInternal. The prose sink is the old
    /// debug log, byte-identical (LegacyProseSink owns the path's rotation);
    /// a JSONL sink is added when SPEECHCHAT_EVENT_LOG names a path. ADR 0006.
    private var recorder: FlightRecorder?
    private let startedAt: Date

    private func openDebugLog() {
        // Overridable (SPEECHCHAT_DEBUG_LOG, resolved in TraceConfig) so a
        // probe can own its recorder outright. The shared default is written
        // by the GUI app AND every CLI session at once, and rotation DELETES
        // it — so a script trying to isolate its own run by byte offset gets
        // a truncated or foreign slice whenever the app happens to be open.
        // Verified the hard way: two false regressions in a row from a log
        // the running app was appending to.
        let sinks: [any TraceSink]
        if let traceSinks {
            sinks = traceSinks      // injected (a test's InMemorySink): no env read
        } else {
            let trace = TraceConfig.fromProcessEnvironment()
            var resolved: [any TraceSink] = []
            if let url = trace.legacyLogURL { resolved.append(LegacyProseSink(url: url)) }
            if let url = trace.jsonlURL { resolved.append(JSONLSink(url: url)) }
            sinks = resolved
        }
        recorder = FlightRecorder(epoch: startedAt, sinks: sinks)
        record(.engineStart(
            capability: config.capability.rawValue,
            tts: config.ttsEngine.rawValue,
            aecRequested: config.echoCancellation,
            thinkCueScale: Self.thinkingCueScale))
    }

    /// A typed event; the legacy sink renders it as the line it replaced.
    private func record(_ kind: EventKind) {
        recorder?.record(kind, at: clock.now)
    }

    /// A prose line not yet converted to a typed kind (`.raw` is migration
    /// debt: families convert one PR at a time, each pinned by a golden test).
    private func log(_ line: String) {
        record(.raw(line))
    }

    /// One line per meaningful event. High-frequency noise (mic levels, ticks,
    /// per-token deltas) is skipped; state context rides along where it helps.
    private func logEvent(_ event: Event) {
        guard recorder != nil else { return }
        switch event {
        case .micLevel, .tick, .claudeDelta, .drainMarker:
            break
        case .transcript(let text, let isFinal):
            log("stt \(isFinal ? "FINAL" : "vol  ") [spk=\(speaking ? 1 : 0) turn=\(inTurn ? 1 : 0) fin=\(utteranceAssembler.finals.count)] \(String(text.prefix(70)))")
        case .forceSend:
            log("key  forceSend")
        case .manualInterrupt:
            log("key  manualInterrupt")
        case .setBargeIn(let mode):
            log("key  setBargeIn \(mode.rawValue)")
        case .micPress:
            log("key  micPress")
        case .micRelease:
            log("key  micRelease")
        case .micToggle:
            log("key  micToggle")
        case .userText(let text):
            log("text \(String(text.prefix(60)))")
        case .claudeReady(let session, let model):
            log("clde ready \(session.prefix(8)) model=\(model ?? "?")")
        case .claudeBlockDone:
            log("clde blockDone")
        case .claudeToolUse(let name):
            log("clde tool \(name)")
        case .permissionAsk(let ask):
            log("perm ASK \(ask.toolName) [\(ask.requestID.prefix(8))] \(String(ask.inputSummary.prefix(60)))")
        case .permissionCancelled(let requestID):
            log("perm cancelled [\(requestID.prefix(8))]")
        case .permissionDecision(let requestID, let decision):
            log("perm decide \(decision.rawValue) [\(requestID.prefix(8))]")
        case .claudeTurnDone(let isError, _):
            log("clde turnDone err=\(isError)")
        case .claudeFailed(let reason):
            log("clde FAILED \(reason)")
        case .sttFailed(let reason):
            log("stt  FAILED \(reason)")
        case .audioConfigChanged:
            log("AUDIO CONFIG CHANGED (device/route switch)")
        case .spokenStart:
            log("play start")
        case .spokenEnd(let cancelled, let type):
            log("play end \(type.rawValue)\(cancelled ? " (cancelled)" : "")")
        case .appNote:
            break                      // the handler logs it; don't double-log
        }
    }

    // MARK: lifecycle

    /// CLI start: commits, then awaits the full pipeline startup — "start
    /// returned" still means "pipeline ready or status == .failed", which
    /// the CLI's post-start failure check (H1) depends on.
    public func start() async {
        guard let gen = commitStart() else { return }
        await runStartPipeline(generation: gen)
    }

    /// GUI start: commits synchronously, then spawns the UNBOUNDED pipeline
    /// startup (mic-permission dialog, STT model download) into a
    /// fire-and-forget task — exactly today's AppModel
    /// `Task { await engine.start() }` shape, moved inside the engine so
    /// the commit is ordered BEFORE the task fires. Returns immediately, so
    /// the AppModel lifecycle chain is never blocked behind it; a stop()
    /// ordered after it observes running == true and aborts the in-flight
    /// startup via the existing generation machinery (checkStillStarting at
    /// every resume) — today's stop-during-start semantics, unchanged.
    /// Deliberately NOT appended to `tasks`: cancelling a task parked in
    /// requestAccess / model download is an untested semantic change; the
    /// generation machinery is the abort mechanism, as today.
    public func beginStart() {
        guard let gen = commitStart() else { return }
        Task { await self.runStartPipeline(generation: gen) }
    }

    /// Synchronous start prefix: flips `running`, bumps the generation,
    /// sets `.starting`, arms the mic per mode. nil = already running.
    private func commitStart() -> Int? {
        guard !running else { return nil }
        running = true
        generation &+= 1
        let gen = generation
        status = .starting
        openDebugLog()
        // An occluded GUI app gets App Nap'd: macOS coalesces its timers and
        // starves its queues. Field trace: the main-queue tick timer gapped
        // 43.9s while the app "worked, but extremely slowly" behind another
        // window. A live voice conversation is latency-critical — declare it,
        // for the engine's lifetime.
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical],
            reason: "live voice conversation"
        )
        // Belt and suspenders with the app-level fix: clear any inherited
        // Darwin background clamp (observed via `swift run`: whole process
        // at PRI 4 → all queues frozen for tens of seconds under load) and
        // record the before/after state in the trace.
        let clampBefore = getpriority(PRIO_DARWIN_PROCESS, 0)
        setpriority(PRIO_DARWIN_PROCESS, 0, 0)
        log("darwin-bg clamp: before=\(clampBefore) after=\(getpriority(PRIO_DARWIN_PROCESS, 0))")
        // Push-to-talk / toggle sessions start with the mic gated shut — the
        // user opens it per utterance. Open mode listens from the start.
        micGatePolicy.micArmed = !config.micMode.isGated
        refreshMicGate()
        if config.micMode.isGated { log("mic mode \(config.micMode.rawValue): starting gated") }
        if bargeInMode != .full { log("barge-in \(bargeInMode.rawValue)") }
        flushSnapshotIfDirty()   // .starting + micOpen reach the UI before the long startup
        return gen
    }

    /// The long half: today's do/catch around startPipeline, verbatim.
    private func runStartPipeline(generation gen: Int) async {
        defer { flushSnapshotIfDirty() }
        do {
            try await startPipeline(generation: gen)
            if running, generation == gen {
                status = .listening
                // Once per activation — the pipeline is up and the mic is
                // live. Deliberately here and not in openMic(): a gated-mode
                // unmute happens per utterance and must stay silent.
                if config.auditoryCues { cues.play(.session(.ready)) }
            }
        } catch is StartAborted {
            // stop() ran while startPipeline() was suspended; stopInternal()
            // already tore down everything that had been wired up and set the
            // status — nothing more to do here.
        } catch {
            if running, generation == gen {
                stopInternal()
                status = .failed(error.localizedDescription)
            }
        }
    }

    // dedupNormalize/fillerWords/dedupWords/dedupMerge/appendFinalDeduped moved
    // to NatterUtterance as `UtteranceAssembler` statics/methods in PR 3.2
    // (plan §3); call sites below use `UtteranceAssembler.dedupNormalize` or
    // `utteranceAssembler.appendFinalDeduped`.

    /// Tears everything down; safe to call more than once. Returns the
    /// authoritative state — engine swaps and the termination path MUST
    /// consume this instead of the (coalescing-stale) VM mirror.
    /// No internal awaits: atomic on the actor. (G3)
    ///
    /// FIELD-CAPTURE ORDER IS LOAD-BEARING (review P4/F3):
    /// - `status` and `pendingSpeechText` BEFORE stopInternal() — it clears
    ///   `finals`/`volatileText` (pendingSpeech's source), and stop()
    ///   overwrites status with .idle;
    /// - `transcript` and `claudeSessionID` AFTER it — stopInternal's
    ///   markAssistantTurnComplete() is the LAST transcript mutation, and a
    ///   pre-capture would make settleConversation persist an
    ///   isComplete=false last turn that the still-bound mirror sink then
    ///   contradicts (nondeterministic store content + a spurious updatedAt
    ///   sidebar reorder on every plain Stop). stopInternal never clears the
    ///   transcript or claudeSessionID.
    @discardableResult
    public func stop() -> EngineFinalState {
        let preStatus = status
        let prePending = pendingSpeechText
        if running { stopInternal() }
        status = .idle
        flushSnapshotIfDirty()
        return EngineFinalState(
            status: preStatus,
            transcript: transcriptLog.turns,
            claudeSessionID: claudeSessionID,
            pendingSpeechText: prePending
        )
    }

    /// Space-equivalent: send accumulated speech now (arms if not yet finalized).
    public nonisolated func sendNow() {
        eventBox.get()?.yield(.forceSend)
    }

    /// Manual barge-in: stop playback and cancel the in-flight reply.
    public nonisolated func interrupt() {
        eventBox.get()?.yield(.manualInterrupt)
    }

    /// Change the barge-in policy mid-session — no engine rebuild, no claude
    /// restart, so it can be flipped in the middle of a reply. Every other
    /// ChatConfig field costs an engine swap; this one is a control call
    /// because the point of it is being reachable the moment the room gets
    /// noisy (see issue #18).
    public nonisolated func setBargeIn(_ mode: BargeInMode) {
        eventBox.get()?.yield(.setBargeIn(mode))
    }

    /// Push-to-talk press: opens the mic (and interrupts a playing reply).
    /// No-op in `.open` mode; in `.toggle` mode it behaves like micToggle().
    public nonisolated func micPress() {
        eventBox.get()?.yield(.micPress)
    }

    /// Push-to-talk release: closes the mic and sends what was said (after a
    /// short grace so the recognizer can deliver the tail). `.pushToTalk` only.
    public nonisolated func micRelease() {
        eventBox.get()?.yield(.micRelease)
    }

    /// Mode-agnostic single press (AirPods stem, toggle key): opens the mic
    /// if closed, closes-and-sends if open. No-op in `.open` mode.
    public nonisolated func micToggle() {
        eventBox.get()?.yield(.micToggle)
    }

    /// App-layer components (the event-loop waker) drop their diagnostics
    /// into the same flight recorder, keeping freeze forensics on one
    /// timeline. Callable from any thread; routed through the event stream so
    /// the log write happens on the actor. Lines arriving while the engine is
    /// not running are dropped (same as the old nil-file-handle no-op).
    public nonisolated func noteExternal(_ line: String) {
        eventBox.get()?.yield(.appNote(line))
    }

    /// Recognized-but-unsent speech (finalized segments plus the volatile
    /// tail) — what an engine swap would otherwise destroy. nil when empty.
    public var pendingSpeechText: String? { utteranceAssembler.pendingSpeechText }

    /// Answers a pending tool-permission prompt. Same shape as the other
    /// control funcs: yields into the event stream, so it is delivered even
    /// while the actor is busy.
    public nonisolated func decidePermission(requestID: String, _ decision: PermissionDecision) {
        eventBox.get()?.yield(.permissionDecision(requestID: requestID, decision: decision))
    }

    /// Send a typed message (bypasses STT) — used by the app's text field.
    public nonisolated func sendText(_ text: String) {
        eventBox.get()?.yield(.userText(text))
    }

    // MARK: pipeline setup

    private struct StartAborted: Error {}

    /// stop() (or a newer start) may run while startPipeline() is suspended at
    /// an await. Every resume must re-check before touching `self` or creating
    /// more resources, otherwise the aborted start would finish wiring up a
    /// live mic tap plus the claude/TTS subprocesses that nothing ever tears
    /// down again.
    private func checkStillStarting(_ gen: Int) throws {
        guard running, generation == gen else { throw StartAborted() }
    }

    /// Makes sure the Python environment behind kokoro/qwen exists, building
    /// it if it does not. Blocking rather than falling back to the `apple`
    /// voice: a silently substituted voice reads as a bug, and the wait is
    /// once per machine.
    ///
    /// The decision logic (resolve → toolchain check → provision → verify)
    /// moved to `NatterSpeech.LocalVoiceProvisioner.ensureInstalled()` in PR
    /// 4.5 (plan §3 Phase 4); this loop supplies what only the actor can —
    /// the abort check between frames, the trace lines, the transcript
    /// notice (the command goes there because the status capsule is one
    /// truncating line), and the published status.
    private func ensureLocalVoicesInstalled(_ gen: Int) async throws {
        guard config.ttsEngine != .apple else { return }
        do {
            for try await progress in LocalVoiceProvisioner.ensureInstalled() {
                switch progress {
                case .alreadyInstalled:
                    return
                case .starting:
                    log("local voices: no usable venv, provisioning \(VenvSetup.managedVenv.path)")
                    appendNotice("Setting up the local voices — a one-time download of about a gigabyte. "
                        + "The conversation starts as soon as it finishes.")
                    status = .installing("Setting up local voices…")
                    flushSnapshotIfDirty()
                case .step(let line):
                    try checkStillStarting(gen)
                    log("venv: \(line)")
                    status = .installing("Setting up local voices — \(Self.abbreviate(line))")
                    flushSnapshotIfDirty()
                case .finished:
                    try checkStillStarting(gen)
                    log("local voices: ready")
                    appendNotice("Local voices are ready.")
                    status = .starting
                    flushSnapshotIfDirty()
                }
            }
        } catch let failure as LocalVoiceProvisioner.InstallFailure {
            if let notice = failure.notice { appendNotice(notice) }
            throw CLIError(failure.message)
        }
    }

    /// The status capsule is one truncating line, and pip/uv progress lines
    /// are long — keep the informative head of one.
    private static func abbreviate(_ line: String) -> String {
        line.count <= 48 ? line : String(line.prefix(47)) + "…"
    }

    private func startPipeline(generation gen: Int) async throws {
        // Before anything else: a first install is a multi-minute download,
        // and holding an open mic and a warmed analyzer through it would be
        // pure waste.
        if backends.provisionsLocalVoices { try await ensureLocalVoicesInstalled(gen) }
        try await backends.microphoneAuthorization()
        try checkStillStarting(gen)

        // Built prepared — model download, analyzer, format negotiation — by
        // the factory (SpeechAnalyzerSource for the live pair), so this one
        // re-check covers what used to be three around the same awaits.
        let speechSource = try await backends.speechSource(config)
        try checkStillStarting(gen)
        self.speechSource = speechSource

        // Preheat the analyzer (model load, ANE warmup) so the FIRST
        // utterance doesn't pay the cold-start penalty — Apple-recommended
        // (forum thread 794720: finalization 2.2s → 1.45s average with
        // preheat). Best-effort: a failure here only costs the optimization.
        try? await speechSource.preheat()
        try checkStillStarting(gen)

        // The graph (engine, player, fixed 48 kHz mono playback connection)
        // and the AEC attempt live in AVAudioBackend.configure; the report
        // comes back here so the trace lines stay the engine's.
        let audioBackend = try backends.audio()
        let report = try audioBackend.configure(echoCancellation: config.echoCancellation)
        self.audioBackend = audioBackend
        if let failure = report.aecFailure {
            log("AEC enable FAILED: \(failure)")
        }
        aecActive = report.aecActive
        // The trace previously carried only aecRequested (the config), never
        // whether voice processing actually engaged.
        log("aec active=\(aecActive ? 1 : 0) requested=\(config.echoCancellation ? 1 : 0)")

        let (events, eventBuilder) = AsyncStream<Event>.makeStream()
        eventBox.set(eventBuilder)

        try installMicTap()

        // A default-device change stops the graph (why, and what it did to
        // transcription in the field: AVAudioBackend.observeConfigurationChanges);
        // it is handled on the engine's own loop like every other event.
        audioBackend.observeConfigurationChanges {
            eventBuilder.yield(.audioConfigChanged)
        }

        try audioBackend.start()
        try await speechSource.start()
        // If stop() ran during the await above it already removed the tap,
        // stopped the audio engine, and finished the streams — abort before
        // spawning the claude/TTS subprocesses.
        try checkStillStarting(gen)

        // The server owns the agent session since PR 6.1; this is still the same
        // `backends.harness(config)` call, made through the factory it was handed
        // in `init`, in the same position.
        let harnessEvents = try server.launchHarness()
        // One client, one microphone: claim the audio lease here, with a TTL
        // longer than any session (see `SessionServer.Options.audioLeaseTTL`), so
        // the spoken-answer rule (ADR 0010 §3) has a holder to compare against and
        // nothing about today's behaviour changes.
        server.claim(
            LeaseClaim(role: .audio, ttl: SessionServer.Options().audioLeaseTTL),
            from: clientID, name: "this Mac", now: clock.now)
        // Persistent TTS process for the local engines, the system synthesizer
        // for `apple` — the choice is PipelineBackends.live's, as is the
        // harness launch spec above.
        let synthesizer = try backends.synthesizer(config)
        self.synthesizer = synthesizer

        // Pipeline pumps run above default priority: under heavy CPU load
        // (TTS model loads) default-priority detached tasks starved for 10s+
        // in the field, freezing transcription delivery mid-conversation.
        tasks.append(Task.detached(priority: .userInitiated) {
            for await harnessEvent in harnessEvents {
                switch harnessEvent {
                case .ready(let session, let model):
                    eventBuilder.yield(.claudeReady(session: session, model: model))
                case .delta(let text): eventBuilder.yield(.claudeDelta(text))
                case .blockDone: eventBuilder.yield(.claudeBlockDone)
                case .toolUse(let name): eventBuilder.yield(.claudeToolUse(name: name))
                case .permissionAsk(let ask): eventBuilder.yield(.permissionAsk(ask))
                case .permissionCancelled(let requestID): eventBuilder.yield(.permissionCancelled(requestID: requestID))
                case .turnDone(let isError, let message): eventBuilder.yield(.claudeTurnDone(isError: isError, message: message))
                case .died(let reason): eventBuilder.yield(.claudeFailed(reason))
                }
            }
        })

        // TTS pipeline: sentences → (generate wav) → wavs → (play). Two stages
        // so the next sentence is synthesized while the current one plays.
        // Extracted to NatterSpeech.SpeechPipeline in PR 4.2 (plan §3 Phase
        // 4); `convert`/`play` close over this scope's `audioBackend` since
        // NatterSpeech does not depend on NatterAudio, and `onSpokenStart`/
        // `onSpokenEnd` still just yield into this engine's own event stream,
        // exactly as the inlined tasks used to.
        let (pipeline, pipelineTasks) = SpeechPipeline.start(
            synthesizer: synthesizer,
            epoch: epoch,
            playbackFormat: audioBackend.playbackFormat,
            convert: { wav, format in convertWavToBuffer(at: wav, format: format) },
            play: { buffer, isCurrent in await audioBackend.play(buffer, whileCurrent: isCurrent) },
            onSpokenStart: { eventBuilder.yield(.spokenStart) },
            onSpokenEnd: { cancelled, type in eventBuilder.yield(.spokenEnd(cancelled: cancelled, type: type)) }
        )
        self.speechPipeline = pipeline
        tasks.append(contentsOf: pipelineTasks)

        tasks.append(Task.detached(priority: .userInitiated) {
            do {
                for try await result in speechSource.results {
                    eventBuilder.yield(.transcript(text: result.text, isFinal: result.isFinal))
                }
                // The results sequence ending mid-session means transcription
                // is dead — surface it instead of going silently deaf.
                eventBuilder.yield(.sttFailed("transcription stream ended unexpectedly"))
            } catch {
                eventBuilder.yield(.sttFailed(error.localizedDescription))
            }
        })

        // The tick is the engine's spine (endpointing, gated flush, watchdog,
        // heartbeat). Why it is a dedicated raw thread in production is
        // documented on ThreadTickSource (NatterSupport), where the thread
        // moved verbatim in PR 0.4. The produced timestamp lets the handler
        // measure producer-to-consumer latency directly.
        tickHandle = tickSource.start(interval: 0.25) { produced in
            eventBuilder.yield(.tick(produced: produced))
        }

        // Event loop: consumes the merged stream on the engine actor so every
        // state mutation and snapshot emission happens in one place. Events
        // already buffered in the stream when stopInternal() finishes it are
        // still delivered afterward — the generation check drops them so a
        // stale transcript/tick can't repopulate state cleared by the stop
        // (and then get auto-sent into the next session).
        //
        // An actor-isolated method, so every handle(event) is a synchronous
        // actor call — the guard and the handle stay one atomic stretch.
        // Strong self is deliberate: stopInternal's finish()+cancel() ends
        // the loop deterministically, releasing the actor. (G5)
        tasks.append(Task { await self.run(events: events, generation: gen) })

        // Warm the approval narrator alongside the rest of startup. Cold, the
        // first phrase costs ~1.5s and would be paid by the first approval —
        // exactly the moment the user is waiting on the question.
        let narrator = self.narrator
        tasks.append(Task.detached { await narrator.prewarm() })
    }

    private func run(events: AsyncStream<Event>, generation gen: Int) async {
        for await event in events {
            guard running, generation == gen else { break }
            handle(event)
        }
    }

    /// Installs (or reinstalls) the mic tap for the input node's CURRENT
    /// format — the tap itself is AVAudioBackend.installMicTap (moved
    /// verbatim in PR 0.6); this wires its two outputs to the event stream
    /// (levels) and the recognizer (converted buffers). Called at startup and
    /// again after an audio configuration change, when the format may differ.
    private func installMicTap() throws {
        guard let audioBackend, let speechSource, let eventBuilder = eventBox.get() else {
            throw CLIError("installMicTap called before pipeline setup")
        }
        try audioBackend.installMicTap(
            gate: micGate,
            analyzerFormat: speechSource.analyzerFormat,
            onLevel: { eventBuilder.yield(.micLevel($0)) },
            onBuffer: { speechSource.feed($0) }
        )
    }

    /// The engine stopped itself because the audio device configuration
    /// changed. The reinstall-tap-and-restart half is
    /// `AudioBackend.restartAfterConfigChange` (moved there in PR 1.4); the
    /// calibration reset and the `.session(.recovered)` cue are not audio
    /// facts and stay here.
    private func handleAudioConfigChange() {
        guard running, let audioBackend else { return }
        do {
            let rate = try audioBackend.restartAfterConfigChange()
            log("audio restarted after config change (rate=\(rate))")
            // A different input device measures differently — the collected
            // speech samples and threshold no longer describe this mic.
            voiceGate.resetCalibration()
            log("calibration reset (input device changed)")
            if config.auditoryCues { cues.play(.session(.recovered)) }
        } catch {
            log("audio restart FAILED: \(error.localizedDescription)")
            failAndStop("audio device changed and restart failed: \(error.localizedDescription)")
        }
    }

    private func stopInternal() {
        // A stall whose ticks never resumed before stop would otherwise leave
        // no trace (the watchdog logs on the NEXT tick, which never came).
        if lastTickAt != Date.distantPast {
            let gap = clock.now.timeIntervalSince(lastTickAt)
            if gap > 1.5 {
                log("EVENT LOOP STALL \(String(format: "%.1f", gap))s at stop (ticks never resumed)")
            }
        }
        record(.engineStop)
        tickHandle?.cancel()
        tickHandle = nil
        if let activityToken {
            ProcessInfo.processInfo.endActivity(activityToken)
            self.activityToken = nil
        }
        recorder?.close()
        recorder = nil
        running = false
        generation &+= 1
        _ = epoch.bump()
        audioBackend?.stopPlayback()
        // Tap removal, the configuration-change observer and the graph stop
        // (AVAudioBackend.stop). Before PR 0.6 the observer was removed a few
        // synchronous statements earlier, before `running = false`; a
        // notification landing in that window was and is dropped by the
        // generation guard in run(), so the order is observably the same.
        audioBackend?.stop()
        speechSource?.stop()
        speechPipeline?.finish()
        eventBox.get()?.finish()
        // Answer anything still parked BEFORE killing the process, so the
        // session transcript closes its tool_use cleanly and a later
        // --resume doesn't reopen on a dangling request.
        denyPendingApprovals(
            reason: "engine stop",
            message: "The conversation ended before the user answered.",
            note: nil
        )
        server.shutdownHarness()
        synthesizer?.shutdown()
        // Unconditional, unlike the denyPendingApprovals call above: an ask
        // withdrawn mid-narration leaves nothing parked but the model call
        // still running, and it is not in `tasks` to be swept below. Goes
        // straight at the task rather than through the queue for that reason —
        // the queue, having nothing parked, has nothing to cancel.
        narration?.cancel()
        narration = nil
        for task in tasks { task.cancel() }
        tasks.removeAll()
        speechPipeline = nil
        eventBox.set(nil)
        synthesizer = nil
        audioBackend = nil
        speechSource = nil
        server.markAssistantTurnComplete()
        speaking = false
        server.endTurn()
        // Pending asks were refused above, so this only drops the echo window
        // and the narration bookkeeping; `alwaysAllowed` deliberately survives
        // (it is the user's standing intent, and was never cleared here either).
        server.resetApprovals()
        approvalHoldCue.reset()
        thinkingCue.reset()
        utteranceAssembler.finals.removeAll()
        utteranceAssembler.volatileText = ""
        replyBuffer = ""
        utteranceAssembler.lastSentUtterance = ""
        utteranceAssembler.lastSentFinals.removeAll()
        partialText = ""
        voiceGate.recentLevels.removeAll()
        voiceGate.speechLevels.removeAll()
        voiceGate.speechSampleUntil = .distantPast
        voiceGate.speechSampleWatermark = .distantPast
        voiceGate.calibratedThreshold = nil
        voiceGate.energyInformative = true
        voiceGate.voiceTripCount = 0
        voiceGate.lastLoggedThreshold = -1
        voiceGate.lastVoiceAt = .distantPast
        micGate.set(true)
        micGatePolicy.micArmed = true
        micOpen = true
        micGatePolicy.speechMuteUntil = .distantPast
        micGatePolicy.speechMuted = false
        server.clearInterruptAcks()
        micClosePendingAt = nil
        lastTranscriptEventAt = .distantPast
        lastFinalAt = .distantPast
        lastTickAt = .distantPast
        lastHoldLogAt = .distantPast
        lastBargeOffLogAt = .distantPast
        // The event loop is gone, so no sentinel will ever be handled: resume
        // whoever is waiting rather than leave a replay hung on a stopped
        // engine. Ordering is still honest — the queue is finished.
        for waiter in drainWaiters.mutate({ waiters -> [CheckedContinuation<Void, Never>] in
            let pending = Array(waiters.values)
            waiters.removeAll()
            return pending
        }) {
            waiter.resume()
        }
    }

    // MARK: snapshot publication

    /// Emits at most one snapshot per handled event / lifecycle transition,
    /// and only when UI-visible state actually moved. The transcript check is
    /// self-verifying via the revision counter, so a forgotten didSet cannot
    /// silently stall transcript updates.
    private func flushSnapshotIfDirty() {
        if transcriptLog.revision != lastPublishedRevision { uiDirty = true }
        // The conversation's own dirty signal since PR 6.1: the state is the
        // server's, so the `didSet` that used to mark it here is a counter compared
        // here. One bump per mutation, which is one per `didSet` before it.
        if server.stateVersion != lastPublishedStateVersion { uiDirty = true }
        guard uiDirty else { return }
        uiDirty = false
        lastPublishedRevision = transcriptLog.revision
        lastPublishedStateVersion = server.stateVersion
        snapshotSeq &+= 1
        let snap = makeSnapshot()
        // Two destinations for the same frame: the stream feeds the VM's
        // queued-job pump (starves with the MainActor), the box feeds the
        // synchronous rescue drain from ChatView's event monitor.
        latestSnapshot.set(snap)
        snapshotOut.yield(snap)
    }

    private func makeSnapshot() -> UISnapshot {
        UISnapshot(
            status: status,
            transcript: transcriptLog.turns,
            transcriptRevision: transcriptLog.revision,
            structureRevision: transcriptLog.structureRevision,
            partialText: partialText,
            micOpen: micOpen,
            bargeIn: bargeInMode,
            claudeSessionID: claudeSessionID,
            activeModel: activeModel,
            pendingApprovals: pendingApprovals,
            pendingSpeechText: pendingSpeechText,
            seq: snapshotSeq,
            emittedAt: clock.now
        )
    }

    // MARK: event handling

    private func handle(_ event: Event) {
        // Emit at most one coalesced UI snapshot per event, on EVERY return
        // path — the switch below has ~18 early returns and a post-switch
        // emit would be skipped by all of them. (H8)
        defer { flushSnapshotIfDirty() }
        logEvent(event)
        switch event {
        case .transcript(let text, let isFinal):
            lastTranscriptEventAt = clock.now
            if isFinal { lastFinalAt = clock.now }
            if !aecActive, clock.now < echoCooldownUntil {
                // Likely echo of the bot's own voice trailing the reply: drop
                // the EVENT only. (The old code wiped finals wholesale here,
                // erasing accumulated user speech — audited data loss.)
                return
            }
            // A pending approval owns the next short yes/no. This MUST sit
            // above the backchannel guard ("yes", "ok", "sure" are all on
            // that list and would be dropped) and above the barge-in branch
            // (its `text.count >= 4` gate discards "yes" outright). Only a
            // short, unambiguous utterance counts — anything else falls
            // through and reaches claude as ordinary speech.
            //
            // Which of those it is, including our own announcement coming back
            // through the mic, is `ApprovalQueue.voiceAnswer`'s decision — and it
            // CANNOT settle anything: it is non-mutating and returns at most a
            // `DecisionInput` for `resolve` to carry out (natter#81; see its doc
            // for the other half of that rule).
            switch server.voiceAnswer(
                text: text, isFinal: isFinal, now: clock.now, speaking: speaking
            ) {
            case .noPendingAsk, .notAnAnswer:
                break
            case .ownAnnouncementEcho(let line):
                if let line { log(line) }
                return
            case .answer(let input):
                utteranceAssembler.finals.removeAll()
                utteranceAssembler.volatileText = ""
                partialText = ""
                resolve(input)
                return
            }
            // Backchannels while a reply is playing or pending ("mm-hmm",
            // "yeah", "okay") are the user following along, not an
            // interruption and not content — a field trace showed "Mm-hmm."
            // killing playback and then getting sent as its own turn.
            if UtteranceAssembler.isBackchannel(text), speaking || inTurn || isContinuation() {
                log("backchannel ignored [spk=\(speaking ? 1 : 0) turn=\(inTurn ? 1 : 0)]: \(String(text.prefix(30)))")
                return
            }
            if config.micMode.isGated, !micGatePolicy.micArmed {
                // Tail results for PRE-close audio, arriving after the gated
                // send (the recognizer lags by seconds). These are the user's
                // words, not new input: they must never barge into or cancel
                // a reply as if freshly spoken, and they must not strand.
                if isFinal, utteranceAssembler.isGatedTailDuplicate(text) {
                    // Re-recognition of audio the send already covered.
                    log("gated tail duplicate dropped: \(String(text.prefix(40)))")
                    return
                }
                if isContinuation(), isFinal || text.count >= 4,
                   bargeInMode.allowsSpeechInterrupt {
                    // Nothing of the reply has been heard yet — reclaim the
                    // sent fragment, merge the tail in, and let the
                    // close-flush re-send the whole thought. With barge-in
                    // off nothing from the mic may cancel a reply, so the
                    // tail falls through to the follow-up leg below instead:
                    // the words still land, just after the turn ends.
                    continueUtterance(cause: "gated tail")
                    micClosePendingAt = clock.now
                } else if isFinal, !text.isEmpty {
                    // Reply already heard (or long past): the tail becomes a
                    // follow-up send once the turn is idle.
                    micClosePendingAt = micClosePendingAt ?? clock.now
                }
                // Fall through to the shared accumulation below.
            } else if speaking || inTurn {
                // Barge-in off: while the assistant has the floor the mic
                // cannot interrupt it, reclaim it, OR accumulate — the whole
                // point of the switch is that a noisy room cannot reach the
                // reply, and words kept here would surface as a spurious
                // follow-up turn the moment it ended. The user waits the
                // reply out; explicit gestures (Interrupt, talk key, typing)
                // still cut in, and a parked permission ask still owns the
                // next "yes"/"no" (handled above this branch).
                guard bargeInMode.allowsSpeechInterrupt else {
                    if clock.now.timeIntervalSince(lastBargeOffLogAt) > 2.0 {
                        lastBargeOffLogAt = clock.now
                        log("barge-in off: mic ignored [spk=\(speaking ? 1 : 0) turn=\(inTurn ? 1 : 0)] \(String(text.prefix(40)))")
                    }
                    return
                }
                // Without echo cancellation the bot hears its own voice while
                // audio plays — ignore the mic in that mode. Short fragments
                // are ignored as echo/noise everywhere.
                if speaking, !aecActive { return }
                guard text.count >= 4 else { return }
                // While Claude is silently working (tools running, nothing
                // playing), demand a longer utterance before cancelling — a
                // cough or side remark shouldn't kill a coding task mid-run.
                if inTurn, !speaking, !isContinuation(), text.count < 12 { return }
                if isContinuation() {
                    continueUtterance(cause: "speech \"\(String(text.suffix(24)))\"")
                } else {
                    bargeIn(cause: "speech \"\(String(text.suffix(24)))\"")
                }
            } else if isContinuation(), text.count >= 4,
                      bargeInMode.allowsSpeechInterrupt {
                // Turn already completed but its audio hasn't reached the
                // user yet (still synthesizing / queued): resuming speech
                // reclaims the utterance the same way — the reply is
                // discarded unheard and the merged thought re-sends.
                // Skipped with barge-in off; the words fall through to the
                // accumulation below as a fresh utterance, since the turn
                // itself is already over here.
                continueUtterance(cause: "speech \"\(String(text.suffix(24)))\"")
            }
            // Finals/volatile/partial accumulation moved to NatterUtterance as
            // `UtteranceAssembler.accumulate` in PR 3.2 (plan §3) — see its
            // doc for the "only changed text counts as activity" reasoning.
            // Speech-sample harvesting stays here (VoiceGate territory): it
            // fires exactly when `accumulate` just bumped `lastActivity` off
            // a non-final change, mirroring the original single `if`.
            let accumulation = utteranceAssembler.accumulate(
                text: text, isFinal: isFinal, inTurn: inTurn, now: clock.now)
            if accumulation.activityBumped, !isFinal {
                // Speech-sample harvesting moved to NatterVoiceGate as
                // `VoiceGate.harvestSpeechSample` in PR 3.3 (plan §3).
                voiceGate.harvestSpeechSample(now: clock.now)
            }
            if let partialPreview = accumulation.partialPreview {
                partialText = partialPreview
            }

        case .micLevel(let level):
            // The `.micLevel` handler and the energy barge-in decision moved
            // to NatterVoiceGate as `VoiceGate.ingest` in PR 3.3 (plan §3);
            // the decision itself (barge-in vs continuation) needs
            // `isContinuation()`, which reads utterance/turn state VoiceGate
            // does not own, so it stays here.
            let outcome = voiceGate.ingest(
                level: level, now: clock.now, speaking: speaking,
                energyInterruptAllowed: bargeInMode.allowsEnergyInterrupt && aecActive)
            if case .energyTrip(let level, let floor) = outcome {
                if isContinuation() {
                    continueUtterance(cause: "energy lvl=\(VoiceGate.fmt4(level)) floor=\(VoiceGate.fmt4(floor))")
                } else {
                    bargeIn(cause: "energy lvl=\(VoiceGate.fmt4(level)) floor=\(VoiceGate.fmt4(floor))")
                }
            }

        case .tick(let produced):
            tickCount += 1
            // Event-loop latency watchdog: ticks are produced every 250ms, so
            // a big gap between handled ticks = the MainActor was blocked and
            // everything (transcripts, play ends, sends) queued behind it.
            // The produced timestamp separates the failure modes exactly:
            // consumer lag = ticks were made but sat unconsumed.
            // Rate-limited: a stall drains its whole tick backlog in one
            // burst, and the first drained tick carries the largest lag —
            // one line per burst says everything 19 lines said.
            let consumerLag = clock.now.timeIntervalSince(produced)
            if consumerLag > 1.0, clock.now.timeIntervalSince(lastLagLogAt) > 2.0 {
                lastLagLogAt = clock.now
                log("tick consumer lag \(String(format: "%.1f", consumerLag))s (produced but not handled)")
            }
            if lastTickAt != Date.distantPast {
                let gap = clock.now.timeIntervalSince(lastTickAt)
                if gap > 1.5 {
                    log("EVENT LOOP STALL \(String(format: "%.1f", gap))s (tick period is 0.25s)")
                }
            }
            lastTickAt = clock.now
            // The only thing that expires the post-playback mute tail: the
            // last spokenEnd set a deadline, and nothing else is guaranteed
            // to fire after it. Cheap and self-limiting — once the mute
            // clears, this stops doing anything.
            if micGatePolicy.speechMuted { refreshMicGate() }
            if let calibrateLine = voiceGate.recalibrateVoiceThreshold() { log(calibrateLine) }
            // Heartbeat (~10s): proves in traces that the event loop is alive,
            // and carries the mic-level stats calibration runs on (percentiles
            // of recent levels, threshold and its mode, trips since the last
            // heartbeat, speech samples collected).
            if tickCount % 40 == 0 {
                let vIdleStamp = voiceGate.lastVoiceAt == Date.distantPast ? -1 : clock.now.timeIntervalSince(voiceGate.lastVoiceAt)
                let stats = voiceGate.heartbeatStats()
                log("tick alive [spk=\(speaking ? 1 : 0) turn=\(inTurn ? 1 : 0) fin=\(utteranceAssembler.finals.count) vol=\(utteranceAssembler.volatileText.isEmpty ? 0 : 1) tIdle=\(String(format: "%.1f", clock.now.timeIntervalSince(utteranceAssembler.lastActivity))) vIdle=\(String(format: "%.1f", vIdleStamp)) floor=\(VoiceGate.fmt4(stats.floor)) lvl50=\(VoiceGate.fmt4(stats.lvl50)) lvl95=\(VoiceGate.fmt4(stats.lvl95)) thr=\(VoiceGate.fmt4(stats.threshold))/\(stats.mode) trips=\(stats.trips) spN=\(stats.speechSampleCount)]")
            }
            // "Still waiting on you." Sits ABOVE the guard below on purpose:
            // a parked ask holds the turn open, so `inTurn` is true the whole
            // time the user is being waited on and nothing past that guard
            // would ever run. Rides the tick rather than its own timer —
            // every other hosting of a periodic job in this app froze in the
            // field (see the ticker-thread comment in start()).
            apply(approvalHoldCue.tick(now: clock.now, inputs: ApprovalHoldInputs(
                hasPendingApprovals: !pendingApprovals.isEmpty,
                auditoryCues: config.auditoryCues,
                speaking: speaking)))
            // "Still working." Sits above the guard below for the same reason
            // the approval cue does: `inTurn` is true for the whole of it.
            apply(thinkingCue.tick(now: clock.now, inputs: ThinkingInputs(
                running: running,
                inTurn: inTurn,
                speaking: speaking,
                hasPendingApprovals: !pendingApprovals.isEmpty,
                turnAudioFinishedCount: server.turnAudioFinishedCount,
                turnSentenceCount: server.turnSentenceCount,
                lastVoiceAt: voiceGate.lastVoiceAt,
                auditoryCues: config.auditoryCues)))
            guard !speaking, !inTurn else { return }
            // Which modes let silence decide the send, and when, lives on
            // MicMode itself (see endpoints(micArmed:)).
            guard config.micMode.endpoints(micArmed: micGatePolicy.micArmed) else {
                // Gated close-flush: send once the recognizer has delivered
                // the tail of the pre-close audio, or when it has clearly
                // gone quiet, or at a hard ceiling.
                // Gated close-flush decision moved to NatterVoiceGate as
                // `VoiceGate.gatedFlushDecision` in PR 3.3 (plan §3); the
                // reason strings (with their timings) are still built here.
                if let closeAt = micClosePendingAt,
                   let decision = voiceGate.gatedFlushDecision(
                       now: clock.now, closeAt: closeAt, lastTranscriptEventAt: lastTranscriptEventAt,
                       lastFinalAt: lastFinalAt, volatileTextEmpty: utteranceAssembler.volatileText.isEmpty) {
                    switch decision {
                    case .tailSettled(let sinceClose):
                        flushGatedSend(reason: "tail settled \(String(format: "%.2f", sinceClose))s after close")
                    case .preSettled:
                        flushGatedSend(reason: "pre-settled before close")
                    case .tailQuiet(let sinceClose):
                        flushGatedSend(reason: "recognizer quiet \(String(format: "%.2f", sinceClose))s after close")
                    case .ceiling(let sinceClose):
                        flushGatedSend(reason: "ceiling (\(String(format: "%.2f", sinceClose))s after close)")
                    }
                }
                return
            }
            // End-of-speech = BOTH silence signals agreeing, not either one.
            // max() let whichever signal was stuck-idle fire the send: on a
            // quiet mic the energy threshold never trips, voiceIdle grows
            // straight through the utterance, and sends fired 60ms after a
            // final (field trace). Requiring agreement makes a stuck-idle
            // signal harmless — it simply defers to the other.
            // Endpoint decision (both-signals-agree, energy's trust horizon)
            // moved to NatterVoiceGate as `VoiceGate.endpointDecision` in PR
            // 3.3 (plan §3) — see its doc for the full reasoning.
            let textIdle = clock.now.timeIntervalSince(utteranceAssembler.lastActivity)
            let requiredPause = VoiceGate.requiredPauseSeconds(
                finals: utteranceAssembler.finals, pauseSeconds: config.pauseSeconds)
            let decision = voiceGate.endpointDecision(
                now: clock.now, textIdle: textIdle, requiredPauseSeconds: requiredPause)
            switch decision {
            case .hold(let voiceIdle):
                // Something is accumulated but the endpoint is holding —
                // log why (rate-limited) so "it didn't send" is diagnosable
                // from the trace, not guesses.
                if !utteranceAssembler.finals.isEmpty || !utteranceAssembler.volatileText.isEmpty,
                   clock.now.timeIntervalSince(lastHoldLogAt) > 2.0 {
                    lastHoldLogAt = clock.now
                    let vStr = voiceIdle == .infinity ? "inf" : String(format: "%.2f", voiceIdle)
                    log("endpoint hold [tIdle=\(String(format: "%.2f", textIdle)) vIdle=\(vStr) thr=\(VoiceGate.fmt4(voiceGate.currentVoiceThreshold()))/\(voiceGate.thresholdMode()) fin=\(utteranceAssembler.finals.count) vol=\(utteranceAssembler.volatileText.isEmpty ? 0 : 1)]")
                }
                return
            case .fire(let via, let voiceIdle):
                guard !utteranceAssembler.finals.isEmpty || !utteranceAssembler.volatileText.isEmpty else { return }
                let vStr = voiceIdle == .infinity ? "inf" : String(format: "%.2f", voiceIdle)
                log("endpoint fire [tIdle=\(String(format: "%.2f", textIdle)) vIdle=\(vStr) thr=\(VoiceGate.fmt4(voiceGate.currentVoiceThreshold()))/\(voiceGate.thresholdMode()) via=\(via)]")
                // Promote the hanging volatile through the dedup gate (a raw
                // append here welded duplicates in, per the field trace).
                guard let taken = utteranceAssembler.promoteAndTake() else { return }
                if let promoted = taken.promotedVolatile {
                    log("PROMOTE volatile at endpoint: \(String(promoted.prefix(60)))")
                }
                sendUtterance(taken.utterance, segments: taken.segments)
            }

        case .forceSend:
            guard !inTurn, !speaking else { return }
            // Explicit gesture: send everything now, volatile included —
            // through the dedup gate, without waiting for finalization.
            guard let taken = utteranceAssembler.promoteAndTake() else { return }
            sendUtterance(taken.utterance, segments: taken.segments)

        case .manualInterrupt:
            guard speaking || inTurn else { return }
            bargeIn(cause: "manual")

        case .setBargeIn(let mode):
            guard mode != bargeInMode else { return }
            log("barge-in \(bargeInMode.rawValue) -> \(mode.rawValue)")
            bargeInMode = mode
            // Takes effect on the reply already playing: switching to .off
            // shuts the mic now, switching away reopens it now.
            refreshMicGate()

        case .micPress:
            switch config.micMode {
            case .open:
                break
            case .pushToTalk:
                openMic()
            case .toggle:
                micGatePolicy.micArmed ? closeMicAndSend() : openMic()
            }

        case .micRelease:
            if config.micMode.isHoldToTalk, micGatePolicy.micArmed { closeMicAndSend() }

        case .micToggle:
            guard config.micMode.isGated else { return }
            micGatePolicy.micArmed ? closeMicAndSend() : openMic()

        case .userText(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            // Typed "yes"/"no" answers a pending prompt too (no echo risk here).
            if let input = server.typedAnswer(trimmed) {
                resolve(input)
                return
            }
            // Typed text feeds the same send path as finalized speech: it
            // merges with any pending finals, and repairs an eager send the
            // same way resumed speech would.
            if speaking || inTurn {
                if isContinuation() {
                    continueUtterance(cause: "typed")
                } else {
                    bargeIn(cause: "typed")
                }
            }
            utteranceAssembler.volatileText = ""
            utteranceAssembler.finals.append(trimmed)
            if let taken = utteranceAssembler.takeUtterance() {
                sendUtterance(taken.utterance, segments: taken.segments)
            }

        // Everything the agent says is one `ConversationEvent.harness` since PR
        // 5.3: the reducer owns the turn state machine, the transcript and the
        // approval queue, and returns what this actor must do (see
        // `apply(_ effects: [ConversationEffect])`). The engine's own `Event`
        // cases stay as they are — `logEvent` renders each one's trace line, and
        // those lines are the probes' API.
        case .claudeBlockDone:
            conversationEvent(.harness(.blockDone, speech: speechFacts))

        case .claudeToolUse(let name):
            conversationEvent(.harness(.toolUse(name: name), speech: speechFacts))

        case .permissionAsk(let ask):
            conversationEvent(.harness(.permissionAsk(ask), speech: speechFacts))

        case .permissionCancelled(let requestID):
            conversationEvent(.harness(.permissionCancelled(requestID: requestID),
                                       speech: speechFacts))

        case .permissionDecision(let requestID, let decision):
            // A stale id is simply not found by `decide` — never an error.
            resolve(DecisionInput(requestID: requestID, decision: decision, source: .ui))

        case .claudeDelta(let text):
            conversationEvent(.harness(.delta(text), speech: speechFacts))

        case .claudeTurnDone(let isError, let message):
            // The interrupt-ack swallow is the reducer's now, and its two trace
            // lines are still in order: `logEvent` wrote `clde turnDone err=true`
            // above, before this line, and the reducer's `.log` effect writes
            // `interrupt ack consumed (N still pending)` below it. The client
            // tail (silence bookkeeping, the end-of-speech cue) is ordered by
            // the `.turnEnded` effect.
            conversationEvent(.harness(.turnDone(isError: isError, message: message),
                                       speech: speechFacts))

        case .claudeReady(let session, let model):
            conversationEvent(.harness(.ready(session: session, model: model),
                                       speech: speechFacts))

        case .claudeFailed(let reason):
            conversationEvent(.harness(.died(reason), speech: speechFacts))

        case .sttFailed(let message):
            failAndStop("transcriber error: \(message)")

        case .audioConfigChanged:
            handleAudioConfigChange()

        case .spokenStart:
            speaking = true
            // Cut any working cue still sounding. It is 1.4s long and was
            // fired before this sentence existed, so without this it plays
            // underneath the reply's opening words (measured). Traced only
            // when something was really cut, so the slice shows the overlap
            // being handled rather than merely asserting that it is.
            apply(thinkingCue.spokenStart(at: clock.now))
            // Barge-in off: the mic goes deaf for the duration, so the
            // assistant's own voice never reaches the recognizer at all.
            refreshMicGate()
            if running { status = .speaking }

        case .spokenEnd(let cancelled, let type):
            speaking = false
            // An approval announcement is the ONE utterance the user is meant
            // to answer the instant it stops, so it does not get the tail.
            // The tail keeps the mic off a REPLY: `speaking` flaps per
            // sentence, and unmuting in every inter-sentence gap would let
            // exactly the echo the mute exists to prevent back in. A parked
            // ask ends the turn's speech, so the announcement is always the
            // last thing queued and there is no next sentence to protect —
            // while 0.4s of tail plus up to a tick of granularity swallowed
            // the whole of an immediate "yes". Not quietly, either: the tap
            // feeds the recognizer SILENCE while gated (installMicTap), so
            // the answer did not arrive faint, it never existed. Same
            // reasoning and the same line as interruptPlayback() — the user
            // is talking NOW, not 0.4s from now.
            let answerExpected = type == .announcement && !pendingApprovals.isEmpty
            // The `.spokenEnd` mute-tail logic moved to NatterVoiceGate as
            // `MicGatePolicy.noteSpokenEnd` in PR 3.5 (plan §3) — see its doc
            // for why a cancelled sentence must not re-arm the tail.
            micGatePolicy.noteSpokenEnd(cancelled: cancelled, answerExpected: answerExpected, now: clock.now)
            refreshMicGate()
            // Restart the hold cue's lead-in after anything spoken — the
            // announcement included, deliberately (see approvalHoldCueLeadIn:
            // the question's own ending is the turn signal now, and this ping
            // is not AEC-cancelled, so at the re-arm it would sound straight
            // into the answer).
            // `speaking` flaps per SENTENCE, so the tick loop's `!speaking`
            // check alone would let a tick land in an inter-sentence gap — on
            // top of the announcement asking the question it is meant to be
            // waiting on. Sentences within an utterance are queued back to
            // back (~10ms apart), so the lead-in clears them comfortably.
            if !pendingApprovals.isEmpty {
                approvalHoldCue.restartLeadIn(at: clock.now)
            }
            // A cancelled sentence was not heard — crediting it disabled
            // legitimate continuations (audited).
            if !cancelled {
                server.noteReplyAudioFinished()
                cueIfSpeechFinished()
            }
            utteranceAssembler.lastActivity = clock.now
            // Echo is only possible if the mic was actually live during
            // playback — in gated modes with the gate shut there is nothing
            // to cool down (the cooldown was erasing gated-mode speech).
            if !aecActive, micGatePolicy.micArmed {
                echoCooldownUntil = clock.now.addingTimeInterval(2.0)
            }
            if running { status = inTurn ? .thinking : .listening }

        case .appNote(let line):
            log("app  \(line)")

        case .drainMarker(let id):
            // Everything yielded before this marker has been handled (one
            // stream, one consumer, FIFO), so the waiting `drain()` may return.
            drainWaiters.mutate { $0.removeValue(forKey: id) }?.resume()
        }
    }

    // MARK: mic gate (push-to-talk / toggle, barge-in mute)

    /// The ONLY writer of the mic gate. Two independent reasons can hold it
    /// shut and both have to be honored at once: `micArmed` (the user's mic
    /// mode) and the barge-in-off mute (reply audio is playing, so the mic
    /// must not hear the assistant's own voice). Writing `micGate` directly
    /// anywhere else silently drops whichever reason the writer forgot.
    /// The state and the log line moved to NatterVoiceGate as
    /// `MicGatePolicy.refresh` in PR 3.5 (plan §3); this wrapper is the only
    /// caller and the only place that applies the returned actions to the
    /// audio-thread `GateFlag`.
    private func refreshMicGate() {
        for action in micGatePolicy.refresh(
            pausesMicWhileSpeaking: bargeInMode.pausesMicWhileSpeaking, speaking: speaking, now: clock.now) {
            switch action {
            case .setGate(let open):
                micGate.set(open)
                micOpen = open
            case .log(let line):
                log(line)
            }
        }
    }

    /// Arming moved to NatterVoiceGate as `MicGatePolicy.openMic` in PR 3.5
    /// (plan §3); the barge-in/continuation orchestration below needs
    /// `isContinuation()`/`inTurn`/the harness, which that type has no
    /// business owning, so it stays here.
    private func openMic() {
        guard let actions = micGatePolicy.openMic(micModeLabel: config.micMode.rawValue) else { return }
        // Reopening cancels a pending close-flush — the user is talking
        // again, so their words merge into one utterance instead of racing a
        // timer (the audited un-cancellable 600ms fuse).
        micClosePendingAt = nil
        for case .log(let line) in actions { log(line) }
        // Pressing to talk over a playing/pending reply is an interrupt — or
        // a continuation when nothing of the reply has been heard yet.
        if speaking || inTurn || isContinuation() {
            if isContinuation() {
                continueUtterance(cause: "mic press")
            } else {
                bargeIn(cause: "mic press")
            }
        }
        // AFTER the interrupt above: a barge-in clears the playback mute, and
        // the gate has to reflect both that and the arming done here.
        refreshMicGate()
        // Fresh utterance boundary for the silence bookkeeping.
        utteranceAssembler.lastActivity = clock.now
        if running, !speaking { status = .listening }
    }

    /// Disarming moved to NatterVoiceGate as `MicGatePolicy.closeMic` in PR
    /// 3.5 (plan §3). `refreshMicGate()` runs BEFORE this method's own log
    /// line, exactly as before: a "mic MUTED/unmuted" line (if any) precedes
    /// "mic CLOSED" in the trace.
    private func closeMicAndSend() {
        guard let actions = micGatePolicy.closeMic() else { return }
        refreshMicGate()
        for case .log(let line) in actions { log(line) }
        // The recognizer lags the audio by seconds; the gate now feeds it
        // silence so it can flush what it already heard. The tick loop sends
        // once a post-close final has settled, or at the ceiling.
        micClosePendingAt = clock.now
    }

    /// Sends everything accumulated for a gated-mode close. Runs from the
    /// tick loop only when no turn is in flight, so the send can't be lost.
    /// Named in PR 3.5's move list but nothing here moved: its only state,
    /// `micClosePendingAt`, is gated-flush bookkeeping PR 3.3 left on
    /// `ChatEngine` (read by `VoiceGate.gatedFlushDecision` as a parameter),
    /// not owned by `MicGatePolicy` either.
    private func flushGatedSend(reason: String) {
        micClosePendingAt = nil
        log("gated flush [\(reason)]")
        guard let taken = utteranceAssembler.promoteAndTake() else { return }
        sendUtterance(taken.utterance, segments: taken.segments)
    }

    // backchannels/isBackchannel moved to NatterUtterance as
    // `UtteranceAssembler.isBackchannel` in PR 3.2 (plan §3).

    // End-of-speech signal calibration (voiceTrustSeconds,
    // currentVoiceThreshold, thresholdMode, recalibrateVoiceThreshold,
    // percentile, fmt4) moved to NatterVoiceGate as `VoiceGate` in PR 3.3
    // (plan §3); call sites use `voiceGate.*`/`VoiceGate.*`.

    // MARK: conversation helpers (ported from the CLI event loop)

    /// The "your turn" cue: the reply is over as a whole, not just this
    /// sentence. Requires claude to have stopped producing (!inTurn), every
    /// sentence it produced to have played out, and at least one to have
    /// actually been heard (a silent turn signals nothing). Called from both
    /// ends of the race — the last spokenEnd and claudeTurnDone — since either
    /// can land second; `endOfSpeechCuePending` makes it fire exactly once.
    /// A barge-in disarms that flag in interruptPlayback, so an interrupted
    /// reply is silent.
    private func cueIfSpeechFinished() {
        guard server.endOfSpeechCuePending, !inTurn, !speaking,
              server.turnAudioFinishedCount > 0,
              server.turnAudioFinishedCount >= server.turnSentenceCount else { return }
        server.clearEndOfSpeechCue()
        if config.auditoryCues { cues.play(.turn(.replyDone)) }
    }

    private func interruptPlayback() {
        _ = epoch.bump()
        audioBackend?.stopPlayback()
        speaking = false
        server.clearEndOfSpeechCue()
        replyBuffer = ""
        // The reply is over as far as the mic is concerned: drop the tail so
        // the user is heard immediately, not 0.4s from now. (Every caller
        // here is an explicit gesture or a barge-in — the user is talking.)
        micGatePolicy.speechMuteUntil = .distantPast
        refreshMicGate()
    }

    /// The user cut the assistant off. The server half — the `BARGE-IN` line,
    /// deny-all BEFORE the harness interrupt (a parked ask holds the turn open,
    /// so the interrupt alone would not end it; verified against the CLI, the
    /// subprocess survives this pair and the next turn works), the ack
    /// accounting, closing the assistant turn and the `[interrupted]` notice —
    /// is `ConversationReducer` since PR 5.3, which is where that ordering is
    /// now tested. What stays here is the client's: stopping playback (ordered
    /// by the reducer's `.stopSpeaking`, so its position in the trace is
    /// unchanged) and forgetting what was last sent, which is the assembler's.
    private func bargeIn(cause: String) {
        conversationEvent(.bargeIn(cause: cause, speech: speechFacts))
        utteranceAssembler.lastSentUtterance = ""
        utteranceAssembler.lastSentFinals.removeAll()
    }

    /// The user resumed talking right after an eager send, before the reply
    /// got anywhere — they weren't done. Cancel the reply and put the sent
    /// fragment back so their continuing speech extends it into one utterance.
    /// A resumed thought counts as a continuation of the just-sent utterance
    /// while (a) the send is recent and (b) the user hasn't HEARD a full reply
    /// sentence yet. What claude has silently generated is irrelevant — text
    /// costs nothing to cancel; audio the user already listened to means they
    /// were answered, so their speech is a new thought.
    private func isContinuation() -> Bool {
        !utteranceAssembler.lastSentUtterance.isEmpty
            && server.turnAudioFinishedCount == 0
            && clock.now.timeIntervalSince(server.turnStartedAt) < config.newThoughtSeconds
    }

    private func continueUtterance(cause: String) {
        // The server half — the `CONTINUE` line, deny-all, the interrupt, the
        // ack accounting and withdrawing the exchange's two transcript turns —
        // is `ConversationReducer.continuation` since PR 5.3. Playback is
        // stopped by its `.stopSpeaking` effect, in the same position.
        conversationEvent(.continuation(
            cause: cause, restoringSegments: utteranceAssembler.lastSentFinals.count))
        // Restore the original finalized segments (not the joined string) so
        // the recognizer's extended re-emission of the last segment still
        // matches the dedup's prefix check instead of duplicating words.
        // Put the reclaimed words straight back on the preview line — waiting
        // for the next transcript event leaves a visible flicker gap.
        partialText = utteranceAssembler.restoreForContinuation()
    }

    // requiredPauseSeconds (incl. the disabled smart-pause table) moved to
    // NatterVoiceGate as `VoiceGate.requiredPauseSeconds` in PR 3.3 (plan §3);
    // the one call site passes utteranceAssembler.finals/config.pauseSeconds.

    // takeUtterance moved to NatterUtterance as `UtteranceAssembler.takeUtterance`
    // in PR 3.2 (plan §3); call sites use `utteranceAssembler.takeUtterance()`.

    /// One user turn leaves. The client half is here — the `.sent` cue, the
    /// assembler's record of what was sent (which is what a continuation
    /// restores) and clearing the preview line; the server half (the `SEND`
    /// line, the turn state, the user's transcript bubble, `.thinking`, and the
    /// harness write) is `ConversationReducer.send` since PR 5.3.
    ///
    /// `appendTurnsIfNeeded` and `markAssistantTurnComplete` went with it, as
    /// `ConversationState.openTurns()` / `.markAssistantTurnComplete()`.
    private func sendUtterance(_ utterance: String, segments: [String]) {
        if config.auditoryCues { cues.play(.turn(.sent)) }
        utteranceAssembler.lastSentUtterance = utterance
        utteranceAssembler.lastSentFinals = segments
        partialText = ""
        // The exchange id is the client's (plan §1.3), and this is the client
        // half: one per send, naming the input→output pair the wire messages
        // carry. 6.2's `VoiceClient` generates it where the utterance is
        // assembled and sends it in the `utterance` command.
        conversationEvent(.send(
            utterance: utterance, exchangeID: ExchangeID(), speech: speechFacts))
    }

    /// Queues one utterance for synthesis. The single place `turnSentenceCount`
    /// is incremented, so the end-of-speech cue's accounting
    /// (`turnAudioFinishedCount >= turnSentenceCount`) cannot drift from what
    /// was actually queued — including the approval announcement, which plays
    /// through the same pipeline.
    private func speak(_ text: String, as type: SpeechType, epoch queuedEpoch: Int) {
        let voice = self.voice(for: type)
        // Replies are ~100 sentences a session and would drown the trace;
        // an announcement is rare and its voice is the thing worth proving.
        if type != .reply {
            log("say \(type.rawValue) voice=\(voice ?? "engine default") \(String(text.prefix(40)))")
        }
        speechPipeline?.enqueue(SpeechRequest(
            text: SentenceChunker.cleanForSpeech(text), type: type, voice: voice, epoch: queuedEpoch
        ))
        server.noteSentenceQueued()
    }

    /// The voice for a speech type. `.announcement` is resolved once and
    /// cached: on the Apple engine it scans the installed system voices, and
    /// this runs on the latency-critical actor.
    private func voice(for type: SpeechType) -> String? {
        guard type != .reply else { return config.ttsVoice }
        if !announcementVoiceResolved {
            announcementVoiceResolved = true
            announcementVoice = type.voice(
                engine: config.ttsEngine, conversationVoice: config.ttsVoice
            )
        }
        return announcementVoice
    }

    /// Still spelled this way at its remaining call sites (the local-voice
    /// install progress, and the `.notice` approval effect); the transcript
    /// operation is `ConversationState.appendNotice` since PR 5.3.
    private func appendNotice(_ text: String) {
        server.appendNotice(text)
    }

    // MARK: - conversation (NatterConversation, PR 5.3)

    /// What the reducer needs to know about the client's audio right now. Both
    /// facts are the client's by plan §1.3 and both are read by code that moved
    /// into the reducer, so they travel with the event instead of being mirrored
    /// where they could drift (see `SpeechFacts`).
    private var speechFacts: SpeechFacts {
        SpeechFacts(epoch: epoch.current(), speaking: speaking)
    }

    /// Hands one event to the server and carries out what comes back. The only way
    /// conversation state changes.
    ///
    /// Synchronous throughout, like the two appliers below and for the same
    /// reason: every caller is inside `handle` (or, for `.narrated`, a child task
    /// resuming on this actor) and `handle` must never gain an `await` (hazard
    /// G2). ADR 0009 trades a per-conversation actor for exactly this property, and
    /// ADR 0003 is why `SessionServer` is a class on this actor's executor rather
    /// than an actor of its own — a `await server.handle(…)` here would be the one
    /// thing the pivot may not introduce.
    ///
    /// The server keeps the `.emit(ServerMessage)` effects (stamping each with a
    /// `Seq`, ringing it and fanning it out) and hands the rest back in order, so
    /// `apply` below sees exactly the list PR 5.3 gave it.
    private func conversationEvent(_ event: ConversationEvent) {
        apply(server.handle(event, now: clock.now))
    }

    /// Carries out one `ConversationEffect` list, in order (PR 5.3). The order
    /// IS the behaviour: the `BARGE-IN` line precedes `.stopSpeaking`, which
    /// precedes the deny-all responses, which precede `.harnessInterrupt` —
    /// exactly the sequence the trace and the verify probes have, and the one
    /// the reducer's tests pin.
    private func apply(_ effects: [ConversationEffect]) {
        for effect in effects {
            switch effect {
            case .harnessSend(let utterance):
                server.harnessSend(utterance)

            case .harnessInterrupt:
                // The ack this will come back as is counted by the reducer
                // (`ConversationState.pendingInterruptAcks`).
                server.harnessInterrupt()

            case .replyText(let text):
                // The chunker is client-side (plan §1.4) and so is the buffer it
                // consumes: the reducer has already decided this text belongs to
                // a turn the user is still listening to.
                replyBuffer += text
                for sentence in SentenceChunker.extractSentences(from: &replyBuffer) {
                    speak(sentence, as: .reply, epoch: server.turnEpoch)
                }

            case .replyFlush:
                let rest = replyBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                replyBuffer = ""
                if !rest.isEmpty {
                    speak(rest, as: .reply, epoch: server.turnEpoch)
                }

            case .replyDiscard:
                replyBuffer = ""

            case .stopSpeaking:
                interruptPlayback()

            case .turnEnded:
                // lastSentUtterance deliberately survives turn completion: the
                // reply audio may still be synthesizing/queued, and speech that
                // resumes before any of it is heard reclaims the utterance as a
                // continuation (isContinuation gates on turnAudioFinishedCount).
                utteranceAssembler.lastActivity = clock.now
                cueIfSpeechFinished()

            case .status(let next):
                // The `running` guard stays here: a status written after
                // teardown would contradict what `stop()` returned (H1).
                if running { status = next }

            case .log(let line):
                log(line)

            case .fail(let message):
                failAndStop(message)

            case .approval(let approvalEffect):
                apply([approvalEffect])

            case .emit:
                // Unreachable since PR 6.1: `SessionServer.handle` takes the
                // sequenced messages out of the list — stamping each with a `Seq`,
                // appending it to the replay ring and fanning it out to the
                // subscribers — and returns only what the host must do. The case
                // stays because the enum does, and an exhaustive switch is how a
                // new effect gets noticed.
                break

            case .rearmApprovalHold:
                rearmApprovalHoldCue()
            }
        }
    }

    // MARK: tool-permission approvals

    /// Carries out one `ApprovalEffect` list, in order (PR 5.2). The order IS
    /// the behaviour: the granted/denied cue is emitted ahead of `.respond` so
    /// an eyes-free confirmation follows the user's "yes" rather than the
    /// subprocess round trip, and the deny-all path's `.respond`s come before
    /// anything that could end the turn.
    ///
    /// Synchronous throughout, for the same reason `apply(_:[CueAction])` is:
    /// every caller is inside `handle` and that must never gain an `await`
    /// (hazard G2). `.startNarration` spawns a task but does not await it.
    private func apply(_ effects: [ApprovalEffect]) {
        for effect in effects {
            switch effect {
            case .respond(let response):
                server.harnessRespond(
                    permission: response.requestID,
                    allow: response.allow,
                    message: response.message
                )
            case .speak(let line, let type):
                // Current epoch, NOT turnEpoch: the ask can outlive the epoch
                // its turn started in, and a stale epoch would silently drop the
                // audio. Read HERE and not when the ask arrived — the narrator's
                // head start is long enough for an interruption to bump it in
                // between.
                speak(line, as: type, epoch: epoch.current())
            case .cue(let cue):
                guard config.auditoryCues else { continue }
                cues.play(.approval(Self.earcon(for: cue)))
            case .openTurn:
                server.openTurns()
            case .notice(let text):
                appendNotice(text)
            case .log(let line):
                log(line)
            case .startNarration(let ask):
                startNarration(for: ask)
            case .cancelNarration:
                narration?.cancel()
                narration = nil
            case .decided(let resolved):
                // Out of the engine, to whoever persists rules (PR 5.2b).
                // Synchronous and nonisolated, like `cues.play` and for the same
                // reason: `handle` must not gain an `await` (G2).
                onApprovalResolved?(resolved)
            }
        }
    }

    /// `ApprovalCue` → `Earcons.Cue.Approval`. NatterApprovals is a server
    /// module and NatterCues a client one, so the approval state machine names
    /// the sound and the engine — which owns the player — knows which sound that
    /// is (plan §1.2). Exhaustive on purpose: a new cue fails the build here
    /// rather than going silent.
    private static func earcon(for cue: ApprovalCue) -> Earcons.Cue.Approval {
        switch cue {
        case .requested: return .requested
        case .waiting: return .waiting
        case .granted: return .granted
        case .denied: return .denied
        }
    }

    /// Starts the approval announcement. The narrator gets a bounded head
    /// start to turn the tool's argument into speakable words; whatever it
    /// has by the deadline — possibly nothing — is what gets spoken.
    ///
    /// Which ask the narration belongs to is `approvals.narratingRequestID`;
    /// this only owns the `Task`, and the queue has already emitted
    /// `.cancelNarration` ahead of this effect if one was in flight.
    private func startNarration(for ask: PermissionAsk) {
        // ApprovalNarrator is an actor, so the child tasks can hold it
        // directly instead of hopping back through the engine for it.
        let narrator = self.narrator
        narration = Task { [weak self] in
            let object = await Self.narrate(ask, with: narrator)
            await self?.speakAnnouncement(for: ask.requestID, object: object)
        }
    }

    /// The narrator's phrase, or nil if it did not have one in time. Losing
    /// the race is a normal outcome, not a failure: the template line is a
    /// complete announcement on its own.
    private static func narrate(_ ask: PermissionAsk, with narrator: ApprovalNarrator) async -> String? {
        let race = FirstAnswer()
        // Unstructured on purpose. A task group awaits every child before it
        // returns, so the deadline would only bound anything if the narrator
        // honoured cancellation promptly — measured, a child that does not
        // turns a 0.8s deadline into a 4.0s wait. These two are abandoned
        // instead of awaited, so the deadline is the deadline.
        let work = Task { await race.offer(await narrator.phrase(for: ask)) }
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(narrationDeadline * 1_000_000_000))
            await race.offer(nil)
        }
        let answer = await race.value()
        // The loser is dropped, not waited on. A narration still generating
        // finishes into a settled race and is discarded; it holds its own
        // session (see ApprovalNarrator.makeSession), so it cannot block or
        // pollute the next ask's.
        work.cancel()
        timer.cancel()
        return answer
    }

    /// Speaks the approval request, and remembers what was said so the
    /// recognizer cannot feed it back to us as an answer. Both decisions — is
    /// this still the ask in front of the user, and what exactly is the line —
    /// belong to `ApprovalQueue.narrationResult`; the phrase goes in, never a
    /// finished line, because the queue is the only producer of an announcement
    /// (ADR 0010 §1).
    private func speakAnnouncement(for requestID: String, object: String?) {
        // The hold cue's re-arm is the reducer's `.rearmApprovalHold` effect
        // since PR 5.3, emitted here and not when the ask arrived: the lead-in
        // is measured from the QUESTION (see approvalHoldCueLeadIn), and with
        // the narrator's head start in between the two, re-arming at arrival
        // would start the count up to a deadline early and drop the ping onto
        // the announcement it is supposed to wait behind.
        conversationEvent(.narrated(requestID: requestID, phrase: object))
    }

    /// Answers one ask. The `DecisionInput` is the only way in, so there is no
    /// path — timer, default, error handler — that can approve a tool without a
    /// human input naming how it was given (natter#81, ADR 0010 §2).
    ///
    /// Routed through the server's `receive` since PR 6.1 rather than straight at
    /// the reducer, so that the rule ADR 0010 §3 exists for is on the live path and
    /// not merely implemented: a spoken answer is accepted only from the client
    /// holding the audio lease, and never from one whose words were captured while
    /// our own voice was playing. In process both always hold — this client claims
    /// the lease at start, and `ApprovalQueue.voiceAnswer` has already refused a
    /// "yes" heard under the announcement — so nothing about today's behaviour
    /// changes; what changes is that the rule now has a caller. 6.3 replaces this
    /// body with the client sending the same envelope over the transport.
    ///
    /// The ack is deliberately dropped. The three channels that reach here
    /// (`decidePermission` from the card, a typed answer, a spoken one) have no
    /// means of retrying and nothing to show a refusal on; when the client owns its
    /// own view of the ask it will render the `Notice` the ack carries.
    private func resolve(_ input: DecisionInput) {
        apply(server.receive(
            ClientEnvelope(
                clientID: clientID, sentAt: clock.now,
                body: .approvalDecision(ApprovalDecision(
                    conversationID: server.primaryConversationID,
                    approvalID: ApprovalID(rawValue: input.requestID),
                    decision: input.decision,
                    via: Self.via(input.source),
                    heardAt: input.source == .voice ? clock.now : nil,
                    capturedWhileSpeaking: input.source == .voice && speaking))),
            speech: speechFacts, now: clock.now
        ).effects)
    }

    /// `NatterApprovals.DecisionSource` → the wire's wider `DecisionVia`, the same
    /// mapping `ConversationReducer.via` makes: `.ui` is §D.4's `touch`, there
    /// being no separate case for a keypress that is not an utterance. The server
    /// maps it back, and refuses every `DecisionVia` case that is not one of these
    /// three — a resolution nobody gave is not something a client may claim
    /// (natter#81).
    private static func via(_ source: DecisionSource) -> DecisionVia {
        switch source {
        case .voice: return .voice
        case .typed: return .typed
        case .ui: return .touch
        }
    }

    /// Refuses everything still parked, so the subprocess is never left
    /// waiting — and a resumed session has no dangling tool_use.
    ///
    /// Teardown only since PR 5.3: barge-in and continuation repair deny through
    /// the reducer, which is where the deny-all-before-interrupt ordering is now
    /// tested. `stopInternal` keeps its own call because it is a field-by-field
    /// teardown the plan deletes at 6.3 rather than turns into an event — and
    /// because the one thing about its order that must not move (answer the
    /// agent, THEN kill the process) is stated there.
    private func denyPendingApprovals(reason: String, message: String, note: String?) {
        apply(server.denyAllApprovals(reason: reason, message: message, note: note))
        rearmApprovalHoldCue()
    }


    /// Carries out what a cue scheduler decided, in order (PR 1.3).
    ///
    /// Synchronous throughout, because every caller is inside `handle` and that
    /// must never gain an `await` (hazard G2): `cues` is a `CuePlayer` whose
    /// `play` is fire-and-forget off-main (L2 — the `.sent` cue has to keep
    /// sounding while the MainActor is frozen), and `log` is actor-local.
    ///
    /// `.stopWorking` is the one action the engine decides anything about: only
    /// the player can see whether a cue was still sounding, so the three
    /// outcomes are traced here rather than guessed in the scheduler.
    private func apply(_ actions: [CueAction]) {
        for action in actions {
            switch action {
            case .play(let cue):
                cues.play(cue)
            case .stopWorking:
                switch cues.stopWorking() {
                case .cut: log("think cue cut (reply starting)")
                case .alreadyFinished: log("think cue clear (ended before the reply)")
                case .none: break
                }
            case .log(let line):
                log(line)
            }
        }
    }

    /// Single writer for the hold-cue schedule, following `refreshMicGate`'s
    /// rule: every change to `pendingApprovals` comes through here, so the
    /// cue cannot outlive the ask it belongs to. Each newly-parked ask gets
    /// its own budget — it is its own unanswered question.
    private func rearmApprovalHoldCue() {
        guard !pendingApprovals.isEmpty else {
            approvalHoldCue.reset()
            return
        }
        approvalHoldCue.rearm(now: clock.now)
    }

    private func failAndStop(_ message: String) {
        if config.auditoryCues { cues.play(.session(.failure)) }
        stopInternal()
        status = .failed(message)
    }

    // MARK: - quiescence seam (PR 3.1, `internal` on purpose)

    /// Returns once every event yielded into the engine's stream BEFORE this
    /// call has been handled. The replay harness's drain (plan §3 PR 3.1):
    /// a golden decision trace is only reproducible if "deliver the input,
    /// then advance the clock" means "the input has been acted on", and the
    /// alternative — sleeping and hoping — is how a replay test becomes flaky.
    ///
    /// Mechanism: yield a sentinel event and await its handling. One stream,
    /// one consumer, FIFO, so the sentinel cannot overtake anything; `handle`
    /// resumes the waiter and logs nothing, so the trace is unchanged by
    /// being drained. A finished stream (`yield` → `.terminated`) and a stop
    /// that races the yield (stopInternal drains the waiter map) both return
    /// rather than hang.
    ///
    /// `internal`, and the only test-only member of this type: product code
    /// has no business waiting for the engine to be idle, and what little
    /// this costs — one enum case, three lines in `handle`, two boxes — is
    /// the price of not having `sleep` in a golden test. It does NOT wait on
    /// the detached pumps (synthesis, playback, the harness and recognizer
    /// forwarders); those rendezvous with the scripted fakes instead, and the
    /// one effect that cannot (a `.spokenEnd` yielded after `play` returns)
    /// is waited on by its recorder line. See
    /// `Tests/NatterReplayTests/TraceReplayer.swift`.
    nonisolated func drain() async {
        guard let events = eventBox.get() else { return }    // not running: nothing is queued
        let id = drainCounter.mutate { counter -> UInt64 in
            counter &+= 1
            return counter
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            drainWaiters.mutate { $0[id] = continuation }
            if case .terminated = events.yield(.drainMarker(id)) {
                drainWaiters.mutate { $0.removeValue(forKey: id) }?.resume()
            }
        }
    }
}

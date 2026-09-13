import AVFoundation
import Foundation
import NatterAgent
import NatterApprovals
import NatterAudio
import NatterClient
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
    public private(set) var status: ChatStatus = .idle { didSet { publisher.markDirty() } }
    /// The client. It owns what plan §1.4 gives the client — the audio graph and
    /// the recognizer behind their protocols, the TTS pipeline and the epoch, the
    /// voice gate, the mic-gate policy, the utterance assembler, the cue player and
    /// both schedulers, the watchdog and the reply chunker — since PR 6.2. This
    /// actor's `handle` still orchestrates: it is the only serialization point
    /// until 6.3 makes this type a façade over the two halves (ADR 0003).
    private let client: VoiceClient
    /// The coalescing view-state stream, the rescue box, the dirty flag and the
    /// monotonic `seq`, in NatterClient since PR 6.2. The DECISION to flush stays
    /// here (`flushSnapshotIfDirty`) because it reads the server's transcript
    /// revision.
    private let publisher: ViewStatePublisher
    /// The wire-derived view of the transcript and the parked approvals, fed by the
    /// `ServerMessage`s arriving over the transport, compared with the legacy state
    /// on every published frame. Evidence for 6.3, not a source of truth — see
    /// `ShadowProjection` and `checkShadowProjection()`.
    private let shadow = ShadowProjection()
    /// The in-process link. Server→client is live: the server's fan-out goes
    /// through `link.server` and arrives back as `Event.server`, so every envelope
    /// really passes through the JSON codec today (ADR 0003's whole reason for
    /// shipping `InProcessLink` first). Client→server is still a direct call —
    /// `resolve`, `sendUtterance` and the interrupts have to produce their effects
    /// in a position the trace depends on, and 6.3 is where they become sends.
    private let link: (client: InProcessClientTransport, server: InProcessServerConnection)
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
    /// The client's equivalent (see `VoiceClient.viewVersion`).
    private var lastPublishedViewVersion: UInt64 = 0
    /// Read-only view for the snapshot, `stop()` and the dirty check. Every
    /// mutation goes through the reducer or `ConversationState`'s own transcript
    /// operations, which is what keeps the revisions honest.
    private var transcriptLog: TranscriptLog { server.transcript }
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
    // The two cue schedulers, their `CueTimings`, the
    // `SPEECHCHAT_THINK_CUE_SCALE` seam and the lazily-resolved announcement
    // voice moved into `NatterClient.VoiceClient` in PR 6.2 (plan §1.4 puts both
    // schedulers and the `CuePlayer` on the client). The env read went with them,
    // through `NatterSupport.ProcessEnvironment.thinkingCueScale` — the
    // architecture check allows it only in that leaf.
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

    // MARK: snapshot stream (NatterClient.ViewStatePublisher since PR 6.2)
    //
    // Both handles are copied out of the publisher at construction so they stay
    // `nonisolated let`s of Sendable values, as they were: `make()` hands them to
    // the view model from the MainActor, and the rescue box is read from the
    // view's event monitor.
    public nonisolated let snapshots: AsyncStream<UISnapshot>
    nonisolated let latestSnapshot: LockedBox<UISnapshot?>
    private var lastPublishedRevision: UInt64 = 0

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
        let publisher = ViewStatePublisher()
        self.publisher = publisher
        self.snapshots = publisher.viewStates
        self.latestSnapshot = publisher.latest
        self.client = VoiceClient(
            config: VoiceClient.Config(
                ttsEngine: config.ttsEngine,
                ttsVoice: config.ttsVoice,
                micMode: config.micMode,
                pauseSeconds: config.pauseSeconds,
                newThoughtSeconds: config.newThoughtSeconds,
                echoCancellation: config.echoCancellation,
                bargeIn: config.bargeIn,
                auditoryCues: config.auditoryCues),
            clock: clock,
            cues: cues,
            restoredPendingSpeech: Self.normalizePending(restoredPendingSpeech))
        self.link = InProcessLink.pair()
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
    }

    // H2 — "the snapshot stream is finished only in deinit" — is now
    // `ViewStatePublisher`'s own `deinit`, which fires immediately after this
    // type's because the publisher is owned by nothing else. The reason it must
    // happen at all is unchanged and stated there: the runtime does NOT finish an
    // `AsyncStream` when its continuation is released, so a consumer parked on
    // `snapshots` after this engine dies would wait forever, pinning the stream
    // storage and its last buffered frame (a full transcript copy).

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
        /// One envelope off the transport, pumped into THIS stream rather than
        /// handled on the pump's own task — plan §1.6's rule, and the reason 6.3
        /// can move the client's half without a second serialization point:
        /// "transport inbound is pumped into the same event stream so server
        /// messages are handled on the same serial loop as mic events".
        case server(ServerEnvelope)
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
    private var tasks: [Task<Void, Never>] = []
    /// The running tick stream (cancelled on stop).
    private var tickHandle: TickHandle?
    /// App Nap / timer-coalescing suppression for the engine's lifetime.
    private var activityToken: NSObjectProtocol?

    // MARK: client state — all of it in `NatterClient.VoiceClient` since PR 6.2
    //
    // The utterance assembler, `speaking`, the reply buffer and its chunker, the
    // echo cooldown, the voice gate, the mic gate and its policy, the live
    // barge-in mode, the gated-flush deadline, the recognizer-idle stamps and the
    // watchdog's rate limiters all moved in together (plan §1.4 assigns every one
    // of them to the client). `inTurn` still reads through to the server, because
    // the turn is the conversation's.
    private var inTurn: Bool { server.inTurn }
    /// What the client needs to know about the turn the server owns, as of now.
    /// Four of the six fields are marked CLIENT in `ConversationState` and move
    /// into `VoiceClient` at 6.3; until then they travel with the call rather than
    /// being mirrored where they could drift (`TurnFacts`, and `SpeechFacts` in the
    /// other direction).
    private var turnFacts: TurnFacts {
        TurnFacts(
            inTurn: server.inTurn,
            sentenceCount: server.turnSentenceCount,
            audioFinishedCount: server.turnAudioFinishedCount,
            endOfSpeechCuePending: server.endOfSpeechCuePending,
            startedAt: server.turnStartedAt,
            pendingApprovalCount: server.pendingApprovals.count)
    }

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
            thinkCueScale: VoiceClient.thinkingCueScale))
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
        case .micLevel, .tick, .claudeDelta, .drainMarker, .server:
            // `.server` is deliberately silent: every envelope in it is the
            // rendering of something this loop has ALREADY logged on its way
            // through the reducer, and a second line per wire message would double
            // the trace while saying nothing new. What the projection disagrees
            // about is logged once, by `checkShadowProjection`.
            break
        case .transcript(let text, let isFinal):
            log("stt \(isFinal ? "FINAL" : "vol  ") [spk=\(client.isSpeaking ? 1 : 0) turn=\(inTurn ? 1 : 0) fin=\(client.finalsCount)] \(String(text.prefix(70)))")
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
        apply(client.armMicForStart())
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
                client.playReadyCue()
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
    public var pendingSpeechText: String? { client.pendingSpeechText }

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

        // Preheat the analyzer (model load, ANE warmup) so the FIRST
        // utterance doesn't pay the cold-start penalty — Apple-recommended
        // (forum thread 794720: finalization 2.2s → 1.45s average with
        // preheat). Best-effort: a failure here only costs the optimization.
        try? await speechSource.preheat()
        try checkStillStarting(gen)

        let (events, eventBuilder) = AsyncStream<Event>.makeStream()
        eventBox.set(eventBuilder)

        // The graph (engine, player, fixed 48 kHz mono playback connection), the
        // AEC attempt, the mic tap and the device-change observer are all the
        // client's since PR 6.2; the two AEC trace lines come back as effects so
        // the bytes and their position are unchanged. The tap's two callbacks, the
        // observer and the pipeline's two close over this continuation, never over
        // the actor (G1).
        let hooks = VoiceClient.Hooks(
            onLevel: { eventBuilder.yield(.micLevel($0)) },
            onAudioConfigChanged: { eventBuilder.yield(.audioConfigChanged) },
            onSpokenStart: { eventBuilder.yield(.spokenStart) },
            onSpokenEnd: { cancelled, type in
                eventBuilder.yield(.spokenEnd(cancelled: cancelled, type: type))
            })
        apply(try client.attach(audio: try backends.audio(), speech: speechSource, hooks: hooks))

        try client.startAudio()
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

        // Subscribe the in-process client to the conversation and pump the
        // envelopes through the link into THIS stream (plan §1.6: server messages
        // are handled on the same serial loop as mic events). Two hops, one per
        // direction of the codec, because that is what makes the JSON round trip
        // real today rather than at the first socket (ADR 0003). The cursor is nil,
        // so the first thing that arrives is a `snapshot`.
        let subscription = server.subscribe(
            Subscribe(conversationID: server.primaryConversationID, cursor: nil),
            from: clientID, now: clock.now)
        let connection = link.server
        tasks.append(Task.detached(priority: .userInitiated) {
            for await envelope in subscription.envelopes {
                try? connection.sendNow(envelope)
            }
        })
        let inbound = link.client.inbound
        tasks.append(Task.detached(priority: .userInitiated) {
            for await envelope in inbound {
                eventBuilder.yield(.server(envelope))
            }
        })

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

        // TTS pipeline: sentences → (generate wav) → wavs → (play). Two stages so
        // the next sentence is synthesized while the current one plays. The
        // client's since PR 6.2 (plan §1.4); its tasks fold into the same
        // cancellation sweep as every other pump, unchanged.
        tasks.append(contentsOf: client.startSpeechPipeline(
            synthesizer: synthesizer, hooks: hooks))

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

    // `installMicTap` and the client half of `handleAudioConfigChange` moved into
    // `VoiceClient` in PR 6.2 with the audio backend they drive.

    private func stopInternal() {
        // A stall whose ticks never resumed before stop would otherwise leave
        // no trace (the watchdog logs on the NEXT tick, which never came).
        apply(client.stallLineAtStop())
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
        // The epoch bump, the playback stop, the graph stop (tap removal and the
        // configuration-change observer with it) and the pipeline's finish, in the
        // order they have always been in — the client's since PR 6.2. Before PR 0.6
        // the observer was removed a few synchronous statements earlier, before
        // `running = false`; a notification landing in that window was and is
        // dropped by the generation guard in run(), so the order is observably the
        // same.
        client.stopDevices()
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
        client.shutdownSynthesizer()
        // Unconditional, unlike the denyPendingApprovals call above: an ask
        // withdrawn mid-narration leaves nothing parked but the model call
        // still running, and it is not in `tasks` to be swept below. Goes
        // straight at the task rather than through the queue for that reason —
        // the queue, having nothing parked, has nothing to cancel.
        narration?.cancel()
        narration = nil
        for task in tasks { task.cancel() }
        tasks.removeAll()
        eventBox.set(nil)
        server.markAssistantTurnComplete()
        server.endTurn()
        // Pending asks were refused above, so this only drops the echo window
        // and the narration bookkeeping; `alwaysAllowed` deliberately survives
        // (it is the user's standing intent, and was never cleared here either).
        server.resetApprovals()
        // Every client field back to its starting value, in the order this list had
        // them (`VoiceClient.reset`), including `speaking` and the mic gate.
        client.reset()
        server.clearInterruptAcks()
        // The wire-derived shadow goes too: the next session's divergences are its
        // own, and a projection carried across a restart would report the gap
        // between two different conversations.
        shadow.reset()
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
        if transcriptLog.revision != lastPublishedRevision { publisher.markDirty() }
        // The conversation's and the client's own dirty signals, since PR 6.1 and
        // 6.2: both states live in another object now, so the `didSet`s that used
        // to mark the flag here are counters compared here. One bump per mutation,
        // which is one per `didSet` before it.
        if server.stateVersion != lastPublishedStateVersion { publisher.markDirty() }
        if client.viewVersion != lastPublishedViewVersion { publisher.markDirty() }
        guard publisher.isDirty else { return }
        lastPublishedRevision = transcriptLog.revision
        lastPublishedStateVersion = server.stateVersion
        lastPublishedViewVersion = client.viewVersion
        publisher.flushIfDirty { seq in self.makeSnapshot(seq: seq) }
        checkShadowProjection()
    }

    /// DEBUG only, and report-only: does the wire describe what the app is showing?
    ///
    /// After PR 6.2 the client half CAN derive the transcript and the parked asks
    /// from the `ServerMessage`s the transport delivers, and it does — into
    /// `shadow`, beside the legacy state rather than instead of it. Switching the
    /// source of truth and moving the code in one PR would give a diff where "it
    /// still works" proves nothing; this gives 6.3 a list of exactly where the two
    /// disagree, measured on real sessions. Each distinct divergence is logged once.
    private func checkShadowProjection() {
        #if DEBUG
        if let line = shadow.divergence(
            transcript: transcriptLog.turns, pendingApprovals: pendingApprovals,
            upTo: server.latestSeq) {
            log(line)
        }
        #endif
    }

    /// One frame. The server half (transcript, session id, model, parked asks) and
    /// the client half (`partialText`, `micOpen`, `bargeIn`, pending speech) meet
    /// here for the last time: §B.7 has the client composing the whole of it from
    /// `stateCore` plus its own audio facts, which is 6.3's cutover.
    private func makeSnapshot(seq: UInt64) -> UISnapshot {
        UISnapshot(
            status: status,
            transcript: transcriptLog.turns,
            transcriptRevision: transcriptLog.revision,
            structureRevision: transcriptLog.structureRevision,
            partialText: client.partialText,
            micOpen: client.micOpen,
            bargeIn: client.bargeInMode,
            claudeSessionID: claudeSessionID,
            activeModel: activeModel,
            pendingApprovals: pendingApprovals,
            pendingSpeechText: pendingSpeechText,
            seq: seq,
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
            client.noteTranscriptArrived(isFinal: isFinal)
            if client.isEchoCooldown() {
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
                text: text, isFinal: isFinal, now: clock.now, speaking: client.isSpeaking
            ) {
            case .noPendingAsk, .notAnAnswer:
                break
            case .ownAnnouncementEcho(let line):
                if let line { log(line) }
                return
            case .answer(let input):
                client.clearAccumulatedSpeech()
                resolve(input)
                return
            }
            // Backchannels while a reply is playing or pending ("mm-hmm",
            // "yeah", "okay") are the user following along, not an
            // interruption and not content — a field trace showed "Mm-hmm."
            // killing playback and then getting sent as its own turn.
            if client.isBackchannel(text), client.isSpeaking || inTurn || isContinuation() {
                log("backchannel ignored [spk=\(client.isSpeaking ? 1 : 0) turn=\(inTurn ? 1 : 0)]: \(String(text.prefix(30)))")
                return
            }
            if client.isGatedAndClosed {
                // Tail results for PRE-close audio, arriving after the gated
                // send (the recognizer lags by seconds). These are the user's
                // words, not new input: they must never barge into or cancel
                // a reply as if freshly spoken, and they must not strand.
                if isFinal, client.isGatedTailDuplicate(text) {
                    // Re-recognition of audio the send already covered.
                    log("gated tail duplicate dropped: \(String(text.prefix(40)))")
                    return
                }
                if isContinuation(), isFinal || text.count >= 4,
                   client.bargeInMode.allowsSpeechInterrupt {
                    // Nothing of the reply has been heard yet — reclaim the
                    // sent fragment, merge the tail in, and let the
                    // close-flush re-send the whole thought. With barge-in
                    // off nothing from the mic may cancel a reply, so the
                    // tail falls through to the follow-up leg below instead:
                    // the words still land, just after the turn ends.
                    continueUtterance(cause: "gated tail")
                    client.armGatedFlush(reset: true)
                } else if isFinal, !text.isEmpty {
                    // Reply already heard (or long past): the tail becomes a
                    // follow-up send once the turn is idle.
                    client.armGatedFlush(reset: false)
                }
                // Fall through to the shared accumulation below.
            } else if client.isSpeaking || inTurn {
                // Barge-in off: while the assistant has the floor the mic
                // cannot interrupt it, reclaim it, OR accumulate — the whole
                // point of the switch is that a noisy room cannot reach the
                // reply, and words kept here would surface as a spurious
                // follow-up turn the moment it ended. The user waits the
                // reply out; explicit gestures (Interrupt, talk key, typing)
                // still cut in, and a parked permission ask still owns the
                // next "yes"/"no" (handled above this branch).
                guard client.bargeInMode.allowsSpeechInterrupt else {
                    if let line = client.bargeInOffLine(text: text, facts: turnFacts) {
                        apply([line])
                    }
                    return
                }
                // Without echo cancellation the bot hears its own voice while
                // audio plays — ignore the mic in that mode. Short fragments
                // are ignored as echo/noise everywhere.
                if client.isSpeaking, !client.aecActive { return }
                guard text.count >= 4 else { return }
                // While Claude is silently working (tools running, nothing
                // playing), demand a longer utterance before cancelling — a
                // cough or side remark shouldn't kill a coding task mid-run.
                if inTurn, !client.isSpeaking, !isContinuation(), text.count < 12 { return }
                if isContinuation() {
                    continueUtterance(cause: "speech \"\(String(text.suffix(24)))\"")
                } else {
                    bargeIn(cause: "speech \"\(String(text.suffix(24)))\"")
                }
            } else if isContinuation(), text.count >= 4,
                      client.bargeInMode.allowsSpeechInterrupt {
                // Turn already completed but its audio hasn't reached the
                // user yet (still synthesizing / queued): resuming speech
                // reclaims the utterance the same way — the reply is
                // discarded unheard and the merged thought re-sends.
                // Skipped with barge-in off; the words fall through to the
                // accumulation below as a fresh utterance, since the turn
                // itself is already over here.
                continueUtterance(cause: "speech \"\(String(text.suffix(24)))\"")
            }
            // Finals/volatile/partial accumulation and the speech-sample
            // harvesting that rides on it (`VoiceClient.accumulate`, PR 6.2 over
            // NatterUtterance's `accumulate` from 3.2 and NatterVoiceGate's
            // `harvestSpeechSample` from 3.3).
            client.accumulate(text: text, isFinal: isFinal, facts: turnFacts)

        case .micLevel(let level):
            // The energy path, client-side since PR 6.2 over `VoiceGate.ingest`
            // (3.3); the barge-in-vs-continuation decision goes with it, because
            // `isContinuation()` is the client's judgement about what the user has
            // heard.
            apply(client.micLevel(level, facts: turnFacts))

        case .tick(let produced):
            // Watchdog → mute-tail expiry → calibration → heartbeat → the two cue
            // ladders → endpointing / gated flush, in that order, all in
            // `VoiceClient.tick` since PR 6.2 (plan §1.4's own list). The sends it
            // decides on come back as `.send` effects, because only the
            // conversation can accept one.
            apply(client.tick(produced: produced, running: running, facts: turnFacts))

        case .forceSend:
            apply(client.forceSend(facts: turnFacts))

        case .manualInterrupt:
            guard client.isSpeaking || inTurn else { return }
            bargeIn(cause: "manual")

        case .setBargeIn(let mode):
            apply(client.setBargeIn(mode))

        case .micPress:
            apply(client.micPress(facts: turnFacts))

        case .micRelease:
            apply(client.micRelease())

        case .micToggle:
            apply(client.micToggle(facts: turnFacts))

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
            if client.isSpeaking || inTurn {
                if isContinuation() {
                    continueUtterance(cause: "typed")
                } else {
                    bargeIn(cause: "typed")
                }
            }
            apply(client.appendTyped(trimmed))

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
            guard running else { return }
            apply(client.handleAudioConfigChange())

        case .spokenStart:
            // `speaking`, cutting a working cue that is still sounding under the
            // reply's opening words, and the barge-in-off mute are all the client's
            // (`VoiceClient.spokenStart`, PR 6.2).
            apply(client.spokenStart())

        case .spokenEnd(let cancelled, let type):
            // An approval announcement is the ONE utterance the user is meant to
            // answer the instant it stops, so it does not get the mute tail. The
            // tail keeps the mic off a REPLY: `speaking` flaps per sentence, and
            // unmuting in every inter-sentence gap would let exactly the echo the
            // mute exists to prevent back in. A parked ask ends the turn's speech,
            // so the announcement is always the last thing queued and there is no
            // next sentence to protect — while 0.4s of tail plus up to a tick of
            // granularity swallowed the whole of an immediate "yes". Not quietly,
            // either: the tap feeds the recognizer SILENCE while gated, so the
            // answer did not arrive faint, it never existed. Same reasoning and the
            // same line as interruptPlayback() — the user is talking NOW, not 0.4s
            // from now. Whether an ask is parked is the SERVER's fact, which is why
            // it is read here and handed in.
            let answerExpected = type == .announcement && !pendingApprovals.isEmpty
            apply(client.spokenEnd(
                cancelled: cancelled, answerExpected: answerExpected,
                hasPendingApprovals: !pendingApprovals.isEmpty, facts: turnFacts))
            // A cancelled sentence was not heard — crediting it disabled
            // legitimate continuations (audited).
            if !cancelled {
                server.noteReplyAudioFinished()
                cueIfSpeechFinished()
            }

        case .appNote(let line):
            log("app  \(line)")

        case .server(let envelope):
            // Folded into the wire-derived shadow and nothing else: the legacy
            // state is still the source of truth (see `checkShadowProjection`).
            shadow.apply(envelope)

        case .drainMarker(let id):
            // Everything yielded before this marker has been handled (one
            // stream, one consumer, FIFO), so the waiting `drain()` may return.
            drainWaiters.mutate { $0.removeValue(forKey: id) }?.resume()
        }
    }

    // MARK: the client's halves, ported through `VoiceClient` (PR 6.2)
    //
    // `refreshMicGate`, `openMic`, `closeMicAndSend`, `flushGatedSend`, the
    // endpoint and gated-flush decisions, `speak`, `voice(for:)`,
    // `interruptPlayback` and both cue schedulers' appliers all moved into
    // `NatterClient.VoiceClient` (plan §1.4). What is left here is the
    // orchestration that needs BOTH halves, which is what 6.3 removes by making
    // this type a façade.

    /// The "your turn" cue. `endOfSpeechCuePending` still lives in
    /// `ConversationState` (it is reset by the send, which is the conversation's),
    /// so the client decides whether the cue fires and this clears the flag.
    private func cueIfSpeechFinished() {
        if client.endOfSpeechCue(facts: turnFacts) { server.clearEndOfSpeechCue() }
    }

    /// Stops playback and invalidates queued speech. `endOfSpeechCuePending` is
    /// cleared right after rather than in the middle of the client's own sequence:
    /// nothing between the two writes a trace line, so the order is unobservable.
    private func interruptPlayback() {
        apply(client.interruptPlayback())
        server.clearEndOfSpeechCue()
    }

    /// The user cut the assistant off. The server half — the `BARGE-IN` line,
    /// deny-all BEFORE the harness interrupt (a parked ask holds the turn open,
    /// so the interrupt alone would not end it; verified against the CLI, the
    /// subprocess survives this pair and the next turn works), the ack
    /// accounting, closing the assistant turn and the `[interrupted]` notice —
    /// is `ConversationReducer` since PR 5.3, which is where that ordering is
    /// now tested. What stays on the client side is stopping playback (ordered
    /// by the reducer's `.stopSpeaking`, so its position in the trace is
    /// unchanged) and forgetting what was last sent, which is the assembler's.
    private func bargeIn(cause: String) {
        conversationEvent(.bargeIn(cause: cause, speech: speechFacts))
        client.forgetLastSent()
    }

    /// The user resumed talking right after an eager send, before the reply got
    /// anywhere — they weren't done. `VoiceClient.isContinuation` is the whole of
    /// the judgement; the turn facts it needs are the server's for now.
    private func isContinuation() -> Bool { client.isContinuation(facts: turnFacts) }

    private func continueUtterance(cause: String) {
        // The server half — the `CONTINUE` line, deny-all, the interrupt, the
        // ack accounting and withdrawing the exchange's two transcript turns —
        // is `ConversationReducer.continuation` since PR 5.3. Playback is
        // stopped by its `.stopSpeaking` effect, in the same position.
        conversationEvent(.continuation(
            cause: cause, restoringSegments: client.restorableSegmentCount))
        client.restoreForContinuation()
    }

    /// One user turn leaves. The client half is `VoiceClient.noteSent` — the
    /// `.sent` cue, the assembler's record of what was sent (which is what a
    /// continuation restores) and clearing the preview line; the server half (the
    /// `SEND` line, the turn state, the user's transcript bubble, `.thinking`, and
    /// the harness write) is `ConversationReducer.send` since PR 5.3.
    private func sendUtterance(_ utterance: String, segments: [String]) {
        client.noteSent(utterance: utterance, segments: segments)
        // The exchange id is the client's (plan §1.3), and this is the client
        // half: one per send, naming the input→output pair the wire messages
        // carry. 6.3's `VoiceClient` sends it in the `utterance` command.
        conversationEvent(.send(
            utterance: utterance, exchangeID: ExchangeID(), speech: speechFacts))
    }

    /// Queues one utterance for synthesis. `turnSentenceCount` is incremented
    /// exactly here — the single place — so the end-of-speech cue's accounting
    /// cannot drift from what was actually queued, the approval announcement
    /// included.
    private func speak(_ text: String, as type: SpeechType, epoch queuedEpoch: Int) {
        apply(client.speak(text, as: type, epoch: queuedEpoch))
        server.noteSentenceQueued()
    }

    /// Still spelled this way at its remaining call sites (the local-voice
    /// install progress, and the `.notice` approval effect); the transcript
    /// operation is `ConversationState.appendNotice` since PR 5.3.
    private func appendNotice(_ text: String) {
        server.appendNotice(text)
    }

    /// Carries out one `ClientEffect` list, in order (PR 6.2). The order IS the
    /// behaviour, the same way it is for the two appliers below: a `gated flush`
    /// line precedes the send it explains, and `openMic`'s gate refresh has to see
    /// the state the interrupt it asked for left behind (`.finishOpeningMic`).
    ///
    /// Synchronous throughout, because every caller is inside `handle` and that
    /// must never gain an `await` (hazard G2).
    private func apply(_ effects: [ClientEffect]) {
        for effect in effects {
            switch effect {
            case .log(let line):
                log(line)
            case .send(let utterance, let segments):
                sendUtterance(utterance, segments: segments)
            case .bargeIn(let cause):
                bargeIn(cause: cause)
            case .continuation(let cause):
                continueUtterance(cause: cause)
            case .status(let next):
                // The `running` guard stays here: a status written after teardown
                // would contradict what `stop()` returned (H1).
                if running { status = next }
            case .fail(let message):
                failAndStop(message)
            case .finishOpeningMic:
                apply(client.finishOpeningMic())
            }
        }
    }

    // MARK: - conversation (NatterConversation, PR 5.3)

    /// What the reducer needs to know about the client's audio right now. Both
    /// facts are the client's by plan §1.3 and both are read by code that moved
    /// into the reducer, so they travel with the event instead of being mirrored
    /// where they could drift (see `SpeechFacts`).
    private var speechFacts: SpeechFacts {
        SpeechFacts(epoch: client.speechEpoch, speaking: client.isSpeaking)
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
                // a turn the user is still listening to. The count comes back so
                // `turnSentenceCount` is still incremented exactly once per queued
                // sentence, here, where it always was.
                queue(client.replyText(text, epoch: server.turnEpoch))

            case .replyFlush:
                queue(client.replyFlush(epoch: server.turnEpoch))

            case .replyDiscard:
                client.replyDiscard()

            case .stopSpeaking:
                interruptPlayback()

            case .turnEnded:
                // lastSentUtterance deliberately survives turn completion: the
                // reply audio may still be synthesizing/queued, and speech that
                // resumes before any of it is heard reclaims the utterance as a
                // continuation (isContinuation gates on turnAudioFinishedCount).
                client.noteTurnEnded()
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
                speak(line, as: type, epoch: client.speechEpoch)
            case .cue(let cue):
                client.playApprovalCue(Self.earcon(for: cue))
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
                    capturedWhileSpeaking: input.source == .voice && client.isSpeaking))),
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


    /// Applies both halves of `VoiceClient.replyText`/`replyFlush`: the effects in
    /// order, then one `turnSentenceCount` increment per sentence the chunker
    /// queued. The count is the server's for now (the send resets it), which is why
    /// it is not simply `speak`'s own business.
    private func queue(_ result: (effects: [ClientEffect], queued: Int)) {
        apply(result.effects)
        for _ in 0..<result.queued { server.noteSentenceQueued() }
    }

    /// Single writer for the hold-cue schedule, following the mic gate's rule:
    /// every change to `pendingApprovals` comes through here, so the cue cannot
    /// outlive the ask it belongs to. The schedule is the client's
    /// (`VoiceClient.rearmApprovalHold`); which asks are parked is the server's.
    private func rearmApprovalHoldCue() {
        client.rearmApprovalHold(hasPendingApprovals: !pendingApprovals.isEmpty)
    }

    private func failAndStop(_ message: String) {
        client.playFailureCue()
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

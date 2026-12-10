import AVFoundation
import Foundation
import NatterAgent
import NatterApprovals
import NatterAudio
import NatterClient
import NatterConversation
import NatterCues
import NatterDisplay
import NatterProtocol
import NatterServer
import NatterSpeech
import NatterSupport
import NatterTrace
import NatterUtterance
import NatterVoiceGate
import Speech

// MARK: - the host of the event loop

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
/// ClientViewState values — no shared mutable state across tasks.
///
/// ## The HOST, since PR 8.1 (plan §3 Phase 8.1, §1.6, ADR 0003, ADR 0012)
///
/// It was `ChatEngine` — the whole pipeline until 6.2, a façade over the two halves
/// from 6.3 — and 8.1 deleted the façade: the typealias files that made
/// `SpeechChatCore` something to import are gone, the target with them, and what is
/// left is this, named for what it is. Plan §1.6 calls it `actor VoiceClient` and
/// puts it in NatterClient; it is `actor VoiceSession` in NatterComposition instead,
/// for the reason ADR 0012 records — the three effect appliers below switch over
/// `ConversationEffect` and `ApprovalEffect`, which are two SERVER modules'
/// vocabularies, so the host is a both-halves module by construction and
/// `NatterClient.VoiceClient` stays the name of the client half it owns.
///
/// Inside it there are four things and no conversation state of its own:
///
///  - one `NatterServer.SessionServer` — the conversation and its reducer, the agent
///    harness, the audio lease, the replay ring, the subscribers;
///  - one `NatterClient.VoiceClient` — the audio graph, the recognizer, the TTS
///    pipeline and its epoch, the gate, the assembler, the cues, the watchdog, AND
///    this client's own view of the conversation, reduced from the wire;
///  - one synchronous `InProcessLink` between them, JSON codec included;
///  - one `FlightRecorder` both halves write through (`.log` effects), so the trace
///    is one file with one epoch and monotone stamps.
///
/// What is in this type is what only a host can do: own the event loop, own the
/// recorder, apply the effect lists in order, and run the one unstructured thing in
/// the design (the approval narrator's 0.8 s race). Both halves are confined to this
/// actor's executor — direct calls, no awaits — which is what keeps `handle` and
/// `stop()` await-free (G2/G3). Separate executors arrive with the network transport,
/// and `stop()` becomes async then, as its own decision (ADR 0012).
///
/// The surface is what it was, minus the deprecated `make` 6.4 replaced with
/// `InProcessComposition.make`: `start`/`beginStart`/`stop`, the nonisolated control
/// funcs, `snapshots`, `latestSnapshot`, `status`, `pendingSpeechText`, `setBargeIn`,
/// `decidePermission`, `sendText`, `noteExternal`.
public actor VoiceSession {
    /// Composed, not stored, since PR 6.3: this client's own lifecycle phase plus
    /// whether it is speaking plus the conversation's phase off the wire. §1.3 ("`status`
    /// is composed client-side from `stateCore.phase` + local audio facts"); the table
    /// and its test are in `NatterClient.ClientStatus`, which is the only producer.
    ///
    /// H1 is unchanged — the CLI reads this after `start()` returns and gets
    /// post-start truth — and so is the rule that nothing can contradict what `stop()`
    /// returned: after teardown `clientPhase` is `.stopped` or `.failed`, and those two
    /// ignore the conversation entirely.
    public var status: ChatStatus {
        ClientStatus.compose(
            phase: clientPhase, speaking: client.isSpeaking,
            conversation: client.conversationPhase, failure: lastFailure)
    }
    /// The half of the status no conversation can know about (the pipeline's own
    /// lifecycle). Written by the five places that used to write `status` directly:
    /// `commitStart`, `runStartPipeline`, `ensureLocalVoicesInstalled`, `failAndStop`
    /// and `stop`.
    private var clientPhase: ClientPhase = .stopped { didSet { publisher.markDirty() } }
    /// The reason the conversation itself failed, for the one instant between
    /// `stateCore(phase: .failed)` arriving and `failAndStop` putting the same message
    /// on `clientPhase`.
    private var lastFailure: EngineFailure?
    /// The client half (plan §1.4; `NatterClient.VoiceClient`). Everything about the
    /// device — audio, recognition, speech, cues, the gate, the assembler — and, since
    /// PR 6.3, this client's view of the conversation itself.
    private let client: VoiceClient
    /// The coalescing view-state stream, the rescue box, the dirty flag and the
    /// monotonic `seq` (`NatterClient.ViewStatePublisher`). The DECISION to flush
    /// stays here, because only the host knows an event has been fully handled.
    private let publisher: ViewStatePublisher
    /// The in-process link, both directions, synchronous (ADR 0003: "both sides are
    /// confined to the host's executor — direct calls, no awaits").
    ///
    /// Every envelope still passes through the JSON codec, which is the whole reason
    /// `InProcessLink` shipped before any socket: a type that is not wire-safe fails
    /// today. What changed at 6.3 is the delivery. PR 6.2 pumped the server's fan-out
    /// through two detached tasks, so the client's view of the conversation lagged the
    /// server by one event on every turn — harmless while the legacy state was the
    /// source of truth, fatal once the frame is built from the wire: the frame would
    /// describe the event before the one that produced it. Now the server hands each
    /// envelope over inside the call that produced it and the engine drains the queue
    /// before it applies that event's effects, so the client is never behind.
    private let link = InProcessLink.synchronous()
    /// This engine's subscription, so teardown can detach it.
    private var subscription: SessionServer.SubscriberID?
    /// The server half (plan §1.1; `NatterServer.SessionServer`): the conversation and
    /// its reducer, the harness, the lease, the ring, the subscribers. Every event that
    /// moves the conversation reaches it through `conversationEvent(_:)` or, for the
    /// three things a client SENDS, through `send(_:)` and the link.
    ///
    /// Built in `init` and not in `startPipeline`, against the plan's wording, because
    /// the conversation exists before the pipeline does: `stop()` on a never-started
    /// engine must still return the restored transcript. What `startPipeline` owns is
    /// the harness and the lease claim, both of which need a live pipeline.
    private let server: SessionServer
    /// The agent-driven display channel for this session's whole life (ADR
    /// 0018, natter#202 phase B): nil when `config.displayOptions` was nil
    /// (the `natter` CLI's choice) or when setup failed (a traced, non-fatal
    /// failure — see `startPipeline`, where setup happens: it needs `self`,
    /// which an actor's synchronous `init` cannot safely capture). One
    /// `DisplayChannel`, reused across any harness RELAUNCH within this
    /// same `VoiceSession` (natter#165's resume-after-death path) rather
    /// than minted fresh per launch: the token authorizes this SESSION's
    /// socket, not one particular subprocess, and a settings change that
    /// really does need a fresh token tears down this whole actor and
    /// builds a new one (`AppModel`), which is where "a relaunch mints a
    /// new token" (the task's wording) actually happens.
    private var displayChannel: DisplayChannel?
    /// The socket server bound to `displayChannel`'s path, if setup
    /// succeeded. Stopped in `stopInternal`.
    private var displaySocketServer: DisplaySocketServer?
    /// The presentation in progress, if any (ADR 0018 decision 6, natter#204):
    /// `NatterDisplay.PresentationScheduler`, a pure value this actor feeds with
    /// the pipeline's signals and the approval queue's state and whose effects
    /// it applies — hosted the way the server hosts `ApprovalQueue`.
    private var presentation = PresentationScheduler()
    /// The `present` socket call waiting for its presentation to end. Resumed
    /// exactly once, only through `resumePresentationWaiter`, which takes it
    /// before resuming: by the scheduler's `.finish` or `.refused`, or by
    /// `stopInternal`. The wall-clock cap is a `.finish` too.
    private var presentationWaiter: CheckedContinuation<Result<String, DisplayError>, Never>?
    /// natter's note for the agent about a presentation the user cut off,
    /// waiting for the next user turn to carry it (natter#211, `AgentNote`).
    /// Set by a barge-in or continuation `.finish`; taken, once, only by
    /// `takeAgentNotes` on the next `.harnessSend`; dropped in `stopInternal`
    /// with the harness it was meant for.
    private var pendingAgentNote: AgentNote?
    /// What the harness factory closure (built in `init`) reads for
    /// `HarnessLaunchSpec.displayMCPConfigPath` — see that closure's doc
    /// comment for why a box, not a captured value. Never re-assigned;
    /// `startPipeline` calls its own `.set(_:)`, not this property.
    private let displayMCPConfigPathBox: LockedBox<String?>
    /// What the last published frame was built from: the client's device facts
    /// (`VoiceClient.viewVersion`) and its view of the conversation
    /// (`ClientProjection.version`). Both are monotone counters compared here, which
    /// is what the transcript revision check used to be — see `flushSnapshotIfDirty`.
    /// The server's `stateVersion` is no longer one of them: nothing server-side feeds
    /// a frame directly any more, it arrives as envelopes.
    private var lastPublishedViewVersion: UInt64 = 0
    private var lastPublishedProjectionVersion: UInt64 = 0
    /// The server's parked asks, read in exactly one place since PR 6.3 — the DEBUG
    /// consistency check — because what the app shows comes from the client's own
    /// view of them now (`VoiceClient.pendingApprovals`). The state machine itself is
    /// `NatterApprovals.ApprovalQueue` inside `ConversationState`, and this host
    /// supplies the four things only it has (the harness handle, the cue player, the
    /// TTS pipeline, the recorder) by applying the effects it returns, in order.
    private var pendingApprovals: [PermissionAsk] { server.pendingApprovals }
    /// Every settled ask leaves the engine through here (PR 5.2b), which is what
    /// lets the app and the CLI persist an "always allow" whichever channel
    /// answered it. Before this, only the card's buttons reached
    /// `PermissionRuleStore.record`, so a rule said out loud lived for one
    /// session and the tool prompted again at the next launch.
    ///
    /// A `nonisolated let` callback and NOT a field on `ClientViewState`: snapshots
    /// coalesce, and the view model's rescue drain deliberately applies only the
    /// newest frame (H2/H8, `ConversationViewModel.drainLatest`). Two decisions close
    /// together — parallel tool calls, or a decision landing while the MainActor
    /// is in one of the freezes the whole rescue path exists for — would lose
    /// one, and the thing lost would be a persisted rule: silently, which is the
    /// failure mode this commit is fixing. A callback cannot drop one.
    ///
    /// Called synchronously from inside `handle`, so it must not block and must
    /// not await; the app's implementation hops to the MainActor with a `Task`,
    /// exactly as `viewModel.diagnostics` does in the other direction.
    private nonisolated let onApprovalResolved: (@Sendable (NatterApprovals.ApprovalResolved) -> Void)?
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

    // MARK: snapshot stream
    //
    // Both handles are copied out of the publisher at construction so they stay
    // `nonisolated let`s of Sendable values: `make()` hands them to the view model
    // from the MainActor, and the rescue box is read from the view's event monitor.
    public nonisolated let snapshots: AsyncStream<ClientViewState>
    nonisolated let latestSnapshot: LockedBox<ClientViewState?>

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
                onApprovalResolved: (@Sendable (NatterApprovals.ApprovalResolved) -> Void)? = nil) {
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
            // One value, not a field-by-field copy, since PR 7.4b: the per-device
            // half IS `VoiceClient.Config` now (ADR 0011), so there is nothing
            // left here to get out of step with it.
            config: config.audio,
            clock: clock,
            cues: cues,
            restoredPendingSpeech: Self.normalizePending(restoredPendingSpeech),
            restoredTranscript: Self.normalizeRestored(restoredTranscript))

        // The harness factory, not a harness: `startPipeline` asks the server to
        // launch one (and `stopInternal` to shut it down), so the server owns the
        // agent session for the whole of its life (§1.4). `config.resumeSessionID`
        // only seeds the server; which session a launch resumes is the server's call,
        // made at each launch, so a restart of this engine resumes the session its
        // first start began (natter#165) — see `SessionServer.launchHarness`.
        //
        // `displayMCPConfigPathBox` (ADR 0018, natter#202 phase B): the
        // harness factory closure is built here, once, and `SessionServer`
        // may call it more than once over this session's life (a harness
        // restart resumes the SAME session, natter#165) — but the display
        // channel's socket and token are set up later, in `startPipeline`
        // (see there for why: it needs `self`, which an actor's synchronous
        // `init` cannot safely capture in an escaping closure once other
        // isolated properties still need to be assigned). A `LockedBox` lets
        // this closure read whatever `startPipeline` resolved without
        // capturing a mutable `var` in an `@Sendable` escaping closure —
        // nil until then, which is exactly "no display channel", the
        // existing safe default.
        let displayMCPConfigPathBox = LockedBox<String?>(nil)
        self.displayMCPConfigPathBox = displayMCPConfigPathBox
        self.server = SessionServer(
            conversation: ConversationState(
                restoredTranscript: Self.normalizeRestored(restoredTranscript),
                alwaysAllowedTools: config.alwaysAllowedTools
            ),
            resumeSessionID: config.resumeSessionID,
            harnessFactory: { resumeSessionID in
                var launch = config
                launch.resumeSessionID = resumeSessionID
                launch.displayMCPConfigPath = displayMCPConfigPathBox.get()
                return try backends.harness(launch)
            }
        )
    }

    /// The actual, synchronous-once-inside-the-actor call into
    /// `SessionServer.showDisplay` (ADR 0018, natter#202 phase B) — G2/G3:
    /// no `await` in the body. Called only from the display socket's
    /// handler closure (`startPipeline`), which races it against a fixed
    /// timeout so a stuck or backed-up event loop can never wedge the
    /// socket connection behind it. `panel` is the canvas panel the socket
    /// server resolved for a `show` (natter#206 phase B), nil for `showDiff`.
    private func handleDisplayCommand(_ command: DisplayCommand, panel: PanelID?) -> Result<PanelID, DisplayError> {
        .success(server.showDisplay(command, on: panel, now: clock.now))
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
    ) -> ClientViewState {
        let pending = normalizePending(restoredPendingSpeech)
        return ClientViewState(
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
        case claudeToolUse(
            name: String, rawArgument: String, rawArgumentIsStructured: Bool,
            fileEdit: FileEdit?)
        case permissionAsk(PermissionAsk)
        case permissionCancelled(requestID: String)
        case permissionDecision(requestID: String, decision: PermissionDecision)
        case claudeTurnDone(isError: Bool, message: String?)
        case claudeFailed(String)
        case sttFailed(String)
        case audioConfigChanged
        /// The three pipeline signals carry the utterance's id since natter#204,
        /// so a presentation can tell its own step's playback from any other
        /// sentence's (`SpeechPipeline.start`'s doc).
        case spokenStart(SpeechID)
        case spokenEnd(SpeechID, cancelled: Bool, type: SpeechType)
        case speechDropped(SpeechID)
        /// What a sentence cost to synthesize or play (natter#191). Recorded,
        /// never acted on.
        case speechTiming(SpeechTiming)
        case appNote(String)
        /// (`server(ServerEnvelope)` was here in PR 6.2, because the fan-out arrived
        /// on a pump's own task and had to be re-serialized through this stream. The
        /// link is synchronous now: an envelope is drained and folded inside the
        /// handling of the event that produced it, so there is nothing to serialize
        /// and nothing to wait for.)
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
    ///
    /// Four of the five are marked CLIENT in `ConversationState`, and PR 6.2 expected
    /// 6.3 to move them. They stay: the reducer RESETS all four at the send and
    /// compares `turnEpoch` to decide whether a delta is still wanted as audio, so a
    /// client-owned copy would be the turn state machine's bookkeeping living in two
    /// places. 6.3's cutover is the source of truth for the VIEW; the turn accounting
    /// moves when the exchange queue does (§D.2), which is what makes `inTurn` a phase
    /// rather than a boolean. The parked-ask count left this type — the client has its
    /// own view of the queue now.
    private var turnFacts: TurnFacts {
        TurnFacts(
            inTurn: server.inTurn,
            sentenceCount: server.turnSentenceCount,
            audioFinishedCount: server.turnAudioFinishedCount,
            endOfSpeechCuePending: server.endOfSpeechCuePending,
            startedAt: server.turnStartedAt)
    }

    // MARK: debug log
    //
    // Every meaningful event and state transition, one compact line each, so
    // intermittent field bugs ("it stopped hearing me") can be diagnosed from
    // a real trace instead of guesses. Rotates at ~2MB on engine start.

    /// Open between commitStart and stopInternal. The prose sink is the old
    /// debug log, byte-identical (LegacyProseSink owns the path's rotation);
    /// a JSONL sink is added when NATTER_EVENT_LOG names a path. ADR 0006.
    private var recorder: FlightRecorder?
    private let startedAt: Date

    private func openDebugLog() {
        // Overridable (NATTER_DEBUG_LOG, resolved in TraceConfig) so a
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
            sinks = Self.resolvedSinks(
                TraceConfig.fromProcessEnvironment(), recordsSpeechTiming: backends.recordsSpeechTiming)
        }
        recorder = FlightRecorder(epoch: startedAt, sinks: sinks)
        record(.engineStart(
            capability: config.capability.rawValue,
            tts: config.ttsEngine.rawValue,
            aecRequested: config.echoCancellation,
            thinkCueScale: VoiceClient.thinkingCueScale))
    }

    /// The sinks `trace` names. The speech-timing history (natter#191) is only
    /// for backends that really speak: a headless run's synthesizer invents
    /// its latency, and those numbers must not reach the averages.
    static func resolvedSinks(_ trace: TraceConfig, recordsSpeechTiming: Bool) -> [any TraceSink] {
        var resolved: [any TraceSink] = []
        if let url = trace.legacyLogURL { resolved.append(LegacyProseSink(url: url)) }
        if let url = trace.jsonlURL { resolved.append(JSONLSink(url: url)) }
        if recordsSpeechTiming, let url = trace.speechTimingURL {
            resolved.append(SpeechTimingSink(url: url))
        }
        return resolved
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
        case .claudeToolUse(let name, _, _, _):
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
            // The id is deliberately not in the line: `play start`/`play end` are
            // golden vocabulary (`DecisionTrace`), and their bytes are unchanged
            // by natter#204.
            log("play start")
        case .spokenEnd(_, let cancelled, let type):
            log("play end \(type.rawValue)\(cancelled ? " (cancelled)" : "")")
        case .speechDropped:
            // Not traced: every barge-in drops the sentences still queued, so a
            // line per drop would be routine noise in every interrupted turn. The
            // one drop that matters — a presentation step's — is recorded by the
            // presentation's own finish event.
            break
        case .speechTiming(let timing):
            record(Self.traceKind(for: timing))
        case .appNote:
            break                      // the handler logs it; don't double-log
        }
    }

    /// `SpeechTiming` spelled as the trace kind (natter#191). NatterTrace sits
    /// below NatterSpeech, so its cases carry the same facts as plain values.
    static func traceKind(for timing: SpeechTiming) -> EventKind {
        switch timing {
        case .synthesized(let s):
            .ttsSynth(sentence: s.sentence, type: s.type.rawValue, voice: s.voice,
                      characters: s.characters, words: s.words,
                      seconds: s.seconds, outcome: s.outcome.rawValue)
        case .played(let p):
            .ttsPlay(sentence: p.sentence, type: p.type.rawValue, audioSeconds: p.audioSeconds,
                     playedSeconds: p.playedSeconds, cancelled: p.cancelled)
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
        clientPhase = .starting
        lastFailure = nil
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
                // `.listening` was written here; `.running` plus the conversation's
                // own `.idle` phase (which the subscribe snapshot has already
                // delivered) composes to exactly that.
                clientPhase = .running
                client.playReadyCue()
            }
        } catch is StartAborted {
            // stop() ran while startPipeline() was suspended; stopInternal()
            // already tore down everything that had been wired up and set the
            // status — nothing more to do here.
        } catch let staged as StagedFailure {
            if running, generation == gen {
                stopInternal()
                clientPhase = .failed(EngineFailure(kind: staged.kind, message: staged.message))
            }
        } catch {
            // Reachable only if a future pipeline step throws without going
            // through `staged(_:_:)` — every stage today is wrapped (see
            // `startPipeline`), so this is a compile-time safety net, not an
            // observed path.
            if running, generation == gen {
                stopInternal()
                clientPhase = .failed(EngineFailure(kind: .other, message: error.localizedDescription))
            }
        }
    }

    /// One pipeline error, tagged with which stage produced it — purely for
    /// `EngineFailure.Kind`. Never changes the message: `message` is the
    /// wrapped error's own `localizedDescription`, exactly what the untagged
    /// catch used to show (plan §3 PR 7.5).
    ///
    /// `StartAborted` passes through untouched: it is not a failure, it is
    /// `stop()` unwinding an in-flight start, and `runStartPipeline`'s
    /// dedicated `catch is StartAborted` must still see it as that type.
    private struct StagedFailure: Error {
        let kind: EngineFailure.Kind
        let underlying: Error
        var message: String { underlying.localizedDescription }
    }

    /// Runs one `startPipeline` stage and tags whatever it throws with `kind`.
    /// Every throwing call in `startPipeline` goes through this — see the
    /// comment on `EngineFailure.Kind` for why each stage maps onto the kind
    /// it does.
    private func staged<T>(_ kind: EngineFailure.Kind, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            if error is StartAborted { throw error }
            throw StagedFailure(kind: kind, underlying: error)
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
    /// FIELD-CAPTURE ORDER IS LOAD-BEARING (review P4/F3), and the reasons are the
    /// same ones with one source moved:
    /// - `status` and `pendingSpeechText` BEFORE stopInternal() — it clears
    ///   `finals`/`volatileText` (pendingSpeech's source), and the teardown puts
    ///   `clientPhase` at `.stopped`, which composes to `.idle`;
    /// - `transcript` AFTER it — the last transcript mutation is teardown's
    ///   `closeTurnAtStop`, and a pre-capture would make settleConversation persist
    ///   an isComplete=false last turn that the still-bound mirror sink then
    ///   contradicts (nondeterministic store content + a spurious updatedAt sidebar
    ///   reorder on every plain Stop).
    ///
    /// The transcript now comes from the CLIENT's view and not the server's, which is
    /// a correction to the plan rather than a shortcut. §B.7 says the server is the
    /// authority on the transcript, and it is — but the array this returns is
    /// compared field-for-field with the one the app's mirror wrote
    /// (`AppModel.settleConversation`: `convo.turns != final.transcript`), and
    /// `ChatTurn` is `Equatable` including its id. Row identity is client-local (it
    /// is not on the wire; see `Projection.rowIDs`), so returning the server's copy
    /// would differ by identity on every row created this session and rewrite the
    /// stored conversation on every single Stop. The session id still comes from the
    /// server, which cannot be stale about its own harness.
    @discardableResult
    public func stop() -> EngineFinalState {
        let preStatus = status
        let prePending = pendingSpeechText
        if running { stopInternal() }
        clientPhase = .stopped
        flushSnapshotIfDirty()
        return EngineFinalState(
            status: preStatus,
            transcript: client.transcript,
            claudeSessionID: server.claudeSessionID,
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
                    clientPhase = .installing(InstallProgress(stage: .starting, message: "Setting up local voices…"))
                    flushSnapshotIfDirty()
                case .step(let line):
                    try checkStillStarting(gen)
                    log("venv: \(line)")
                    clientPhase = .installing(InstallProgress(
                        stage: .step, message: "Setting up local voices — \(Self.abbreviate(line))"))
                    flushSnapshotIfDirty()
                case .finished:
                    try checkStillStarting(gen)
                    log("local voices: ready")
                    appendNotice("Local voices are ready.")
                    clientPhase = .starting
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

    /// The agent-driven display channel (ADR 0018, natter#202), opened from
    /// `startPipeline` before the harness launches. It lives in an `async`
    /// path rather than `init` because the socket handler calls back into
    /// this actor, and an actor's synchronous `init` cannot capture `self`
    /// in an escaping closure while stored properties still need assigning.
    /// `displayChannel == nil` keeps it to one per session: a harness
    /// relaunch within the session (natter#165) reuses it through
    /// `displayMCPConfigPathBox`, which already holds its path.
    ///
    /// Setup failure (no `displayOptions`, the helper missing, a path too
    /// long, a bind error) is traced and swallowed: the harness launches
    /// without the display flags and the session proceeds as if there were
    /// no display channel at all (ADR 0018: "a display failure must never
    /// become a voice failure").
    private func openDisplayChannelIfNeeded() {
        guard displayChannel == nil, let options = config.displayOptions else { return }
        do {
            let channel = try DisplayChannel(
                directory: options.socketDirectory,
                helperExecutablePath: options.helperExecutablePath)
            let socketServer = try channel.startServer(
                handler: Self.showHandler(
                    for: self, workspaceDirectory: config.workspaceDirectory, privateFolders: config.privateFolders),
                presenter: Self.presenter(for: self))
            displayMCPConfigPathBox.set(channel.configFilePath)
            displayChannel = channel
            displaySocketServer = socketServer
        } catch {
            log("display channel: setup failed, continuing without it (\(error))")
        }
    }

    /// The display socket's `show_diff` and `show` handler. Weak, so the socket server
    /// never keeps a stopped session alive.
    ///
    /// Raced against a fixed timeout so a stuck or backed-up event loop can
    /// never wedge the socket connection behind it. The timeout does not undo
    /// a command already being applied: `handleDisplayCommand` is not
    /// cancellation-aware, so a late one may still open the window after the
    /// agent was told it timed out.
    ///
    /// natter#205: a `show_file` is checked against the conversation's read
    /// rules first, here, off the actor (it touches the file system), so a
    /// refused path is the agent's tool error and never reaches
    /// `SessionServer` (`checkedForDisplay`).
    private nonisolated static func showHandler(
        for session: VoiceSession, workspaceDirectory: String?, privateFolders: [String]
    ) -> DisplaySocketServer.Handler {
        { [weak session] received, panel in
            guard let session else {
                return .failure(.failed("display unavailable: session ended"))
            }
            let command: DisplayCommand
            switch checkedForDisplay(command: received, workspaceDirectory: workspaceDirectory,
                                     privateFolders: privateFolders) {
            case .failure(let error): return .failure(error)
            case .success(let checked): command = checked
            }
            return await withTaskGroup(of: Result<PanelID, DisplayError>.self) { group in
                group.addTask { await session.handleDisplayCommand(command, panel: panel) }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    return .failure(.failed("display unavailable: timed out"))
                }
                let result = await group.next() ?? .failure(.failed("display unavailable: timed out"))
                group.cancelAll()
                return result
            }
        }
    }

    /// INV-DISPLAY-read-never-wider-than-agent: see docs/invariants/INV-DISPLAY-read-never-wider-than-agent.md.
    /// A `show_file` natter may read, with its path made relative to the
    /// resolved workspace (what the wire carries, ADR 0019 item 8), or the
    /// refusal the agent gets — `ReadScope.refusalMessage`, the same for a
    /// missing file as for a forbidden one. Every other command passes
    /// through unchanged.
    nonisolated static func checkedForDisplay(
        command: DisplayCommand, workspaceDirectory: String?, privateFolders: [String]
    ) -> Result<DisplayCommand, DisplayError> {
        guard case .showFile(let path, let lines) = command else { return .success(command) }
        switch ReadScope.resolve(path, workspaceDirectory: workspaceDirectory, privateFolders: privateFolders) {
        case .failure(let refused): return .failure(.failed(refused.message))
        case .success(let file): return .success(.showFile(path: file.relativePath, lines: lines))
        }
    }

    /// The display socket's `present` handler (natter#204). No 3 s race, unlike
    /// `showHandler`: a presentation is answered when its narration ends. What
    /// bounds it is its own wall-clock cap (`PresentationLimits.wallClockCap`,
    /// applied on the tick) and `stopInternal`, which answers a call still
    /// waiting.
    private nonisolated static func presenter(for session: VoiceSession) -> DisplaySocketServer.Presenter {
        { [weak session] script in
            guard let session else {
                return .failure(.failed("display unavailable: session ended"))
            }
            return await session.present(script)
        }
    }

    private func startPipeline(generation gen: Int) async throws {
        // Before anything else: a first install is a multi-minute download,
        // and holding an open mic and a warmed analyzer through it would be
        // pure waste.
        if backends.provisionsLocalVoices {
            try await staged(.venv) { try await ensureLocalVoicesInstalled(gen) }
        }
        try await staged(.audio) { try await backends.microphoneAuthorization() }
        try checkStillStarting(gen)

        // Built prepared — model download, analyzer, format negotiation — by
        // the factory (SpeechAnalyzerSource for the live pair), so this one
        // re-check covers what used to be three around the same awaits.
        let speechSource = try await staged(.stt) { try await backends.speechSource(config) }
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
            onSpokenStart: { id in eventBuilder.yield(.spokenStart(id)) },
            onSpokenEnd: { id, cancelled, type in
                eventBuilder.yield(.spokenEnd(id, cancelled: cancelled, type: type))
            },
            onSpeechDropped: { id in eventBuilder.yield(.speechDropped(id)) },
            onSpeechTiming: { eventBuilder.yield(.speechTiming($0)) })
        apply(try await staged(.audio) { try client.attach(audio: try backends.audio(), speech: speechSource, hooks: hooks) })

        try await staged(.audio) { try client.startAudio() }
        try await staged(.stt) { try await speechSource.start() }
        // If stop() ran during the await above it already removed the tap,
        // stopped the audio engine, and finished the streams — abort before
        // spawning the claude/TTS subprocesses.
        try checkStillStarting(gen)

        openDisplayChannelIfNeeded()

        // The server owns the agent session since PR 6.1; this is still the same
        // `backends.harness(config)` call, made through the factory it was handed
        // in `init`, in the same position — with the resume id the server picks at
        // launch time rather than the one `config` was built with (natter#165).
        let harnessEvents = try await staged(.workspaceUnreadable) { try server.launchHarness() }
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
        let synthesizer = try await staged(.tts) { try backends.synthesizer(config) }

        // Subscribe the in-process client to the conversation. Delivery is the
        // synchronous hand-off ADR 0003 describes — the server encodes, decodes and
        // queues the envelope inside its own call, and this actor drains the queue
        // before it applies that event's effects — so the client's view is never
        // behind the conversation it is showing. The closure captures the link (a
        // `Sendable` object with its own lock) and never this actor.
        //
        // The cursor is nil, so the first thing delivered is a `snapshot`: the
        // restored transcript, which the client is already seeded with, coming back
        // with the ids it gave those rows (see `Projection.rowIDs`).
        let link = self.link
        subscription = server.subscribe(
            Subscribe(conversationID: server.primaryConversationID, cursor: nil),
            from: clientID, now: clock.now,
            deliver: { envelope in try? link.deliverToClient(envelope) })
        drainLink()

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
                case .toolUse(let name, let raw, let structured, let fileEdit):
                    eventBuilder.yield(.claudeToolUse(
                        name: name, rawArgument: raw, rawArgumentIsStructured: structured,
                        fileEdit: fileEdit))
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

    // INV-G3: see docs/invariants/INV-G3-stop-await-free.md
    private func stopInternal() {
        // A stall whose ticks never resumed before stop would otherwise leave
        // no trace (the watchdog logs on the NEXT tick, which never came).
        apply(client.stallLineAtStop())
        // A presentation still running ends with the session, and its `present`
        // call is answered here — synchronously (G3), and before the recorder
        // closes below, so the finish is in the trace (natter#181's lesson).
        endPresentation(.sessionEnded)
        record(.engineStop)
        tickHandle?.cancel()
        tickHandle = nil
        if let activityToken {
            ProcessInfo.processInfo.endActivity(activityToken)
            self.activityToken = nil
        }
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
        pendingAgentNote = nil
        // Display channel teardown (ADR 0018, natter#202 phase B): stop
        // accepting new socket connections (unlinks the socket file, see
        // `DisplaySocketServer.stop`'s cancel handler) and delete the
        // `--mcp-config` file — same lifetime as the harness it was launched
        // alongside. `stop()` covers every path that ends this session:
        // explicit stop, teardown, and a config-change relaunch, which
        // replaces this whole actor with a fresh one (`AppModel`) rather
        // than reusing it, so a relaunch's fresh `VoiceSession` mints a
        // fresh token as a side effect of existing at all.
        displaySocketServer?.stop()
        displaySocketServer = nil
        displayChannel?.teardown()
        displayChannel = nil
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
        // The last transcript mutation, and the subscribers are told (`closeTurnAtStop`
        // rather than `markAssistantTurnComplete()` + `endTurn()` since PR 6.3): the
        // row it completes is one the app keeps, and `stop()` returns the client's copy.
        server.closeTurnAtStop(now: clock.now)
        // Pending asks were refused above, so this only drops the echo window
        // and the narration bookkeeping; `alwaysAllowed` deliberately survives
        // (it is the user's standing intent, and was never cleared here either).
        server.resetApprovals()
        // Every client DEVICE field back to its starting value, in the order this list
        // had them (`VoiceClient.reset`), including `speaking` and the mic gate. Its
        // view of the conversation is deliberately left standing — see that method.
        client.reset()
        server.clearInterruptAcks()
        // Detach from the fan-out before the view is read: a subscription left
        // attached would deliver this session's tail into the next one's view, and a
        // restart would add a second subscriber.
        if let subscription {
            server.unsubscribe(subscription)
            self.subscription = nil
        }
        // Everything the teardown just said, into the client's view, so the transcript
        // `stop()` returns is the settled one.
        drainLink()
        // Closed last, not beside the tick: the teardown's own lines (the
        // `perm deny-all (engine stop)` above) went into a closed recorder and were
        // lost until natter#181 (2026-09-26, `StopRefusesParkedAskTests`). Before
        // the waiters below, so whoever a stop wakes reads a finished trace.
        recorder?.close()
        recorder = nil
        // Belt and braces for the presentation ended above: whatever else, a
        // stopped session never leaves a `present` call waiting.
        resumePresentationWaiter(.failure(.failed("display unavailable: session ended")))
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
        // Anything the server said that has not reached the client's view yet. Every
        // server call below drains too, so this is the catch-all (a lease claim, a
        // notice, teardown) rather than the usual path — and it is what makes "the
        // frame reflects every envelope the event produced" true on every return path.
        drainLink()
        // The client's two dirty signals: its device facts and its view of the
        // conversation. Both are monotone counters compared here, as the transcript
        // revision was, so a forgotten bump cannot silently stall the UI.
        if client.viewVersion != lastPublishedViewVersion { publisher.markDirty() }
        if client.projectionVersion != lastPublishedProjectionVersion { publisher.markDirty() }
        guard publisher.isDirty else { return }
        lastPublishedViewVersion = client.viewVersion
        lastPublishedProjectionVersion = client.projectionVersion
        publisher.flushIfDirty { seq in self.makeSnapshot(seq: seq) }
        checkProjection()
    }

    /// Hands the client everything the server has said since the last drain, in
    /// order. Synchronous by construction (ADR 0003) — this is the in-process hop.
    private func drainLink() {
        for envelope in link.takeToClient() { client.receive(envelope) }
    }

    /// DEBUG only, and report-only: does the wire describe the conversation the
    /// SERVER holds?
    ///
    /// PR 6.2 ran this the other way round — the wire-derived projection beside the
    /// legacy state, to earn the cutover — and gated it on the projection having
    /// caught up, because it never had. It is strict now: the link is synchronous, so
    /// the two are always compared at the same `Seq`. It stays after the cutover
    /// because the server's `TranscriptLog` stays: it is the authoritative
    /// server-side copy, and this is the only thing that asserts on a real session
    /// that the wire renders it faithfully. Each distinct divergence is logged once.
    private func checkProjection() {
        #if DEBUG
        if let line = client.projectionDivergence(
            transcript: server.transcript.turns, pendingApprovals: pendingApprovals) {
            log(line)
        }
        #endif
    }

    /// One frame, every field of it the client's (§B.7, and this is the cutover).
    /// `transcript`, both revisions, `pendingApprovals`, `claudeSessionID` and
    /// `activeModel` are reduced from the wire (`ClientProjection`); `partialText`,
    /// `micOpen`, `bargeIn` and the pending speech are device facts that §1.3 keeps
    /// off the wire; `status` composes the conversation's phase with the audio ones.
    /// The server's `TranscriptLog` is still the authority on the SERVER side — what
    /// is gone is its second life as the view's source.
    private func makeSnapshot(seq: UInt64) -> ClientViewState {
        ClientViewState(
            status: status,
            transcript: client.transcript,
            transcriptRevision: client.transcriptRevision,
            structureRevision: client.structureRevision,
            partialText: client.partialText,
            micOpen: client.micOpen,
            bargeIn: client.bargeInMode,
            claudeSessionID: client.claudeSessionID,
            activeModel: client.activeModel,
            pendingApprovals: client.pendingApprovals,
            pendingSpeechText: pendingSpeechText,
            fileEdits: client.fileEdits,
            fileEditRevision: client.fileEditRevision,
            displayRequest: client.displayRequest,
            displayRequestRevision: client.displayRequestRevision,
            speakingChunk: client.speakingChunk,
            seq: seq,
            emittedAt: clock.now
        )
    }

    // MARK: event handling

    // INV-G2: see docs/invariants/INV-G2-handle-await-free.md
    private func handle(_ event: Event) {
        // Emit at most one coalesced UI snapshot per event, on EVERY return
        // path — the switch below has ~18 early returns and a post-switch
        // emit would be skipped by all of them. (H8) A presentation is
        // re-checked on the same every-path basis (natter#204): whichever
        // event settled the last pending approval releases a held step, and
        // the tick applies the wall-clock cap.
        defer {
            recheckPresentation()
            flushSnapshotIfDirty()
        }
        logEvent(event)
        switch event {
        case .transcript(let text, let isFinal):
            // The whole interception — our own announcement, a spoken answer, the
            // backchannel guard, the gated tail, the barge-in gates, the accumulation
            // — is `VoiceClient.transcript` since PR 6.3. It is the client's because
            // the client owns the utterance and now holds its own view of the parked
            // asks; the server is still what decides whether a spoken answer is
            // allowed (ADR 0010 §3, and `.approvalAnswer` in `apply`).
            apply(client.transcript(text: text, isFinal: isFinal, facts: turnFacts))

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
            apply(client.typed(text, facts: turnFacts))

        // Everything the agent says is one `ConversationEvent.harness` since PR
        // 5.3: the reducer owns the turn state machine, the transcript and the
        // approval queue, and returns what this actor must do (see
        // `apply(_ effects: [ConversationEffect])`). The engine's own `Event`
        // cases stay as they are — `logEvent` renders each one's trace line, and
        // those lines are the probes' API.
        case .claudeBlockDone:
            conversationEvent(.harness(.blockDone, speech: speechFacts))

        case .claudeToolUse(let name, let raw, let structured, let fileEdit):
            conversationEvent(.harness(
                .toolUse(
                    name: name, rawArgument: raw, rawArgumentIsStructured: structured,
                    fileEdit: fileEdit),
                speech: speechFacts))

        case .permissionAsk(let ask):
            conversationEvent(.harness(.permissionAsk(ask), speech: speechFacts))

        case .permissionCancelled(let requestID):
            conversationEvent(.harness(.permissionCancelled(requestID: requestID),
                                       speech: speechFacts))

        case .permissionDecision(let requestID, let decision):
            // The card's buttons, or the CLI's y/a/n keys: §D.4's `touch`, there being
            // no separate case for a keypress that is not an utterance. A stale id is
            // simply not found by `decide` — never an error.
            answerApproval(requestID: requestID, decision: decision, via: .touch)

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
            failAndStop("transcriber error: \(message)", kind: .stt)

        case .audioConfigChanged:
            guard running else { return }
            apply(client.handleAudioConfigChange())

        case .spokenStart(let id):
            // `speaking`, cutting a working cue that is still sounding under the
            // reply's opening words, and the barge-in-off mute are all the client's
            // (`VoiceClient.spokenStart`, PR 6.2).
            apply(client.spokenStart(id: id))
            // A presentation step's display action fires here, at its own start
            // (ADR 0018 decision 6), and the next step is enqueued.
            feedPresentation(.stepStarted(id))

        case .spokenEnd(let id, let cancelled, let type):
            // An approval announcement is the ONE utterance the user is meant to
            // answer the instant it stops, so it does not get the mute tail. The
            // tail keeps the mic off a REPLY: `speaking` flaps per sentence, and
            // unmuting in every inter-sentence gap would let exactly the echo the
            // mute exists to prevent back in. While its ask is parked the
            // announcement is the last thing queued, so there is no next sentence
            // to protect: a parked ask ends the turn's reply speech, and since
            // natter#204 (2026-09-28) a presentation holds its next step until no
            // ask is pending (the INV-PRESENT-no-step-enqueued-during-approval
            // card) — the one step that can still play after the ask landed was
            // queued BEFORE the announcement, not behind it. Once the ask is
            // settled a resumed step may queue behind a still-playing
            // announcement, but then no answer is expected (the client reads the
            // parked asks at this end), so the tail applies as after any reply,
            // and so do the hold-cue lead-in and the echo cooldown below it.
            // Without the skip, 0.4s of tail plus up to a tick of granularity
            // swallowed the whole of an immediate "yes". Not quietly, either: the
            // tap feeds the recognizer SILENCE while gated, so the answer did not
            // arrive faint, it never existed. Same reasoning and the same line as
            // interruptPlayback() — the user is talking NOW, not 0.4s from now.
            // Whether an ask is parked was the server's fact handed in here until
            // PR 6.3; the client reads its own view of the queue now, so the whole
            // decision is one step on the client.
            apply(client.spokenEnd(id: id, cancelled: cancelled, type: type, facts: turnFacts))
            // A cancelled sentence was not heard — crediting it disabled
            // legitimate continuations (audited).
            if !cancelled {
                server.noteReplyAudioFinished()
                cueIfSpeechFinished()
            }
            // The last step's end completes a presentation; a cancelled one stops it.
            feedPresentation(.stepEnded(id, cancelled: cancelled))

        case .speechDropped(let id):
            // A reply sentence that never plays leaves the read-along highlight's
            // queue (natter#135).
            client.speechDropped(id: id, facts: turnFacts)
            // A step the pipeline let go stops the presentation rather than
            // leaving its `present` call waiting for a start that never comes.
            feedPresentation(.stepDropped(id))

        case .speechTiming:
            break                      // data for the trace only; logEvent records it

        case .appNote(let line):
            log("app  \(line)")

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
    // orchestration that needs BOTH halves — which is the whole of what a host
    // does, and the reason this type is in the composition layer (ADR 0012).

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
        // ADR 0018 decision 7: a barge-in stops a presentation. Ended BEFORE the
        // interrupt goes out (the reducer's `.stopSpeaking`, deny-all,
        // `.harnessInterrupt`), so the `present` call is answered first. The CLI
        // discards that answer when the interrupt lands (verified 2026-09-28, CLI
        // 2.1.274), so it reaches the trace, not the agent; this is belt and
        // braces for the stop the interrupt already causes.
        endPresentation(.bargeIn)
        send(.interrupt(Interrupt(
            conversationID: server.primaryConversationID, reason: .bargeIn(cause: cause))))
        client.forgetLastSent()
    }

    /// The user resumed talking right after an eager send, before the reply got
    /// anywhere — they weren't done. `VoiceClient.isContinuation` is the whole of
    /// the judgement; the turn facts it needs are the server's for now.
    private func isContinuation() -> Bool { client.isContinuation(facts: turnFacts) }

    /// The one client→server event that is still a direct call rather than a
    /// `ClientMessage`, and the reason is the trace: the `CONTINUE` line carries the
    /// number of finalized segments being reclaimed, which is the client's
    /// (`restorableSegmentCount`), and §B.3's `interrupt(.continuation(reclaim:))`
    /// carries neither it nor the cause. Putting them on the wire means changing a
    /// pinned protocol fixture, which is the one thing the pivot may not do in the
    /// same commit as the cutover. `SessionServer.execute` refuses a wire
    /// continuation explicitly, so the gap is stated in code rather than implied.
    private func continueUtterance(cause: String) {
        // Same as `bargeIn`: the presentation ends before the interrupt goes out.
        endPresentation(.continuation)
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
    private func sendUtterance(
        _ utterance: String, segments: [String], source: Utterance.Source
    ) {
        client.noteSent(utterance: utterance, segments: segments)
        // The exchange id is the client's (plan §1.3): one per send, naming the
        // input→output pair every wire message about this turn carries.
        send(.utterance(Utterance(
            conversationID: server.primaryConversationID,
            exchangeID: ExchangeID(),
            text: utterance,
            source: source,
            capturedAt: clock.now)))
    }

    /// Queues one utterance for synthesis. `turnSentenceCount` is incremented
    /// exactly here — the single place — so the end-of-speech cue's accounting
    /// cannot drift from what was actually queued, the approval announcement
    /// included.
    private func speak(
        _ text: String, as type: SpeechType, epoch queuedEpoch: Int, id: SpeechID = SpeechID()
    ) {
        apply(client.speak(text, as: type, epoch: queuedEpoch, id: id))
        server.noteSentenceQueued()
    }

    /// Every transcript line this host appends — the approval queue's `.notice`
    /// effects and the local-voice install progress — goes through one method that
    /// appends AND tells the subscribers, because since PR 6.3 the client's copy is
    /// the one the app shows and a row appended only to the server's would be a row
    /// nobody sees. See `SessionServer.postNotice` for the ordering rule it enforces.
    private func appendNotice(_ text: String) {
        server.postNotice(text, now: clock.now)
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
            case .send(let utterance, let segments, let source):
                sendUtterance(utterance, segments: segments, source: source)
            case .bargeIn(let cause):
                bargeIn(cause: cause)
            case .continuation(let cause):
                continueUtterance(cause: cause)
            case .approvalAnswer(let requestID, let decision, let via):
                answerApproval(requestID: requestID, decision: decision, via: via)
            case .fail(let message):
                // The only producer is `VoiceClient`'s audio-restart failure
                // (`ClientEffect.fail`'s one call site).
                failAndStop(message, kind: .audio)
            case .finishOpeningMic:
                apply(client.finishOpeningMic())
            case .accumulate(let text, let isFinal):
                // The turn facts are re-read HERE and not captured when the step
                // began: an interrupt earlier in this list has just changed `inTurn`,
                // and the preview the accumulation computes depends on it. See
                // `ClientEffect.accumulate`.
                client.accumulate(text: text, isFinal: isFinal, facts: turnFacts)
            case .appendTyped(let text):
                apply(client.appendTyped(text))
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
    private func conversationEvent(_ event: SessionServer.HostEvent) {
        let effects = server.handle(event, now: clock.now)
        // The envelopes that event produced, into the client's view, BEFORE its
        // effects are carried out — which is the order the legacy state had (the
        // reducer had already mutated it when `handle` returned) and what the cue and
        // mute decisions in those effects read.
        drainLink()
        apply(effects)
    }

    /// One `ClientMessage` to the server, through the codec, synchronously.
    ///
    /// This is the other half of the hop: the client half of a turn now SENDS
    /// (§B.3's `utterance`, `interrupt(.bargeIn)`, `approvalDecision`) instead of
    /// calling the reducer, so `SessionServer.receive`'s idempotency and — for a
    /// spoken answer — its lease check are on the live path for every one of them.
    /// Still no `await`: the link queues, `receive` is synchronous, and the effects
    /// come back in the position the trace depends on (hazard G2).
    private func send(_ body: ClientMessage) {
        let envelope = ClientEnvelope(clientID: clientID, sentAt: clock.now, body: body)
        do {
            try link.deliverToServer(envelope)
        } catch {
            // A type that cannot cross the codec is a bug in the protocol, and the
            // in-process link is where it must surface (ADR 0003) — loudly, in the
            // trace, rather than as a silently dropped turn.
            log("link encode FAILED: \(error.localizedDescription)")
            return
        }
        for inbound in link.takeToServer() {
            let reception = server.receive(inbound, speech: speechFacts, now: clock.now)
            drainLink()
            apply(reception.effects)
        }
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
                // The note goes on the harness wire only: the reducer has
                // already made the transcript row, `exchangeAccepted` and the
                // SEND line from `utterance` alone.
                server.harnessSend(utterance, notes: takeAgentNotes())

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
                // A presentation belongs to the turn that called it.
                endPresentation(.turnEnded)
                // lastSentUtterance deliberately survives turn completion: the
                // reply audio may still be synthesizing/queued, and speech that
                // resumes before any of it is heard reclaims the utterance as a
                // continuation (isContinuation gates on turnAudioFinishedCount).
                client.noteTurnEnded()
                cueIfSpeechFinished()

            case .status:
                // Unreachable since PR 6.3, like `.emit` since 6.1: `SessionServer`
                // takes these out of the list, because §B.7 has the CLIENT composing
                // `ChatStatus` from `stateCore.phase` plus its own audio facts and two
                // producers of one displayed value is what that split removes. The
                // case stays because the enum does — the reducer's transition table
                // and its golden describe the conversation's own phase, and an
                // exhaustive switch is how a new effect gets noticed.
                break

            case .log(let line):
                log(line)

            case .fail(let message):
                // The only producer is the reducer's `.died` handling
                // ("claude process died: …", `ConversationEffect.fail`'s one
                // call site).
                failAndStop(message, kind: .harnessDied)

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
                server.harnessRespond(response)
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
                server.markReplyStarted(now: clock.now)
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
        // ApprovalNarrator is an actor, so the child task can hold it directly
        // instead of hopping back through the engine for it. The bounded wait is
        // `NatterApprovals.NarrationRace` since PR 6.3 (plan §1.1 puts the 0.8 s
        // deadline in that module); what stays here is owning the `Task` and
        // re-entering this actor with its result, which is the one async step in the
        // whole design.
        let narrator = self.narrator
        narration = Task { [weak self] in
            let object = await NarrationRace.phrase(for: ask, with: narrator)
            await self?.speakAnnouncement(for: ask.requestID, object: object)
        }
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

    /// Answers one ask, from whichever channel answered it: a spoken yes the client
    /// classified, a typed one, or the card's buttons.
    ///
    /// It goes over the link as `ClientMessage.approvalDecision`, so ADR 0010 §3's
    /// rule is enforced on the live path rather than merely implemented: the server
    /// accepts `via: .voice` only from the client holding the audio lease and never
    /// one captured while our own voice was playing, refuses every `DecisionVia` no
    /// person can give, and `DecisionInput` — the only thing `ApprovalQueue.decide`
    /// accepts — is constructed on the far side of that check (natter#81).
    ///
    /// In process both conditions normally hold: this client claims the lease at
    /// start, and the client's own classification already refuses a "yes" heard under
    /// the announcement. What a refusal does is log `perm voice rejected …` and ack;
    /// nothing renders the ack yet, which is the one thing still owed here (the
    /// client's own view of the ask exists now, so a `Notice` has somewhere to go —
    /// 7.5 gives it a typed payload and a view).
    private func answerApproval(
        requestID: String, decision: PermissionDecision, via: DecisionVia
    ) {
        send(.approvalDecision(ApprovalDecision(
            conversationID: server.primaryConversationID,
            approvalID: ApprovalID(rawValue: requestID),
            decision: decision,
            via: via,
            heardAt: via == .voice ? clock.now : nil,
            capturedWhileSpeaking: via == .voice && client.isSpeaking)))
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
        apply(server.denyAllApprovals(
            reason: reason, message: message, note: note, now: clock.now))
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
        client.rearmApprovalHold()
    }

    private func failAndStop(_ message: String, kind: EngineFailure.Kind) {
        client.playFailureCue()
        stopInternal()
        clientPhase = .failed(EngineFailure(kind: kind, message: message))
    }

    // MARK: - presentations (ADR 0018 decisions 6–7, natter#204)

    /// One `present` call, from the display socket's presenter. Returns when the
    /// narration ends — completed or stopped — with the sentence the agent gets
    /// back. A refusal ("already presenting", a script over a limit, a session
    /// that is not running) is a failure, which the helper turns into an
    /// `isError` result.
    ///
    /// `internal` so tests can drive it without a socket. The one suspension is
    /// the continuation itself: its body runs synchronously on this actor, so
    /// nothing can slip between the `running` check and the start.
    func present(_ script: PresentationScript) async -> Result<String, DisplayError> {
        guard running else { return .failure(.failed("display unavailable: session ended")) }
        return await withCheckedContinuation { continuation in
            beginPresentation(script, answering: continuation)
        }
    }

    private func beginPresentation(
        _ script: PresentationScript,
        answering continuation: CheckedContinuation<Result<String, DisplayError>, Never>
    ) {
        // Refused here, before the waiter is stored: a second call must never
        // replace the first one's waiter, which would leave the first hanging.
        guard !presentation.isActive, presentationWaiter == nil else {
            continuation.resume(returning: .failure(.failed("already presenting")))
            return
        }
        presentationWaiter = continuation
        feedPresentation(.start(script))
        // Called from the socket's task, not from `handle`, so nothing else
        // would publish what the start changed until the next event.
        flushSnapshotIfDirty()
    }

    /// What the scheduler is told about the world, read fresh for every input.
    /// `approvalsPending` is the server's queue — the one the approval
    /// announcement comes from — reduced to the one Bool NatterDisplay may see.
    private var presentationFacts: PresentationFacts {
        PresentationFacts(
            approvalsPending: !server.pendingApprovals.isEmpty,
            inTurn: server.inTurn,
            turnEpoch: server.turnEpoch,
            speechEpoch: client.speechEpoch,
            now: clock.now)
    }

    /// Hands one input to the scheduler and carries out what comes back. A
    /// no-op without a presentation, except `.start`, so the pipeline signals
    /// of every ordinary sentence cost one Bool check.
    private func feedPresentation(_ input: PresentationInput) {
        switch input {
        case .start: break
        default: guard presentation.isActive else { return }
        }
        apply(presentation.handle(input, facts: presentationFacts))
    }

    /// The host's end conditions: barge-in, continuation, the turn ending, the
    /// session ending.
    private func endPresentation(_ reason: PresentationStopReason) {
        feedPresentation(.ended(reason))
    }

    /// After every handled event: releases a held step once nothing is pending,
    /// and applies the wall-clock cap.
    private func recheckPresentation() {
        feedPresentation(.recheck)
    }

    /// Carries out one `PresentationEffect` list, in order. Synchronous
    /// throughout, like the other appliers: its callers are inside `handle`,
    /// `stopInternal` or `beginPresentation`, none of which may await (G2/G3).
    private func apply(_ effects: [PresentationEffect]) {
        for effect in effects {
            switch effect {
            case .began(let count):
                record(.presentStart(steps: count))
            case .enqueue(_, let text, let id):
                // A reply utterance, whole, under the turn's epoch like reply
                // text: a barge-in's epoch bump drops it in the pipeline
                // (INV-EPOCH-double-check), and it counts toward the
                // end-of-speech cue like any reply sentence. The scheduler has
                // already checked this epoch is the one it started under.
                speak(text, as: .reply, epoch: server.turnEpoch, id: id)
            case .stepStarted(let step, let count, let display):
                var file: String?
                var lines: String?
                if case .showDiff(let path, let range)? = display {
                    file = path
                    lines = range?.description
                }
                record(.presentStep(step: step, of: count, file: file, lines: lines))
                // One command per step, file and range together:
                // `displayRequest` is latest-only on the client.
                if let display { _ = server.showDisplay(display, now: clock.now) }
            case .paused(let beforeStep, let count):
                record(.presentPause(beforeStep: beforeStep, of: count))
            case .resumed(let step, let count):
                record(.presentResume(step: step, of: count))
            case .finish(let result):
                record(.presentFinish(completed: result.completed, result: result.text))
                // natter#211: the CLI discards the result after a barge-in, so
                // a cut-off presentation is told on the user's next turn.
                if let note = AgentNote(after: result) { pendingAgentNote = note }
                resumePresentationWaiter(.success(result.text))
            case .refused(let message):
                resumePresentationWaiter(.failure(.failed(message)))
            }
        }
    }

    /// The pending note, as the next user turn's notes, and gone once taken.
    /// Only `.harnessSend` calls this, so an approval answer or an interrupt
    /// never consumes it.
    private func takeAgentNotes() -> [String] {
        guard let note = pendingAgentNote else { return [] }
        pendingAgentNote = nil
        let position = note.traceEvent
        record(.presentNote(step: position.step, of: position.of, stepStarted: position.stepStarted))
        return [note.text]
    }

    /// The only place `presentationWaiter` is resumed, and it takes the waiter
    /// first, so no path can resume it twice.
    private func resumePresentationWaiter(_ result: Result<String, DisplayError>) {
        guard let waiter = presentationWaiter else { return }
        presentationWaiter = nil
        waiter.resume(returning: result)
    }

    // MARK: - lease seam (PR 6.3, `internal` on purpose)

    /// Hands the audio lease to a DIFFERENT client, before this engine claims it.
    ///
    /// The only way to exercise ADR 0010 §3's spoken-answer rule through the real
    /// path: in process this client claims the lease at start and therefore always
    /// holds it, so the refusal has no way to happen unless something else is holding
    /// the role. `LeaseTable` refuses a claim on a live role without `takeover`, so
    /// calling this before `start()` leaves this engine's own claim refused and its
    /// spoken answers rejected — which is what a phone in the next room answering out
    /// loud would do. `internal`, like `drain()`, and for the same reason: product
    /// code has no business giving the microphone away to nobody.
    func leaseAudioToAnotherClient(named name: String = "another device") {
        server.claim(
            LeaseClaim(role: .audio, ttl: 3600), from: ClientID(), name: name, now: clock.now)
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

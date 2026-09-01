import AVFoundation
import Foundation
import Speech

// MARK: - public contract types (see docs/ChatEngineAPI.md)

public struct ChatConfig: Sendable {
    public var ttsEngine: String = "kokoro"      // "kokoro" | "qwen" | "apple"
    public var ttsVoice: String? = nil            // engine-specific voice name
    public var localeID: String? = nil            // STT locale, nil = current
    public var micMode: MicMode = .open           // open mic / push-to-talk / toggle
    public var pauseSeconds: Double = 1.4         // silence that ends an utterance
    /// Extra quiet, AFTER the endpoint has already fired, before the
    /// utterance actually leaves for claude. Endpoint detection is unchanged;
    /// this delays only the handoff, so a mid-thought pause resumes into the
    /// same message instead of putting a draft, an interrupt marker and a
    /// re-send into a session that cannot be edited afterwards.
    /// `0` restores the eager send exactly.
    public var sendSettleSeconds: Double = 0.8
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

/// Who decides when the user's turn ends.
public enum MicMode: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Always listening; silence endpointing decides when to send.
    case open = "open"
    /// Mic is live only while held (micPress…micRelease); release sends.
    /// Nothing is heard un-pressed — no false barge-ins, no endpoint guessing.
    case pushToTalk = "ptt"
    /// A press arms the mic, the next press closes it and sends. Same
    /// semantics as an AirPods stem press (which cannot report "held").
    case toggle = "toggle"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .open: return "Open mic"
        case .pushToTalk: return "Push to talk"
        case .toggle: return "Toggle"
        }
    }

    /// The user gates the mic themselves: it starts shut and nothing is heard
    /// until they open it. The distinction almost every call site wants.
    public var isGated: Bool { self != .open }

    /// Held to talk, released to send — the only mode with a key-UP gesture,
    /// and so the only one where a release means "send".
    public var isHoldToTalk: Bool { self == .pushToTalk }

    /// Does silence endpointing decide the send right now?
    ///
    /// Toggle means "control when it listens", not "hold the turn open
    /// forever": once unmuted it endpoints exactly like open mic (field
    /// report — they expected the end of talk to be recognized).
    /// Push-to-talk keeps the user in charge of the boundary.
    public func endpoints(micArmed: Bool) -> Bool {
        switch self {
        case .open: return true
        case .toggle: return micArmed
        case .pushToTalk: return false
        }
    }
}

/// Whether the MICROPHONE may end the assistant's turn.
///
/// One ordered scale rather than two booleans: the fast energy path only ever
/// meant anything while barge-in was allowed at all, so it was a sub-switch of
/// a switch. Explicit gestures — the Interrupt control, typing, the talk key /
/// stem — cut in at EVERY level; this governs only what the mic is allowed to
/// do on its own.
public enum BargeInMode: String, Sendable, Codable, CaseIterable, Identifiable {
    /// ~350ms of mic energy above the noise floor interrupts, with recognized
    /// text as the backstop. The default.
    case full = "full"
    /// Transcript only. Room noise at the right level can no longer cut in;
    /// recognized words still do, ~1.5s later (recognition lags the audio).
    case speechOnly = "speech"
    /// Nothing the mic hears interrupts, and the mic is paused outright while
    /// reply audio plays — so the assistant's own voice never reaches the
    /// recognizer either. The manual escape hatch for a noisy room.
    case off = "off"

    public var id: String { rawValue }

    /// May recognized speech interrupt — or reclaim, via continuation repair —
    /// an in-flight reply?
    public var allowsSpeechInterrupt: Bool { self != .off }

    /// May sustained mic energy interrupt, without waiting for text?
    public var allowsEnergyInterrupt: Bool { self == .full }

    /// Is the mic gate held shut while reply audio plays?
    public var pausesMicWhileSpeaking: Bool { self == .off }

    public var displayName: String {
        switch self {
        case .full: return "On"
        case .speechOnly: return "Speech only"
        case .off: return "Off"
        }
    }
}

/// How much the conversation's claude session may do. Enforcement happens in
/// Claude Code's own permission engine via the launch arguments — never by
/// trusting the model.
public enum CapabilityLevel: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Anything needing permission (edits, shell, web) is auto-denied;
    /// read-only tools work inside the workspace only. (claude -p default)
    case readOnly = "read-only"
    /// File edits inside the workspace are auto-approved; shell still denied.
    case editWorkspace = "edit"
    /// Edits plus shell commands, sandboxed at the OS level where supported.
    case fullAgent = "full"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .readOnly: return "Read-only"
        case .editWorkspace: return "Edit workspace"
        case .fullAgent: return "Full agent"
        }
    }
}

public enum ChatStatus: Sendable, Equatable {
    case idle          // engine not started or stopped
    case starting      // permissions, model warmup, claude launch
    case installing(String)  // one-time local-voice setup, with its progress
    case listening     // waiting for / accumulating user speech
    case thinking      // utterance sent, reply not yet audible
    case speaking      // reply audio playing
    case failed(String)
}

public struct ChatTurn: Identifiable, Sendable, Equatable, Codable {
    public enum Role: String, Sendable, Codable { case user, assistant, notice }
    public let id: UUID
    public let role: Role
    public var text: String       // assistant turns grow as deltas stream in
    public var isComplete: Bool
    public init(id: UUID, role: Role, text: String, isComplete: Bool) {
        self.id = id
        self.role = role
        self.text = text
        self.isComplete = isComplete
    }
}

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
    private var transcriptLog: TranscriptLog
    private var partialText: String = "" { didSet { uiDirty = true } }
    /// Whether the mic is currently live. Always true in `.open` mode; in
    /// push-to-talk / toggle it tracks press state (drives the talk button).
    private var micOpen = true { didSet { uiDirty = true } }
    /// The claude session id backing this conversation — set once the
    /// session's init event arrives (same id when resuming). Reaches the app
    /// through UISnapshot / EngineFinalState.
    private var claudeSessionID: String? { didSet { uiDirty = true } }
    /// What the CLI resolved this session's model to, from the init event.
    /// The app launches by alias ("sonnet"), so this is the only place the
    /// concrete id (and hence which generation is running) can be learned.
    private var activeModel: String? { didSet { uiDirty = true } }
    /// Tool-permission asks parked on the user, oldest first. The claude
    /// subprocess is blocked on each one, so this list is the difference
    /// between "waiting for you" and "stuck".
    private var pendingApprovals: [PermissionAsk] = [] { didSet { uiDirty = true } }
    /// Tools answered with "always allow": seeded from the app's persisted
    /// rules and grown in-session, so the same prompt never repeats.
    private var alwaysAllowed: Set<String> = []
    /// The approval announcement we just spoke, normalized, and how long its
    /// echo may still be arriving. The announcement ends in "allow it?", and
    /// with AEC residue the recognizer can hand that phrase straight back
    /// (the known self-barge-in path) — approving on it would let the app
    /// approve itself. A fragment of our own announcement is refused inside
    /// this window; a user's "yes" is unaffected, being absent from it.
    private var announcementEcho: (normalized: String, until: Date)?
    /// When the "still waiting on you" tick may next sound, and when it gives
    /// up. `.distantFuture` = nothing is parked, so the tick loop's check
    /// costs one comparison.
    ///
    /// The cue is bounded rather than endless on purpose: NSSound bypasses the
    /// engine's audio graph, so AEC does NOT cancel it and the recognizer
    /// hears every tick. A prompt the user walked away from would otherwise
    /// feed the energy calibration forever. Past the window the orange card is
    /// still on screen — only the sound gives up.
    ///
    /// The bound is a DURATION, not a tick count, so that retuning the
    /// interval changes only the rhythm. Expressed as a count, halving the
    /// interval would silently halve how long the app waits on the user —
    /// two unrelated things moving together.
    private var nextApprovalHoldCueAt = Date.distantFuture
    private var approvalHoldCueUntil = Date.distantPast
    private var approvalHoldCuesPlayed = 0
    /// The first tick comes sooner than the rest. After the announcement
    /// stops, a full interval of silence reads as "nothing is happening"
    /// rather than "you are being waited on" — the reminder has to catch the
    /// end of the question. Once it has, the slower rhythm is what keeps it
    /// from nagging.
    ///
    /// Deliberately still a lead-in, and not zero, now that the mic opens the
    /// instant the question ends: this cue is the REMINDER, not the turn
    /// signal. The turn signal is the end of "Allow it?" itself, which is
    /// finally a truthful one — before, the mic stayed shut ~0.5s past it and
    /// this ping was the only honest-looking marker, which is what taught
    /// answering after the chime. Moving it to the re-arm would drop it into
    /// the middle of the answer, and it plays through NSSound, outside the
    /// graph AEC covers.
    private static let approvalHoldCueLeadIn = 1.5
    private static let approvalHoldCueInterval = 2.5
    private static let approvalHoldCueWindow = 120.0

    /// "Working, nothing to say yet." The agent frequently goes back to
    /// thinking after speaking — a tool call, a longer reasoning stretch —
    /// and that state was completely silent, which eyes-free is
    /// indistinguishable from finished-and-waiting, never-heard-you, and
    /// crashed (natter#54). Silence has to mean exactly one thing.
    ///
    /// Start of the current unbroken thinking-and-quiet stretch, or
    /// `.distantFuture` when the agent is not in one. Maintained BY the tick
    /// from `inTurn`/`speaking`/`pendingApprovals` rather than written at each
    /// site that flips them — deliberately unlike `rearmApprovalHoldCue`,
    /// which can afford a single-writer helper because exactly one collection
    /// feeds it. Thinking is entered and left from a dozen places (send, turn
    /// done, every spokenStart/spokenEnd, barge-in, continuation, stop), and a
    /// forgotten call there is a cue that runs during speech or never stops.
    /// Re-deriving costs one comparison per tick and cannot be forgotten.
    private var thinkingQuietSince = Date.distantFuture
    private var nextThinkingCueAt = Date.distantFuture
    private var thinkingCuesPlayed = 0
    private var thinkingWentLate = false
    /// Probe seam, in the same spirit as `SPEECHCHAT_NO_NARRATOR`: one factor
    /// scaling every duration below, so a script can compress the whole ladder
    /// and still be testing its shape.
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
    /// Nothing sounds until thinking has lasted this long, and the clock
    /// restarts whenever the agent speaks. Load-bearing, not politeness:
    /// `speaking` flaps per SENTENCE (see the spokenEnd comment about the
    /// hold cue's lead-in), so without a grace period the cue would fire in
    /// the gap between every pair of sentences and turn an ordinary reply
    /// into a metronome. An agent that is producing speech is audibly making
    /// progress and needs no cue at all.
    private static var thinkingCueGrace: Double { 4.0 * thinkingCueScale }
    /// The wait BEFORE the turn has said anything is its own case, because it
    /// is the only quiet stretch that already has a cue: `.sent` fired at t=0.
    /// Every LATER stretch uses `thinkingCueGrace`, since the last thing heard
    /// there was speech — which reads as "done, your turn", the exact mistake
    /// natter#54 is about.
    ///
    /// natter#63: one cue for the whole of that wait, and it comes early. The
    /// first ping and the start of the RHYTHM are separate numbers on purpose,
    /// which is what lets the wait be covered without a metronome:
    ///
    /// - the ping lands at `thinkingCueFirstPing`, answering "did it hear me?"
    ///   while that is still the open question;
    /// - repeats hold off until `thinkingCueFirstRepeatAt`, so an ordinary turn
    ///   gets exactly ONE, and usually not even that — `speechImminent` defers
    ///   it when a sentence is already queued, and `stopWorking()` cuts it the
    ///   moment the reply starts.
    ///
    /// Measured first-token-to-speech on this machine: 5.3 5.5 5.5 5.9 6.4 7.3
    /// 7.3 9.4 12.1 seconds. At 9s (the #54 value) the ping reached only 2 of
    /// those 9 turns, which is what #63 reported as "still the ambiguous gap".
    /// At 5s it reaches all of them, and 11s leaves every wait under ~11s with
    /// a single ping. Both are by-ear numbers and expected to move; the SPLIT
    /// is the part that should not.
    private static var thinkingCueFirstPing: Double { 5.0 * thinkingCueScale }
    /// Kept as an absolute offset from the start of the stretch, not as "one
    /// interval after the ping": expressed relatively, retuning
    /// `thinkingCueInterval` downwards would quietly pull the second ping
    /// forward and put the metronome back on ordinary turns — the two would
    /// move together when the whole point is that they are independent.
    private static var thinkingCueFirstRepeatAt: Double { 11.0 * thinkingCueScale }
    /// Slower than the approval hold cue's 2.5s on purpose. That one is a
    /// question being repeated; this one is a reassurance. "I'm fine, still
    /// working" must not press like "answer me".
    private static var thinkingCueInterval: Double { 6.0 * thinkingCueScale }
    /// Past this, one `workingLate` cue sounds and the rhythm drops to
    /// `thinkingCueLateInterval` — so a stuck tool or a hung subprocess stops
    /// sounding exactly like normal work.
    ///
    /// The ticking then continues indefinitely, which is the one place this
    /// deliberately parts company with the approval hold cue: that one is
    /// bounded to two minutes so a prompt the user walked away from stops
    /// feeding the energy calibration forever. Going quiet here would hand
    /// back the very silence natter#54 is about, and unlike an unanswered
    /// prompt this state ends when the subprocess does, not when a human
    /// comes back. The slow interval and the low volume are what keep the
    /// cost down instead.
    private static var thinkingCueLateAfter: Double { 45.0 * thinkingCueScale }
    private static var thinkingCueLateInterval: Double { 20.0 * thinkingCueScale }
    /// How recently the mic must have heard voice for the cue to hold off.
    /// Deliberately NOT scaled: it measures a human talking, not the cue's own
    /// rhythm, and a compressed probe run must not shrink it into uselessness.
    private static let thinkingCueVoiceHold = 2.0
    /// How long a deferred cue waits before trying again. Scaled with the rest
    /// of the ladder: unscaled, one deferral would be longer than the whole
    /// interval under a compressed run and would skew the spacing the probe
    /// measures.
    private static var thinkingCueDeferRetry: Double { 1.0 * thinkingCueScale }
    /// Ceiling on holding off for queued-but-unplayed audio. `speechImminent`
    /// is a pair of counters, and counters can fail to converge — if synthesis
    /// never delivers, honouring it forever would be a silent wedge, which is
    /// the bug this whole feature exists to remove. Past this, sound anyway.
    private static var thinkingCueSpeechCeiling: Double { 10.0 * thinkingCueScale }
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
    /// The in-flight narration and the ask it belongs to, so a newly-announced
    /// ask does not leave the previous one's model call running behind it, and
    /// a withdrawn ask takes its narration with it.
    ///
    /// Kept here rather than in `tasks`: that array lives for the whole
    /// session and would collect one dead entry per approval.
    private var narration: (requestID: String, task: Task<Void, Never>)?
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

    /// `restoredTranscript` pre-populates the transcript for display; it is
    /// not re-sent to claude. `restoredPendingSpeech` restores speech captured
    /// from a torn-down engine (config-change swaps) so the user's words
    /// survive the swap — it reappears on the preview line as an unsent
    /// utterance, ready to send.
    public init(config: ChatConfig,
                restoredTranscript: [ChatTurn] = [],
                restoredPendingSpeech: String? = nil) {
        self.config = config
        self.alwaysAllowed = config.alwaysAllowedTools
        self.bargeInMode = config.bargeIn
        self.transcriptLog = TranscriptLog(restored: Self.normalizeRestored(restoredTranscript))
        let (stream, continuation) =
            AsyncStream<UISnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.snapshots = stream
        self.snapshotOut = continuation
        if let pending = Self.normalizePending(restoredPendingSpeech) {
            finals = [pending]        // property observers do not fire in init;
            partialText = pending     // the VM seed carries the same values.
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
        restoredPendingSpeech: String? = nil
    ) -> (engine: ChatEngine, viewModel: EngineViewModel) {
        let viewModel = EngineViewModel(seed: seedSnapshot(
            restoredTranscript: restoredTranscript,
            restoredPendingSpeech: restoredPendingSpeech,
            bargeIn: config.bargeIn
        ))
        let engine = ChatEngine(
            config: config,
            restoredTranscript: restoredTranscript,
            restoredPendingSpeech: restoredPendingSpeech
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
    }

    // MARK: pipeline objects (nil while stopped)

    private var running = false
    /// Bumped by every start() and stopInternal(). Lets code that resumes after
    /// an await (startPipeline's setup steps, the event-loop task) detect that
    /// the pipeline it belongs to has been stopped or superseded in the
    /// meantime, so an in-flight start can never wire up a mic tap or the
    /// claude/TTS subprocesses on an engine that was already stopped.
    private var generation = 0
    private var audio: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var analyzer: SpeechAnalyzer?
    private var claude: ClaudeStream?
    private var ttsWorker: TTSWorker?
    /// The Event-stream continuation, boxed so the nonisolated control funcs
    /// can yield without touching the actor. Set in startPipeline, cleared in
    /// stopInternal; yield on a finished/cleared stream is a safe no-op. (G1)
    private nonisolated let eventBox = LockedBox<AsyncStream<Event>.Continuation?>(nil)
    private var inputBuilder: AsyncStream<AnalyzerInput>.Continuation?
    private var sentenceBuilder: AsyncStream<SpeechRequest>.Continuation?
    private var tasks: [Task<Void, Never>] = []
    /// Interruption epoch: bumping it invalidates every queued/playing sentence.
    private let epoch = Epoch()
    private var aecActive = false
    private var analyzerFormat: AVAudioFormat?
    private var configChangeObserver: (any NSObjectProtocol)?
    /// Kill switch for the dedicated ticker thread (closed on stop).
    private var tickerAlive = GateFlag(open: true)
    private var tickCount = 0
    /// App Nap / timer-coalescing suppression for the engine's lifetime.
    private var activityToken: NSObjectProtocol?

    // MARK: conversation state (mutated only from the event loop / actor)

    private var finals: [String] = []
    private var volatileText = ""
    private var lastActivity = Date()
    private var speaking = false
    private var inTurn = false
    private var turnEpoch = 0
    private var replyBuffer = ""
    private var lastSentUtterance = ""
    private var lastSentFinals: [String] = []
    /// Reply audio sentences fully played since the last send — the "has the
    /// user actually heard an answer" signal that bounds continuations.
    private var turnAudioFinishedCount = 0
    private var turnStartedAt = Date.distantPast
    private var turnSentenceCount = 0
    /// Armed at send, disarmed by the end-of-speech cue or a barge-in, so the
    /// "your turn" cue sounds at most once per reply and never after an
    /// interrupted one.
    private var endOfSpeechCuePending = false
    // The user bubble is appended at send time (and withdrawn by an invisible
    // continuation cancel); the assistant bubble only once the reply actually
    // starts, so a cancelled send leaves no empty reply behind.
    private var turnsAppended = false
    private var currentAssistantTurnID: UUID?
    private var currentUserTurnID: UUID?
    // Without echo cancellation, transcripts of the bot's own voice keep
    // arriving for a while after playback ends (recognition lags the audio).
    private var echoCooldownUntil = Date.distantPast
    // Noise floor tracked while the bot is silent; used by fast energy barge-in.
    private var noiseFloor: Float = 0.005
    private var loudBufferCount = 0
    /// Last time mic energy exceeded the voice threshold (while not speaking);
    /// the audio-level end-of-speech signal.
    private var lastVoiceAt = Date.distantPast

    // End-of-speech calibration state. The voice threshold is derived per
    // session from levels observed while the recognizer confirms speech,
    // because absolute constants fail: an earphone-class mic delivers speech
    // below the old 0.004 minimum (field trace), so the energy signal read
    // "silent" straight through an utterance.
    /// Recent mic levels (~12s, timestamped) for the heartbeat's percentile
    /// stats and for backfilling speech samples when volatile text grows.
    private var recentLevels: [(at: Date, level: Float)] = []
    /// Mic levels from just before recognizer-confirmed speech events — i.e.
    /// while the user was demonstrably talking. Median = speech level.
    private var speechLevels: [Float] = []
    /// High-water mark of audio already harvested into `speechLevels`.
    private var speechSampleWatermark = Date.distantPast
    /// Volatile growth stamps this a little into the future; the noise-floor
    /// EMA must not absorb buffers while the user is audibly talking.
    private var speechSampleUntil = Date.distantPast
    /// Geometric mean of noise floor and observed speech median; nil until
    /// enough speech has been sampled (legacy absolute threshold applies).
    private var calibratedThreshold: Float?
    /// False when calibration finds speech indistinguishable from the floor
    /// on this input — the energy signal then carries no endpoint weight.
    private var energyInformative = true
    /// Threshold crossings since the last heartbeat (rate diagnostic).
    private var voiceTripCount = 0
    private var lastLoggedThreshold: Float = -1

    /// Mic gate for push-to-talk / toggle: when closed, the tap drops buffers
    /// before STT and level metering (read on the audio thread, flipped on
    /// the engine actor). Always open in `.open` mode.
    ///
    /// TWO independent reasons close it, combined in `refreshMicGate()`:
    /// `micArmed` (the user's mic mode) and `speechMuted` (barge-in off, reply
    /// audio playing). Never write the gate directly — the other reason would
    /// be silently dropped.
    private let micGate = GateFlag(open: true)
    private var micArmed = true
    /// Live barge-in policy. Seeded from `config.bargeIn` and then owned here:
    /// the app flips it mid-session through `setBargeIn`, without the engine
    /// rebuild a config change would cost. (Same seed-only contract as
    /// `alwaysAllowedTools`.) Named `bargeInMode` because `bargeIn(cause:)` is
    /// a method on this type.
    private var bargeInMode: BargeInMode { didSet { uiDirty = true } }
    /// With barge-in off, the mic is held shut while reply audio plays. The
    /// deadline outlives the last `spokenEnd` by `speechMuteTailSeconds`
    /// because `speaking` flaps per SENTENCE — without the tail the gate
    /// flicks open in every inter-sentence gap. It is also why the mute cannot
    /// get stuck: it decays on its own even if a sentence fails to synthesize
    /// and never reports an end at all.
    ///
    /// Two utterances end without a tail, both because the user is already
    /// talking into it: a tool-approval announcement (the question is the cue
    /// to answer) and anything interruptPlayback() cancelled.
    private var speechMuteUntil = Date.distantPast
    private var speechMuted = false
    private static let speechMuteTailSeconds = 0.4
    /// Interrupt acks still expected from claude — every `interrupt()` we
    /// issue comes back as a `turnDone err=true`. A late ack must not be
    /// misattributed to the NEXT turn: a field trace showed one arriving
    /// 230ms after the continuation's re-send, painting a phantom
    /// "claude error: (turn aborted)" notice and clearing `inTurn` while the
    /// new turn was still streaming.
    private var pendingInterruptAcks = 0
    /// Set when a gated-mode close requested a send. The tick loop flushes it
    /// once the recognizer's tail has settled (or a ceiling passes) — a
    /// state-checked flush instead of the audited fire-and-forget 600ms timer
    /// that couldn't be cancelled by a reopen and was silently dropped
    /// whenever a turn happened to be in flight.
    private var micClosePendingAt: Date?
    /// Set when silence endpointing decided the utterance was over. The tick
    /// loop sends it once `sendSettleSeconds` of further quiet have passed.
    /// Deliberately the same state-checked shape as `micClosePendingAt`, and
    /// for the same reason a timer was wrong there: a window that resumed
    /// speech has to be able to cancel cannot be a fire-and-forget fuse.
    private var sendPendingAt: Date?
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

    private var debugLogHandle: FileHandle?
    private let startedAt = Date()

    private func openDebugLog() {
        // Overridable so a probe can own its recorder outright. The shared
        // default is written by the GUI app AND every CLI session at once,
        // and rotation DELETES it (below) — so a script trying to isolate its
        // own run by byte offset gets a truncated or foreign slice whenever
        // the app happens to be open. Verified the hard way: two false
        // regressions in a row from a log the running app was appending to.
        let url: URL
        if let override = ProcessInfo.processInfo.environment["SPEECHCHAT_DEBUG_LOG"],
           !override.isEmpty {
            url = URL(fileURLWithPath: override)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("SpeechChat", isDirectory: true)
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            url = base.appendingPathComponent("engine-debug.log")
        }
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int,
           size > 2_000_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        debugLogHandle = try? FileHandle(forWritingTo: url)
        _ = try? debugLogHandle?.seekToEnd()
        let cueScale = Self.thinkingCueScale == 1.0 ? ""
            : " thinkCueScale=\(String(format: "%.2f", Self.thinkingCueScale))"
        log("=== engine start capability=\(config.capability.rawValue) tts=\(config.ttsEngine) aecRequested=\(config.echoCancellation)\(cueScale)")
    }

    private func log(_ line: String) {
        guard let handle = debugLogHandle else { return }
        let stamp = String(format: "%8.2f", Date().timeIntervalSince(startedAt))
        handle.write(Data("\(stamp) \(line)\n".utf8))
    }

    /// One line per meaningful event. High-frequency noise (mic levels, ticks,
    /// per-token deltas) is skipped; state context rides along where it helps.
    private func logEvent(_ event: Event) {
        guard debugLogHandle != nil else { return }
        switch event {
        case .micLevel, .tick, .claudeDelta:
            break
        case .transcript(let text, let isFinal):
            log("stt \(isFinal ? "FINAL" : "vol  ") [spk=\(speaking ? 1 : 0) turn=\(inTurn ? 1 : 0) fin=\(finals.count)] \(String(text.prefix(70)))")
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
        micArmed = !config.micMode.isGated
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
                if config.auditoryCues { Earcons.play(.session(.ready)) }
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

    /// Tears everything down; safe to call more than once.
    /// Lowercased alphanumerics only, so "Hello.text," and "hello text" compare equal.
    static func dedupNormalize(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// Pure hesitation fillers, stripped before prefix comparison — the
    /// recognizer's re-recognition of the same audio freely inserts or drops
    /// them ("Okay, now, uh, it seems" vs "Okay, now it seems"), and a single
    /// insertion inside the first four words defeated the exact-match
    /// re-emission detector, welding duplicate clauses into the utterance
    /// (audited against a real trace).
    private static let fillerWords: Set<String> = ["uh", "um", "uhm", "erm", "er", "eh", "ah"]

    private static func dedupWords(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !fillerWords.contains($0) }
    }

    /// Appends a finalized segment, treating a re-emission of the previous
    /// segment as a replacement rather than a duplicate. A new final whose
    /// leading words substantially match the previous segment (4+ identical
    /// words after filler-stripping, or the whole previous segment) is the
    /// recognizer re-delivering that audio — extended or slightly re-worded —
    /// so it replaces the segment.
    private func appendFinalDeduped(_ text: String) {
        guard let last = finals.last else {
            finals.append(text)
            return
        }
        let lastWords = Self.dedupWords(last)
        let newWords = Self.dedupWords(text)
        var common = 0
        while common < lastWords.count, common < newWords.count,
              lastWords[common] == newWords[common] {
            common += 1
        }
        // 4+ identical leading words (or the whole previous segment, when it
        // is shorter than that) means re-emitted audio, not new speech —
        // re-recognition can diverge later in the segment ("a qu text" vs
        // "a context"), so no requirement on how much of the segment matches.
        let substantial = common >= 4 || (common == lastWords.count && common >= 1)
        if substantial, newWords.count >= lastWords.count {
            finals[finals.count - 1] = text          // extended / re-worded re-emission
        } else if substantial || Self.dedupNormalize(last).hasSuffix(Self.dedupNormalize(text)) {
            // shorter re-emission of audio the previous segment already covers
        } else {
            finals.append(text)
        }
    }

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
    public var pendingSpeechText: String? {
        var pieces = finals
        if !volatileText.isEmpty { pieces.append(volatileText) }
        let joined = pieces.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return joined.isEmpty ? nil : joined
    }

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
    private func ensureLocalVoicesInstalled(_ gen: Int) async throws {
        guard config.ttsEngine != "apple" else { return }
        switch VenvSetup.resolve() {
        case .ready:
            return
        case .incomplete(let python, isManaged: false):
            // Someone else's venv (a checkout's, or SPEECHCHAT_VENV): say what
            // is wrong with it, never write to it. The command goes in a notice
            // because the status capsule is one truncating line.
            appendNotice("The venv at \(python) is missing voice packages:\n"
                + VenvSetup.manualInstall(python: python))
            throw CLIError("the venv at \(python) is missing voice packages — see the note above")
        case .incomplete, .missing:
            break
        }
        // Checked before the notice below promises a download: with nothing to
        // build a venv with, "setting up…" followed by a failure is a worse
        // story than the instructions on their own.
        guard VenvSetup.findToolchain() != nil else {
            appendNotice(VenvSetup.toolchainGuidance)
            throw CLIError("local voices cannot be set up on this Mac — see the note above")
        }
        log("local voices: no usable venv, provisioning \(VenvSetup.managedVenv.path)")
        appendNotice("Setting up the local voices — a one-time download of about a gigabyte. "
            + "The conversation starts as soon as it finishes.")
        status = .installing("Setting up local voices…")
        flushSnapshotIfDirty()
        for try await line in VenvSetup.provision() {
            try checkStillStarting(gen)
            log("venv: \(line)")
            status = .installing("Setting up local voices — \(Self.abbreviate(line))")
            flushSnapshotIfDirty()
        }
        try checkStillStarting(gen)
        // Cancelling the consuming task ends the stream *normally* rather than
        // throwing, so "the loop ended" is not proof the install finished —
        // and an aborted install has just deleted its own half-built venv.
        // Ask the disk instead of trusting the loop.
        guard case .ready = VenvSetup.resolve() else {
            throw CLIError("local voice setup did not finish")
        }
        log("local voices: ready")
        appendNotice("Local voices are ready.")
        status = .starting
        flushSnapshotIfDirty()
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
        try await ensureLocalVoicesInstalled(gen)
        try await ensureMicrophoneAuthorization()
        try checkStillStarting(gen)

        let transcriber = try await makeTranscriber(localeID: config.localeID, volatileResults: true)
        try checkStillStarting(gen)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw CLIError("no compatible audio format for SpeechTranscriber")
        }
        try checkStillStarting(gen)
        self.analyzer = analyzer

        // Preheat the analyzer (model load, ANE warmup) so the FIRST
        // utterance doesn't pay the cold-start penalty — Apple-recommended
        // (forum thread 794720: finalization 2.2s → 1.45s average with
        // preheat). Best-effort: a failure here only costs the optimization.
        try? await analyzer.prepareToAnalyze(in: analyzerFormat)
        try checkStillStarting(gen)

        let audio = AVAudioEngine()
        let input = audio.inputNode
        let player = AVAudioPlayerNode()
        audio.attach(player)
        // Fixed playback format for the whole session. Reconnecting the player
        // per-file while the engine runs with voice processing enabled can
        // kill the mic input path, so wavs are converted to this format
        // instead of the graph being rewired to match them.
        guard let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1) else {
            throw CLIError("cannot create playback format")
        }
        audio.connect(player, to: audio.mainMixerNode, format: playbackFormat)
        self.audio = audio
        self.player = player

        var aec = config.echoCancellation
        if aec {
            do {
                try input.setVoiceProcessingEnabled(true)
            } catch {
                // Falling back silently made traces unreadable: with AEC off
                // the engine IGNORES the mic while speaking, so both "it
                // stopped hearing me" and "it barges in on its own voice"
                // hinge on this flag, and neither was recorded anywhere.
                aec = false
                log("AEC enable FAILED: \(error.localizedDescription)")
            }
        }
        aecActive = aec
        // The trace previously carried only aecRequested (the config), never
        // whether voice processing actually engaged.
        log("aec active=\(aecActive ? 1 : 0) requested=\(config.echoCancellation ? 1 : 0)")

        let (events, eventBuilder) = AsyncStream<Event>.makeStream()
        eventBox.set(eventBuilder)
        let (inputSequence, inputBuilder) = AsyncStream<AnalyzerInput>.makeStream()
        self.inputBuilder = inputBuilder
        self.analyzerFormat = analyzerFormat

        try installMicTap(on: audio)

        // A default-device change (earphones in/out, AirPods connecting)
        // stops the engine and can change the input format — without handling
        // this, the mic dies silently mid-conversation and transcription
        // simply halts (observed in the field via the debug log).
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audio,
            queue: nil
        ) { _ in
            eventBuilder.yield(.audioConfigChanged)
        }

        audio.prepare()
        try audio.start()
        try await analyzer.start(inputSequence: inputSequence)
        // If stop() ran during the await above it already removed the tap,
        // stopped the audio engine, and finished the streams — abort before
        // spawning the claude/TTS subprocesses.
        try checkStillStarting(gen)

        let claude = try ClaudeStream(
            model: config.model,
            resumeSessionID: config.resumeSessionID,
            workspaceDirectory: config.workspaceDirectory,
            capability: config.capability,
            privateFolders: config.privateFolders
        )
        self.claude = claude
        // Persistent TTS process: model loads once (overlapping chat startup),
        // then each sentence costs only generation time instead of a full
        // process spawn + model load.
        let ttsWorker: TTSWorker? = config.ttsEngine == "apple" ? nil : try TTSWorker(engineName: config.ttsEngine)
        self.ttsWorker = ttsWorker

        // Pipeline pumps run above default priority: under heavy CPU load
        // (TTS model loads) default-priority detached tasks starved for 10s+
        // in the field, freezing transcription delivery mid-conversation.
        tasks.append(Task.detached(priority: .userInitiated) {
            for await streamEvent in claude.events {
                switch streamEvent {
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
        let (sentences, sentenceBuilder) = AsyncStream<SpeechRequest>.makeStream()
        let (wavs, wavBuilder) = AsyncStream<(URL, Int, SpeechType)>.makeStream()
        self.sentenceBuilder = sentenceBuilder

        let epoch = self.epoch
        tasks.append(Task.detached(priority: .userInitiated) {
            for await request in sentences {
                guard request.epoch == epoch.current() else { continue }
                let generated: URL?
                if let ttsWorker {
                    generated = try? await ttsWorker.generate(text: request.text, voice: request.voice)
                } else {
                    generated = try? await appleGenerateWav(text: request.text, voiceID: request.voice)
                }
                guard let wav = generated else { continue }
                if request.epoch == epoch.current() {
                    wavBuilder.yield((wav, request.epoch, request.type))
                } else {
                    try? FileManager.default.removeItem(at: wav)
                }
            }
            wavBuilder.finish()
        })

        tasks.append(Task.detached(priority: .userInitiated) {
            for await (wav, wavEpoch, type) in wavs {
                defer { try? FileManager.default.removeItem(at: wav) }
                guard wavEpoch == epoch.current() else { continue }
                guard let buffer = convertWavToBuffer(at: wav, format: playbackFormat) else { continue }
                // Re-check after the conversion (file read + resample took
                // real time): a barge-in landing in that window has already
                // stopped the player, and play() here would audibly restart
                // the very sentence the user just cancelled (audited race).
                guard wavEpoch == epoch.current() else { continue }
                eventBuilder.yield(.spokenStart)
                player.scheduleBuffer(buffer, completionHandler: nil)
                player.play()
                // Wait out the buffer's duration rather than trusting completion
                // callbacks (which are unreliable across stop()), checking for
                // interruption as we go.
                var remaining = Double(buffer.frameLength) / playbackFormat.sampleRate
                while remaining > 0, wavEpoch == epoch.current() {
                    try? await Task.sleep(for: .milliseconds(100))
                    remaining -= 0.1
                }
                // cancelled = the epoch bumped mid-sentence; the user did NOT
                // hear this sentence to completion and it must not count as a
                // heard reply (that wrongly disabled continuations, audited).
                eventBuilder.yield(.spokenEnd(cancelled: wavEpoch != epoch.current(), type: type))
            }
        })

        tasks.append(Task.detached(priority: .userInitiated) {
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespaces)
                    eventBuilder.yield(.transcript(text: text, isFinal: result.isFinal))
                }
                // The results sequence ending mid-session means transcription
                // is dead — surface it instead of going silently deaf.
                eventBuilder.yield(.sttFailed("transcription stream ended unexpectedly"))
            } catch {
                eventBuilder.yield(.sttFailed(error.localizedDescription))
            }
        })

        // The tick is the engine's spine (endpointing, gated flush, watchdog,
        // heartbeat). Every hosted form of it froze in the field: a
        // cooperative-pool Task starved under load, and a main-queue GCD
        // timer went silent 12-54s in an unbundled GUI app whose runloop
        // wakeups get SUPPRESSED until real user input arrives (the freezes
        // ended exactly at the user's keypresses). So: a dedicated raw
        // thread — immune to task scheduling, GCD, and timer coalescing —
        // that emits the tick AND force-wakes the main runloop, delivering
        // the same wake a keypress would. The produced timestamp lets the
        // handler measure producer-to-consumer latency directly.
        let alive = tickerAlive
        let thread = Thread {
            while alive.isOpen() {
                Thread.sleep(forTimeInterval: 0.25)
                eventBuilder.yield(.tick(produced: Date()))
                // (A CFRunLoopWakeUp(main) poke lived here briefly — proven
                // ineffective against unbundled event-wakeup suppression;
                // the app parks on the EVENT port, which only a real or
                // posted NSEvent wakes. That waker lives in the app layer.
                // This raw ticker thread stays regardless: it is the tick
                // SOURCE, immune to pool and timer starvation.)
            }
        }
        thread.name = "ChatEngine.ticker"
        thread.qualityOfService = .userInteractive
        thread.start()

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
    /// format. Called at startup and again after an audio configuration
    /// change, when the format may differ.
    private func installMicTap(on audio: AVAudioEngine) throws {
        guard let analyzerFormat, let eventBuilder = eventBox.get(), let inputBuilder else {
            throw CLIError("installMicTap called before pipeline setup")
        }
        let input = audio.inputNode
        input.removeTap(onBus: 0)
        // With voice processing enabled the input node delivers a multichannel
        // format (processed mic + echo-reference channels). Channel 0 is the
        // processed mic signal — extract it to mono before resampling, otherwise
        // the downmix across reference channels turns speech into near-silence.
        let micFormat = input.outputFormat(forBus: 0)
        guard micFormat.commonFormat == .pcmFormatFloat32,
              micFormat.sampleRate > 0,
              let monoFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: micFormat.sampleRate,
                  channels: 1,
                  interleaved: false
              ),
              let converter = AVAudioConverter(from: monoFormat, to: analyzerFormat)
        else {
            throw CLIError("cannot convert \(micFormat) to \(analyzerFormat)")
        }
        let gate = micGate
        input.installTap(onBus: 0, bufferSize: 4096, format: micFormat) { buffer, _ in
            // Push-to-talk gate: while closed, the analyzer is fed SILENCE
            // instead of nothing. Cutting the feed entirely starved the
            // recognizer of the audio it needs to finalize what it already
            // heard — the audited root cause of gated modes losing trailing
            // sentences. Silence keeps its clock running so pending speech
            // flushes as finals; mic CONTENT still never leaves the gate,
            // and level metering / calibration pause while closed.
            let open = gate.isOpen()
            guard let src = buffer.floatChannelData, buffer.frameLength > 0,
                  let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength)
            else { return }
            mono.frameLength = buffer.frameLength
            if open {
                memcpy(mono.floatChannelData![0], src[0], Int(buffer.frameLength) * MemoryLayout<Float>.size)
            } else {
                memset(mono.floatChannelData![0], 0, Int(buffer.frameLength) * MemoryLayout<Float>.size)
            }

            // Cheap mic level estimate (sampled, not full RMS) for fast barge-in:
            // recognition takes over a second, energy shows up in ~100ms.
            // Skipped while gated so zeros don't corrupt floor/calibration.
            if open {
                var levelAccumulator: Float = 0
                let frames = Int(mono.frameLength)
                let samples = mono.floatChannelData![0]
                var sampleCount = 0
                for i in stride(from: 0, to: frames, by: 16) {
                    levelAccumulator += abs(samples[i])
                    sampleCount += 1
                }
                eventBuilder.yield(.micLevel(levelAccumulator / Float(max(sampleCount, 1))))
            }

            let ratio = analyzerFormat.sampleRate / micFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(mono.frameLength) * ratio) + 16
            guard let converted = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: capacity) else { return }
            var fed = false
            var convError: NSError?
            converter.convert(to: converted, error: &convError) { _, outStatus in
                if fed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                fed = true
                outStatus.pointee = .haveData
                return mono
            }
            if convError == nil, converted.frameLength > 0 {
                inputBuilder.yield(AnalyzerInput(buffer: converted))
            }
        }
    }

    /// The engine stopped itself because the audio device configuration
    /// changed. Reinstall the tap for the (possibly new) input format and
    /// restart — the analyzer keeps consuming the same input stream.
    private func handleAudioConfigChange() {
        guard running, let audio else { return }
        do {
            try installMicTap(on: audio)
            audio.prepare()
            try audio.start()
            log("audio restarted after config change (rate=\(audio.inputNode.outputFormat(forBus: 0).sampleRate))")
            // A different input device measures differently — the collected
            // speech samples and threshold no longer describe this mic.
            speechLevels.removeAll()
            calibratedThreshold = nil
            energyInformative = true
            lastLoggedThreshold = -1
            log("calibration reset (input device changed)")
            if config.auditoryCues { Earcons.play(.session(.recovered)) }
        } catch {
            log("audio restart FAILED: \(error.localizedDescription)")
            failAndStop("audio device changed and restart failed: \(error.localizedDescription)")
        }
    }

    private func stopInternal() {
        // A stall whose ticks never resumed before stop would otherwise leave
        // no trace (the watchdog logs on the NEXT tick, which never came).
        if lastTickAt != Date.distantPast {
            let gap = Date().timeIntervalSince(lastTickAt)
            if gap > 1.5 {
                log("EVENT LOOP STALL \(String(format: "%.1f", gap))s at stop (ticks never resumed)")
            }
        }
        log("=== engine stop")
        tickerAlive.set(false)
        tickerAlive = GateFlag(open: true)  // fresh flag for the next start
        if let activityToken {
            ProcessInfo.processInfo.endActivity(activityToken)
            self.activityToken = nil
        }
        try? debugLogHandle?.close()
        debugLogHandle = nil
        if let configChangeObserver {
            NotificationCenter.default.removeObserver(configChangeObserver)
            self.configChangeObserver = nil
        }
        running = false
        generation &+= 1
        _ = epoch.bump()
        player?.stop()
        if let audio {
            audio.inputNode.removeTap(onBus: 0)
            audio.stop()
        }
        inputBuilder?.finish()
        sentenceBuilder?.finish()
        eventBox.get()?.finish()
        // Answer anything still parked BEFORE killing the process, so the
        // session transcript closes its tool_use cleanly and a later
        // --resume doesn't reopen on a dangling request.
        denyPendingApprovals(
            reason: "engine stop",
            message: "The conversation ended before the user answered.",
            note: nil
        )
        claude?.shutdown()
        ttsWorker?.shutdown()
        // Unconditional, unlike the denyPendingApprovals call above: an ask
        // withdrawn mid-narration leaves nothing parked but the model call
        // still running, and it is not in `tasks` to be swept below.
        cancelNarration()
        for task in tasks { task.cancel() }
        tasks.removeAll()
        inputBuilder = nil
        sentenceBuilder = nil
        eventBox.set(nil)
        claude = nil
        ttsWorker = nil
        player = nil
        audio = nil
        analyzer = nil
        markAssistantTurnComplete()
        speaking = false
        inTurn = false
        announcementEcho = nil
        nextApprovalHoldCueAt = .distantFuture
        approvalHoldCueUntil = .distantPast
        approvalHoldCuesPlayed = 0
        thinkingQuietSince = .distantFuture
        nextThinkingCueAt = .distantFuture
        thinkingCuesPlayed = 0
        thinkingWentLate = false
        finals.removeAll()
        volatileText = ""
        replyBuffer = ""
        lastSentUtterance = ""
        lastSentFinals.removeAll()
        partialText = ""
        recentLevels.removeAll()
        speechLevels.removeAll()
        speechSampleUntil = .distantPast
        speechSampleWatermark = .distantPast
        calibratedThreshold = nil
        energyInformative = true
        voiceTripCount = 0
        lastLoggedThreshold = -1
        lastVoiceAt = .distantPast
        micGate.set(true)
        micArmed = true
        micOpen = true
        speechMuteUntil = .distantPast
        speechMuted = false
        pendingInterruptAcks = 0
        micClosePendingAt = nil
        sendPendingAt = nil
        lastTranscriptEventAt = .distantPast
        lastFinalAt = .distantPast
        lastTickAt = .distantPast
        lastHoldLogAt = .distantPast
        lastBargeOffLogAt = .distantPast
    }

    // MARK: snapshot publication

    /// Emits at most one snapshot per handled event / lifecycle transition,
    /// and only when UI-visible state actually moved. The transcript check is
    /// self-verifying via the revision counter, so a forgotten didSet cannot
    /// silently stall transcript updates.
    private func flushSnapshotIfDirty() {
        if transcriptLog.revision != lastPublishedRevision { uiDirty = true }
        guard uiDirty else { return }
        uiDirty = false
        lastPublishedRevision = transcriptLog.revision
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
            emittedAt: Date()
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
            lastTranscriptEventAt = Date()
            if isFinal { lastFinalAt = Date() }
            if !aecActive, Date() < echoCooldownUntil {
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
            if !pendingApprovals.isEmpty {
                // Our own announcement, back through the mic. Observed in a
                // headless probe: "The agent wants to use Bash, allow it."
                // arrives as a FINAL a few seconds after it plays. It must
                // neither answer the prompt (the app approving itself) nor
                // reach the barge-in branch below, which would deny the
                // prompt the app just asked. Drop the event outright.
                if isOwnAnnouncementEcho(text) {
                    // Finals only: the recognizer emits a volatile per word
                    // and logging each one buries the trace (9 lines for one
                    // sentence, observed).
                    if isFinal { log("perm own-announcement echo dropped: \(String(text.prefix(40)))") }
                    return
                }
                if isFinal, !speaking, let answer = PermissionVoiceAnswer.parse(text) {
                    let ask = pendingApprovals[0]
                    finals.removeAll()
                    volatileText = ""
                    partialText = ""
                    resolve(ask, decision: answer.decision, via: "voice")
                    return
                }
            }
            // Backchannels while a reply is playing or pending ("mm-hmm",
            // "yeah", "okay") are the user following along, not an
            // interruption and not content — a field trace showed "Mm-hmm."
            // killing playback and then getting sent as its own turn.
            // Also while a send is settling: nothing has been sent yet, so
            // isContinuation() is false there, and a stray "okay" from the
            // room would otherwise BOTH re-open the settle window and weld
            // itself onto the message that is waiting in it.
            if Self.isBackchannel(text), speaking || inTurn || isContinuation() || sendPendingAt != nil {
                log("backchannel ignored [spk=\(speaking ? 1 : 0) turn=\(inTurn ? 1 : 0) settle=\(sendPendingAt == nil ? 0 : 1)]: \(String(text.prefix(30)))")
                return
            }
            if config.micMode.isGated, !micArmed {
                // Tail results for PRE-close audio, arriving after the gated
                // send (the recognizer lags by seconds). These are the user's
                // words, not new input: they must never barge into or cancel
                // a reply as if freshly spoken, and they must not strand.
                if isFinal, !lastSentUtterance.isEmpty,
                   Self.dedupNormalize(text).count >= 10,
                   Self.dedupNormalize(lastSentUtterance).contains(Self.dedupNormalize(text)) {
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
                    micClosePendingAt = Date()
                } else if isFinal, !text.isEmpty {
                    // Reply already heard (or long past): the tail becomes a
                    // follow-up send once the turn is idle.
                    micClosePendingAt = micClosePendingAt ?? Date()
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
                    if Date().timeIntervalSince(lastBargeOffLogAt) > 2.0 {
                        lastBargeOffLogAt = Date()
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
            // Empty volatile updates (background noise the recognizer decides
            // isn't words) must not reset the silence timer, or a noisy room
            // keeps postponing the send forever.
            // Only *changed* text counts as activity — compared normalized,
            // because some recognizer states re-emit the same volatile with
            // punctuation/whitespace wobble at up to ~70Hz (field trace),
            // which must not keep postponing the send forever either.
            if !text.isEmpty, isFinal || Self.dedupNormalize(text) != Self.dedupNormalize(volatileText) {
                lastActivity = Date()
                // Growing volatile text = the recognizer heard words in the
                // last second or so (it lags the audio). Harvest that stretch
                // of mic levels as speech samples for threshold calibration —
                // backfilled from the ring, because the recognizer delivers
                // volatiles in bursts with multi-second freezes mid-speech
                // (field trace), so a forward-looking window starves.
                if !isFinal {
                    speechSampleUntil = Date().addingTimeInterval(0.5)
                    let cutoff = max(speechSampleWatermark, Date().addingTimeInterval(-1.0))
                    for entry in recentLevels where entry.at > cutoff {
                        speechLevels.append(entry.level)
                    }
                    speechSampleWatermark = Date()
                    if speechLevels.count > 400 { speechLevels.removeFirst(speechLevels.count - 400) }
                }
            }
            if isFinal {
                if !text.isEmpty {
                    // The recognizer sometimes re-emits finals covering audio
                    // it already finalized (speech continuing through a short
                    // pause) — with punctuation, capitalization, and even
                    // small word differences from re-recognition. Word-level
                    // fuzzy matching decides whether the new final replaces
                    // the previous segment or genuinely extends the utterance.
                    appendFinalDeduped(text)
                }
                volatileText = ""
            } else {
                volatileText = text
            }
            if !inTurn {
                // Show everything accumulated so far (finalized segments plus
                // the in-flight volatile tail), so a long multi-sentence
                // utterance stays visible while it's being spoken.
                var pieces = finals
                if !volatileText.isEmpty { pieces.append(volatileText) }
                partialText = pieces.joined(separator: " ")
            }

        case .micLevel(let level):
            if !speaking {
                recentLevels.append((Date(), level))
                if recentLevels.count > 150 { recentLevels.removeFirst(recentLevels.count - 150) }
                let inSpeech = Date() < speechSampleUntil
                let threshold = currentVoiceThreshold()
                // Slow-moving average of ambient level while the bot is quiet —
                // only from quiet buffers, and never while the recognizer says
                // the user is talking: on a quiet mic speech runs below any
                // absolute constant and would get absorbed into the floor,
                // dragging the calibrated threshold up after it.
                if !inSpeech, level < max(noiseFloor * 2, threshold * 0.5) {
                    noiseFloor = noiseFloor * 0.95 + level * 0.05
                }
                // Voice-activity timestamp: the audio-level silence signal for
                // endpointing (arbitrated against the text-settled signal in
                // the tick case — neither signal alone is trustworthy).
                if level > threshold {
                    lastVoiceAt = Date()
                    voiceTripCount += 1
                }
                loudBufferCount = 0
            } else if bargeInMode.allowsEnergyInterrupt, aecActive, energyInformative {
                // Fast barge-in: sustained energy well above the noise floor
                // while the bot talks means the user is speaking — stop now
                // instead of waiting ~1.5s for the recognizer to produce text.
                // Gated on calibration: on a quiet mic the bot's own playback
                // residue (~0.008) measures far ABOVE the user's speech
                // (~0.001), and the residue was cancelling every reply in a
                // continuation loop (field trace, "same line came through
                // four times"). Uninformative energy = no energy barge-in
                // (text barge-in still works); a calibrated threshold raises
                // the bar proportionally.
                let bargeThreshold = max(noiseFloor * 6, 0.006, (calibratedThreshold ?? 0) * 4)
                if level > bargeThreshold {
                    loudBufferCount += 1
                    if loudBufferCount >= 4 {  // ~350ms of sustained sound
                        loudBufferCount = 0
                        if isContinuation() {
                            continueUtterance(cause: "energy lvl=\(fmt4(level)) floor=\(fmt4(noiseFloor))")
                        } else {
                            bargeIn(cause: "energy lvl=\(fmt4(level)) floor=\(fmt4(noiseFloor))")
                        }
                    }
                } else if loudBufferCount > 0 {
                    loudBufferCount -= 1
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
            let consumerLag = Date().timeIntervalSince(produced)
            if consumerLag > 1.0, Date().timeIntervalSince(lastLagLogAt) > 2.0 {
                lastLagLogAt = Date()
                log("tick consumer lag \(String(format: "%.1f", consumerLag))s (produced but not handled)")
            }
            if lastTickAt != Date.distantPast {
                let gap = Date().timeIntervalSince(lastTickAt)
                if gap > 1.5 {
                    log("EVENT LOOP STALL \(String(format: "%.1f", gap))s (tick period is 0.25s)")
                }
            }
            lastTickAt = Date()
            // The only thing that expires the post-playback mute tail: the
            // last spokenEnd set a deadline, and nothing else is guaranteed
            // to fire after it. Cheap and self-limiting — once the mute
            // clears, this stops doing anything.
            if speechMuted { refreshMicGate() }
            recalibrateVoiceThreshold()
            // Heartbeat (~10s): proves in traces that the event loop is alive,
            // and carries the mic-level stats calibration runs on (percentiles
            // of recent levels, threshold and its mode, trips since the last
            // heartbeat, speech samples collected).
            if tickCount % 40 == 0 {
                let vIdleStamp = lastVoiceAt == Date.distantPast ? -1 : Date().timeIntervalSince(lastVoiceAt)
                let sorted = recentLevels.map(\.level).sorted()
                log("tick alive [spk=\(speaking ? 1 : 0) turn=\(inTurn ? 1 : 0) fin=\(finals.count) vol=\(volatileText.isEmpty ? 0 : 1) tIdle=\(String(format: "%.1f", Date().timeIntervalSince(lastActivity))) vIdle=\(String(format: "%.1f", vIdleStamp)) floor=\(fmt4(noiseFloor)) lvl50=\(fmt4(Self.percentile(sorted, 0.5))) lvl95=\(fmt4(Self.percentile(sorted, 0.95))) thr=\(fmt4(currentVoiceThreshold()))/\(thresholdMode()) trips=\(voiceTripCount) spN=\(speechLevels.count)]")
                voiceTripCount = 0
            }
            // "Still waiting on you." Sits ABOVE the guard below on purpose:
            // a parked ask holds the turn open, so `inTurn` is true the whole
            // time the user is being waited on and nothing past that guard
            // would ever run. Rides the tick rather than its own timer —
            // every other hosting of a periodic job in this app froze in the
            // field (see the ticker-thread comment in start()).
            if !pendingApprovals.isEmpty, config.auditoryCues, !speaking,
               Date() >= nextApprovalHoldCueAt, Date() < approvalHoldCueUntil {
                Earcons.play(.approval(.waiting))
                approvalHoldCuesPlayed += 1
                nextApprovalHoldCueAt = Date().addingTimeInterval(Self.approvalHoldCueInterval)
                // Traced, so the spacing and the "never over speech" rule are
                // checkable from a recorder slice instead of by ear. Self
                // rate-limiting at one per interval, and it stops with the
                // window — which the last line says outright, so a trace can
                // be read without timing arithmetic.
                let last = nextApprovalHoldCueAt >= approvalHoldCueUntil
                log("perm hold cue \(approvalHoldCuesPlayed)\(last ? " (last — window closed)" : "")")
            }
            // "Still working." Sits above the guard below for the same reason
            // the approval cue does: `inTurn` is true for the whole of it.
            //
            // Derived from the turn primitives, never from `status` — that is
            // a display value several paths write, and deriving conversation
            // state from playback instead of from the turn is exactly the bug
            // in natter#50. `inTurn` is the truth here. A parked approval is
            // excluded: it is also thinking-shaped, but it is the user who is
            // being waited on, and `.approval(.waiting)` already says so.
            let thinkingQuietly = running && inTurn && !speaking && pendingApprovals.isEmpty
            if !thinkingQuietly {
                thinkingQuietSince = .distantFuture
                nextThinkingCueAt = .distantFuture
                thinkingCuesPlayed = 0
                thinkingWentLate = false
            } else {
                if thinkingQuietSince == .distantFuture {
                    thinkingQuietSince = Date()
                    // `turnAudioFinishedCount` is already "has the user
                    // actually heard an answer" (it bounds continuations), so
                    // zero means nothing of this turn has been spoken yet and
                    // `.sent` is still the most recent thing the user heard.
                    let heardSomething = turnAudioFinishedCount > 0
                    nextThinkingCueAt = Date().addingTimeInterval(
                        heardSomething ? Self.thinkingCueGrace : Self.thinkingCueFirstPing)
                }
                // Two reasons to hold off, both deferrals rather than skips —
                // the wait is still happening and still needs saying.
                //
                // The user is talking. The cue plays through NSSound, outside
                // the graph AEC covers, so the recognizer hears it in full.
                // Keyed on the voice-activity STAMP, not on `finals` /
                // `volatileText`: those buffers cannot drain mid-turn in gated
                // mic modes — the recognizer's post-close tail lands in them
                // after the send (see the isGated branch in handleTranscript)
                // and `flushGatedSend` sits below this tick's
                // `guard !speaking, !inTurn`, so it never runs during a turn.
                // Keying on them muted this cue for entire turns in ptt and
                // toggle, which is precisely the silence natter#54 is about.
                // A timestamp expires on its own and cannot wedge.
                let userSpeaking = Date().timeIntervalSince(lastVoiceAt) < Self.thinkingCueVoiceHold
                // Audio for this turn is already queued and about to start.
                // `Earcons.play` is fire-and-forget with no handle to stop, and
                // `Blow` runs 1.4s, so a cue started in the synthesis gap keeps
                // sounding underneath the reply's opening words. `speak()` is
                // the single writer of `turnSentenceCount`, and the same
                // comparison already means "all audio played" in
                // cueIfSpeechFinished. Bounded, unlike the voice hold: see
                // thinkingCueSpeechCeiling.
                let speechImminent = turnSentenceCount > turnAudioFinishedCount
                    && Date().timeIntervalSince(thinkingQuietSince) < Self.thinkingCueSpeechCeiling
                if config.auditoryCues, Date() >= nextThinkingCueAt {
                    if userSpeaking || speechImminent {
                        nextThinkingCueAt = Date().addingTimeInterval(Self.thinkingCueDeferRetry)
                        log("think cue deferred (\(userSpeaking ? "voice" : "speech queued"))")
                    } else {
                        let quiet = Date().timeIntervalSince(thinkingQuietSince)
                        let late = quiet >= Self.thinkingCueLateAfter
                        if late, !thinkingWentLate {
                            // The escalation replaces this repeat rather than
                            // stacking on it — two cues at once would read as
                            // one unfamiliar sound, not as a change.
                            thinkingWentLate = true
                            Earcons.play(.turn(.workingLate))
                            log("think cue late (\(String(format: "%.0f", quiet))s quiet)")
                        } else {
                            Earcons.play(.turn(.working))
                            thinkingCuesPlayed += 1
                            log("think cue \(thinkingCuesPlayed)\(late ? " (late rhythm)" : "")")
                        }
                        // The pause after the FIRST ping of a pre-speech
                        // stretch is longer than the rhythm, so that ping sits
                        // alone: it covers the "did it hear me?" gap without
                        // committing the turn to a metronome. `max` so this can
                        // only ever delay the second ping, never rush it.
                        let preSpeech = turnAudioFinishedCount == 0
                        let nextIn: Double
                        if late {
                            nextIn = Self.thinkingCueLateInterval
                        } else if preSpeech, thinkingCuesPlayed == 1 {
                            nextIn = max(Self.thinkingCueInterval,
                                         Self.thinkingCueFirstRepeatAt - quiet)
                        } else {
                            nextIn = Self.thinkingCueInterval
                        }
                        nextThinkingCueAt = Date().addingTimeInterval(nextIn)
                    }
                }
            }
            guard !speaking, !inTurn else { return }
            // Which modes let silence decide the send, and when, lives on
            // MicMode itself (see endpoints(micArmed:)).
            guard config.micMode.endpoints(micArmed: micArmed) else {
                // Gated close-flush: send once the recognizer has delivered
                // the tail of the pre-close audio, or when it has clearly
                // gone quiet, or at a hard ceiling.
                if let closeAt = micClosePendingAt {
                    let sinceClose = Date().timeIntervalSince(closeAt)
                    let sinceTranscript = Date().timeIntervalSince(lastTranscriptEventAt)
                    // Tail flushed: a post-close final followed by a quiet beat.
                    let tailSettled = lastFinalAt > closeAt && sinceTranscript > 0.35
                    // Already settled before the close: the last final predates
                    // the press, no voice was heard after it, and no volatile
                    // is pending — nothing is still buffered in the recognizer.
                    let preSettled = lastFinalAt <= closeAt && volatileText.isEmpty
                        && lastVoiceAt <= lastFinalAt && sinceClose > 0.6
                    // Recognizer went quiet without finalizing (its output can
                    // simply stop mid-utterance, field trace): don't hold the
                    // user's send hostage — promote what we have; a straggler
                    // final later runs the gated-tail repair.
                    let tailQuiet = sinceClose > 0.8 && sinceTranscript > 1.5
                    if tailSettled {
                        flushGatedSend(reason: "tail settled \(String(format: "%.2f", sinceClose))s after close")
                    } else if preSettled {
                        flushGatedSend(reason: "pre-settled before close")
                    } else if tailQuiet {
                        flushGatedSend(reason: "recognizer quiet \(String(format: "%.2f", sinceClose))s after close")
                    } else if sinceClose > 4.5 {
                        flushGatedSend(reason: "ceiling (\(String(format: "%.2f", sinceClose))s after close)")
                    }
                }
                return
            }
            // A send is armed and settling: the endpoint already fired and the
            // words are waiting out the quiet window. Nothing below it runs
            // while it is armed — re-evaluating the endpoint every tick would
            // re-arm it and push its own deadline out forever.
            //
            // Only CHANGED TRANSCRIPT TEXT disarms, which is exactly what
            // `lastActivity` tracks. Energy must not: room noise that keeps
            // tripping the threshold would hold a finished sentence for as
            // long as it kept tripping. turnDone/spokenEnd also move
            // lastActivity, but neither can reach here while this is armed —
            // the guard above returns during a turn, and every path that
            // starts one disarms first — so "speech resumed" is the only
            // reason a disarm can name.
            if let armedAt = sendPendingAt {
                let waited = Date().timeIntervalSince(armedAt)
                if lastActivity > armedAt {
                    disarmSettle("speech resumed after \(String(format: "%.2f", waited))s")
                } else if waited >= config.sendSettleSeconds {
                    flushSettledSend(reason: "\(String(format: "%.2f", waited))s quiet")
                }
                return
            }
            // End-of-speech = BOTH silence signals agreeing, not either one.
            // max() let whichever signal was stuck-idle fire the send: on a
            // quiet mic the energy threshold never trips, voiceIdle grows
            // straight through the utterance, and sends fired 60ms after a
            // final (field trace). Requiring agreement makes a stuck-idle
            // signal harmless — it simply defers to the other.
            // Energy's veto has a horizon, though: while the recognizer has
            // produced text recently, the sound energy hears is corroborated
            // as speech and the veto holds through recognizer stalls (bursty
            // volatile delivery freezes 3-4s mid-speech, field trace). Once
            // NO text has changed for voiceTrustSeconds, whatever keeps
            // tripping the threshold isn't producing words — presume
            // non-speech room noise and release the send rather than hold
            // accumulated finals hostage forever. Uninformative energy
            // (never tripped, or flagged by calibration) never vetoes.
            let textIdle = Date().timeIntervalSince(lastActivity)
            let voiceIdle = lastVoiceAt == Date.distantPast
                ? Double.infinity : Date().timeIntervalSince(lastVoiceAt)
            let voiceQuiet = voiceIdle > requiredPauseSeconds()
            let voiceOverruled = textIdle > Self.voiceTrustSeconds
            let vStr = voiceIdle == .infinity ? "inf" : String(format: "%.2f", voiceIdle)
            guard textIdle > requiredPauseSeconds(),
                  !energyInformative || voiceQuiet || voiceOverruled else {
                // Something is accumulated but the endpoint is holding —
                // log why (rate-limited) so "it didn't send" is diagnosable
                // from the trace, not guesses.
                if !finals.isEmpty || !volatileText.isEmpty,
                   Date().timeIntervalSince(lastHoldLogAt) > 2.0 {
                    lastHoldLogAt = Date()
                    log("endpoint hold [tIdle=\(String(format: "%.2f", textIdle)) vIdle=\(vStr) thr=\(fmt4(currentVoiceThreshold()))/\(thresholdMode()) fin=\(finals.count) vol=\(volatileText.isEmpty ? 0 : 1)]")
                }
                return
            }
            guard !finals.isEmpty || !volatileText.isEmpty else { return }
            let via = !energyInformative ? "textonly" : (voiceQuiet ? "both" : "overrule")
            let fire = "endpoint fire [tIdle=\(String(format: "%.2f", textIdle)) vIdle=\(vStr) thr=\(fmt4(currentVoiceThreshold()))/\(thresholdMode()) via=\(via)]"
            // Everything above this line is untouched endpoint DETECTION —
            // pauseSeconds, the two-signal AND, voiceTrustSeconds and
            // calibration all decide exactly what they decided before. Only
            // the handoff moves: the endpoint arms the send, and the tick
            // above flushes it once the room has stayed quiet.
            //
            // The hanging volatile is deliberately NOT promoted at arm.
            // Promoting early puts words into `finals` that the recognizer
            // re-delivers as a final DURING the window, which would make the
            // dedup gate load-bearing instead of the backstop it is;
            // flushSettledSend promotes at the moment of the send instead.
            if config.sendSettleSeconds > 0 {
                sendPendingAt = Date()
                log("\(fire) → settle arm [\(String(format: "%.2f", config.sendSettleSeconds))s]")
                return
            }
            log(fire)
            if !volatileText.isEmpty {
                // Promote the hanging volatile through the dedup gate (a raw
                // append here welded duplicates in, per the field trace).
                log("PROMOTE volatile at endpoint: \(String(volatileText.prefix(60)))")
                appendFinalDeduped(volatileText)
                volatileText = ""
            }
            guard let taken = takeUtterance() else { return }
            sendUtterance(taken.utterance, segments: taken.segments)

        case .forceSend:
            guard !inTurn, !speaking else { return }
            disarmSettle("force send")
            // Explicit gesture: send everything now, volatile included —
            // through the dedup gate, without waiting for finalization.
            if !volatileText.isEmpty {
                appendFinalDeduped(volatileText)
                volatileText = ""
            }
            guard let taken = takeUtterance() else { return }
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
                micArmed ? closeMicAndSend() : openMic()
            }

        case .micRelease:
            if config.micMode.isHoldToTalk, micArmed { closeMicAndSend() }

        case .micToggle:
            guard config.micMode.isGated else { return }
            micArmed ? closeMicAndSend() : openMic()

        case .userText(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            // Typed "yes"/"no" answers a pending prompt too (no echo risk here).
            if let ask = pendingApprovals.first, let answer = PermissionVoiceAnswer.parse(trimmed) {
                resolve(ask, decision: answer.decision, via: "typed")
                return
            }
            // Typed text feeds the same send path as finalized speech: it
            // merges with any pending finals, and repairs an eager send the
            // same way resumed speech would. Typing is an explicit gesture,
            // so it sends now rather than waiting out a settle window that
            // speech armed.
            disarmSettle("typed")
            if speaking || inTurn {
                if isContinuation() {
                    continueUtterance(cause: "typed")
                } else {
                    bargeIn(cause: "typed")
                }
            }
            volatileText = ""
            finals.append(trimmed)
            if let taken = takeUtterance() {
                sendUtterance(taken.utterance, segments: taken.segments)
            }

        case .claudeBlockDone:
            if inTurn, epoch.current() == turnEpoch {
                let rest = replyBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                replyBuffer = ""
                if !rest.isEmpty {
                    speak(rest, as: .reply, epoch: turnEpoch)
                }
            }

        case .claudeToolUse(let name):
            if inTurn {
                appendTurnsIfNeeded()
                appendNotice("[\(name)…]")
            }

        case .permissionAsk(let ask):
            // Already granted forever: answer immediately and say so in the
            // transcript, so an auto-approval is never invisible.
            if alwaysAllowed.contains(ask.toolName) {
                claude?.respond(permission: ask.requestID, allow: true)
                log("perm auto-allow \(ask.toolName)")
                appendTurnsIfNeeded()
                appendNotice("[\(ask.friendlyName) — allowed automatically]")
                return
            }
            pendingApprovals.append(ask)
            if config.auditoryCues { Earcons.play(.approval(.requested)) }
            // Only the first pending ask is announced: a burst of parallel
            // tool calls must not turn into a burst of speech, and an ask
            // queued behind the one on screen must not restart the hold
            // already counting for it. (That re-arm now lives in
            // speakAnnouncement, which runs when the question is actually
            // queued rather than merely started.)
            if pendingApprovals.count == 1 {
                announce(ask)
            }

        case .permissionCancelled(let requestID):
            // The CLI withdrew the ask (its turn was interrupted). Drop it —
            // responding to a withdrawn id is a no-op on its side anyway.
            pendingApprovals.removeAll { $0.requestID == requestID }
            // Its narration goes with it. Nothing else would stop it: this
            // path can empty pendingApprovals, and denyPendingApprovals —
            // the only other cancel site, including at teardown — returns
            // early when the list is already empty.
            cancelNarration(for: requestID)
            rearmApprovalHoldCue()

        case .permissionDecision(let requestID, let decision):
            // A stale id (double click, a card the CLI already withdrew) is
            // simply not found — never an error.
            guard let ask = pendingApprovals.first(where: { $0.requestID == requestID }) else {
                log("perm decision for unknown id [\(requestID.prefix(8))] ignored")
                return
            }
            resolve(ask, decision: decision, via: "ui")

        case .claudeDelta(let text):
            guard inTurn else { return }
            appendTurnsIfNeeded()
            if let id = currentAssistantTurnID { transcriptLog.appendText(text, to: id) }
            guard epoch.current() == turnEpoch else { return }
            replyBuffer += text
            for sentence in extractSentences(from: &replyBuffer) {
                speak(sentence, as: .reply, epoch: turnEpoch)
            }

        case .claudeTurnDone(let isError, let message):
            // Our own interrupt() comes back as a turnDone err=true. If a
            // continuation already re-sent by the time the ack arrives, this
            // event describes the CANCELLED turn — swallowing it is the only
            // correct move (acting on it painted a phantom error notice and
            // cleared inTurn under the live turn, field trace).
            if isError, pendingInterruptAcks > 0 {
                pendingInterruptAcks -= 1
                log("interrupt ack consumed (\(pendingInterruptAcks) still pending)")
                return
            }
            if inTurn {
                if isError {
                    appendTurnsIfNeeded()
                    markAssistantTurnComplete()
                    appendNotice("claude error: \(message ?? "(turn aborted)")")
                } else {
                    if epoch.current() == turnEpoch {
                        let rest = replyBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !rest.isEmpty {
                            speak(rest, as: .reply, epoch: turnEpoch)
                        }
                    }
                    markAssistantTurnComplete()
                }
            }
            inTurn = false
            replyBuffer = ""
            // lastSentUtterance deliberately survives turn completion: the
            // reply audio may still be synthesizing/queued, and speech that
            // resumes before any of it is heard reclaims the utterance as a
            // continuation (isContinuation gates on turnAudioFinishedCount).
            lastActivity = Date()
            cueIfSpeechFinished()
            if running, !speaking { status = .listening }

        case .claudeReady(let session, let model):
            // Arrives on every init event: resume keeps the same id, a fresh
            // session delivers a new one.
            claudeSessionID = session
            if let model { activeModel = model }

        case .claudeFailed(let reason):
            failAndStop("claude process died: \(reason)")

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
            switch Earcons.stopWorking() {
            case .cut: log("think cue cut (reply starting)")
            case .alreadyFinished: log("think cue clear (ended before the reply)")
            case .none: break
            }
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
            // A cancelled sentence must not re-arm the tail at all: the only
            // thing that bumps the epoch mid-playback is interruptPlayback(),
            // which drops the mute deliberately, and this event lands just
            // after it — re-arming here silently undid that decision.
            if !cancelled {
                speechMuteUntil = answerExpected
                    ? .distantPast
                    : Date().addingTimeInterval(Self.speechMuteTailSeconds)
            }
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
                nextApprovalHoldCueAt = Date().addingTimeInterval(Self.approvalHoldCueLeadIn)
            }
            // A cancelled sentence was not heard — crediting it disabled
            // legitimate continuations (audited).
            if !cancelled {
                turnAudioFinishedCount += 1
                cueIfSpeechFinished()
            }
            lastActivity = Date()
            // Echo is only possible if the mic was actually live during
            // playback — in gated modes with the gate shut there is nothing
            // to cool down (the cooldown was erasing gated-mode speech).
            if !aecActive, micArmed {
                echoCooldownUntil = Date().addingTimeInterval(2.0)
            }
            if running { status = inTurn ? .thinking : .listening }

        case .appNote(let line):
            log("app  \(line)")
        }
    }

    // MARK: mic gate (push-to-talk / toggle, barge-in mute)

    /// The ONLY writer of the mic gate. Two independent reasons can hold it
    /// shut and both have to be honored at once: `micArmed` (the user's mic
    /// mode) and the barge-in-off mute (reply audio is playing, so the mic
    /// must not hear the assistant's own voice). Writing `micGate` directly
    /// anywhere else silently drops whichever reason the writer forgot.
    private func refreshMicGate() {
        let muted = bargeInMode.pausesMicWhileSpeaking
            && (speaking || Date() < speechMuteUntil)
        if muted != speechMuted {
            log("mic \(muted ? "MUTED (barge-in off, audio playing)" : "unmuted (audio over)")")
            speechMuted = muted
        }
        let open = micArmed && !muted
        micGate.set(open)
        micOpen = open
    }

    private func openMic() {
        guard !micArmed else { return }
        micArmed = true
        // Reopening cancels a pending close-flush — the user is talking
        // again, so their words merge into one utterance instead of racing a
        // timer (the audited un-cancellable 600ms fuse).
        micClosePendingAt = nil
        disarmSettle("mic open")
        log("mic OPEN (\(config.micMode.rawValue))")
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
        lastActivity = Date()
        if running, !speaking { status = .listening }
    }

    private func closeMicAndSend() {
        guard micArmed else { return }
        micArmed = false
        // Toggle mode endpoints while the mic is armed, so a close can land
        // mid-window. Hand the words to the gated close-flush below rather
        // than stacking a settle deadline on top of a gated one.
        disarmSettle("mic close")
        refreshMicGate()
        log("mic CLOSED — waiting for the recognizer tail, then send")
        // The recognizer lags the audio by seconds; the gate now feeds it
        // silence so it can flush what it already heard. The tick loop sends
        // once a post-close final has settled, or at the ceiling.
        micClosePendingAt = Date()
    }

    /// Sends everything accumulated for a gated-mode close. Runs from the
    /// tick loop only when no turn is in flight, so the send can't be lost.
    private func flushGatedSend(reason: String) {
        micClosePendingAt = nil
        disarmSettle("gated flush")
        log("gated flush [\(reason)]")
        if !volatileText.isEmpty {
            appendFinalDeduped(volatileText)
            volatileText = ""
        }
        guard let taken = takeUtterance() else { return }
        sendUtterance(taken.utterance, segments: taken.segments)
    }

    /// Sends an utterance that has waited out its settle window. Mirrors
    /// `flushGatedSend`: same tick loop, same "no turn in flight" guarantee,
    /// same late promotion of the volatile through the dedup gate.
    private func flushSettledSend(reason: String) {
        sendPendingAt = nil
        log("settle flush [\(reason)]")
        if !volatileText.isEmpty {
            appendFinalDeduped(volatileText)
            volatileText = ""
        }
        guard let taken = takeUtterance() else { return }
        sendUtterance(taken.utterance, segments: taken.segments)
    }

    /// Cancels a pending settled send, leaving the words accumulated. Silent
    /// when nothing was armed, so every explicit-send path can call it
    /// unconditionally without writing a line into the trace.
    private func disarmSettle(_ reason: String) {
        guard sendPendingAt != nil else { return }
        sendPendingAt = nil
        log("settle disarm [\(reason)]")
    }

    /// Short conversational acknowledgments, matched on normalized text.
    /// Heard while a reply is playing or pending they are the user following
    /// along — never an interruption, never message content. "no" is absent
    /// deliberately: disagreement is a legitimate barge-in.
    private static let backchannels: Set<String> = [
        "mmhmm", "mmhm", "mhm", "mhmm", "hmm", "hm", "mm", "mmm", "uhhuh",
        "uhhum", "uhuh", "aha", "ah", "ahh", "oh", "ooh", "yeah", "yep",
        "yes", "yup", "ya", "ok", "okay", "right", "sure", "isee", "gotit",
        "cool", "nice", "alright", "exactly", "true", "interesting", "wow",
    ]

    private static func isBackchannel(_ text: String) -> Bool {
        backchannels.contains(dedupNormalize(text))
    }

    // MARK: end-of-speech signal calibration

    /// How long energy may veto the send after the last text change. Within
    /// this window, threshold trips are treated as the user's voice (the
    /// recognizer corroborated speech recently — it just delivers volatiles
    /// in bursts with multi-second freezes). Beyond it, trips with no words
    /// to show for them are presumed non-speech room noise, and the send is
    /// released: noise costs bounded latency, never starvation (the "never
    /// sends under game audio" field symptom).
    private static let voiceTrustSeconds = 6.0

    private func currentVoiceThreshold() -> Float {
        calibratedThreshold ?? max(noiseFloor * 3, 0.004)
    }

    /// "cal" = calibrated from observed speech, "leg" = legacy absolute
    /// formula (not enough speech sampled yet), "off" = energy declared
    /// uninformative (speech indistinguishable from the floor on this input).
    private func thresholdMode() -> String {
        energyInformative ? (calibratedThreshold != nil ? "cal" : "leg") : "off"
    }

    /// Re-derives the voice threshold from observed speech levels: the
    /// geometric mean of the noise floor and the speech median sits
    /// proportionally between them however quiet the mic is. (The fixed
    /// 0.004 minimum sat ABOVE this user's speech, so energy never tripped
    /// while they talked.) When speech is indistinguishable from the floor,
    /// the energy signal is declared uninformative and endpointing runs on
    /// text idle alone until the picture changes.
    private func recalibrateVoiceThreshold() {
        guard speechLevels.count >= 60 else { return }
        let median = speechLevels.sorted()[speechLevels.count / 2]
        let informative = median > noiseFloor * 2
        let flipped = informative != energyInformative
        energyInformative = informative
        guard informative else {
            calibratedThreshold = nil
            if flipped {
                lastLoggedThreshold = -1
                log("CALIBRATE energy uninformative (speechMedian=\(fmt4(median)) floor=\(fmt4(noiseFloor))) — text-idle endpointing only")
            }
            return
        }
        let threshold = max(sqrt(noiseFloor * median), noiseFloor * 1.5)
        calibratedThreshold = threshold
        if flipped || lastLoggedThreshold <= 0 || threshold > lastLoggedThreshold * 1.25
            || threshold < lastLoggedThreshold * 0.8 {
            lastLoggedThreshold = threshold
            log("CALIBRATE thr=\(fmt4(threshold)) floor=\(fmt4(noiseFloor)) speechMedian=\(fmt4(median)) n=\(speechLevels.count)")
        }
    }

    private static func percentile(_ sorted: [Float], _ p: Double) -> Float {
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
    }

    private func fmt4(_ value: Float) -> String {
        String(format: "%.4f", value)
    }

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
        guard endOfSpeechCuePending, !inTurn, !speaking,
              turnAudioFinishedCount > 0,
              turnAudioFinishedCount >= turnSentenceCount else { return }
        endOfSpeechCuePending = false
        if config.auditoryCues { Earcons.play(.turn(.replyDone)) }
    }

    private func interruptPlayback() {
        _ = epoch.bump()
        player?.stop()
        speaking = false
        endOfSpeechCuePending = false
        replyBuffer = ""
        // The reply is over as far as the mic is concerned: drop the tail so
        // the user is heard immediately, not 0.4s from now. (Every caller
        // here is an explicit gesture or a barge-in — the user is talking.)
        speechMuteUntil = .distantPast
        refreshMicGate()
    }

    private func bargeIn(cause: String) {
        log("BARGE-IN [spk=\(speaking ? 1 : 0) turn=\(inTurn ? 1 : 0)] via=\(cause)")
        interruptPlayback()
        // Deny first, THEN interrupt: a parked ask holds the turn open, so
        // the interrupt alone would not end it. Verified against the CLI —
        // the subprocess survives this pair and the next turn works.
        denyPendingApprovals(
            reason: "barge-in", message: "Interrupted by the user.", note: "interrupted"
        )
        if inTurn {
            claude?.interrupt()
            pendingInterruptAcks += 1
            inTurn = false
        }
        lastSentUtterance = ""
        lastSentFinals.removeAll()
        markAssistantTurnComplete()
        appendNotice("[interrupted]")
        if running { status = .listening }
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
        !lastSentUtterance.isEmpty
            && turnAudioFinishedCount == 0
            && Date().timeIntervalSince(turnStartedAt) < config.newThoughtSeconds
    }

    private func continueUtterance(cause: String) {
        log("CONTINUE [restoring \(lastSentFinals.count) segments, turn=\(inTurn ? 1 : 0)] via=\(cause)")
        // The reclaimed words are about to grow: any window armed for the
        // previous shape of the utterance is stale, and the endpoint will
        // arm a fresh one when the user stops again.
        disarmSettle("continuation")
        interruptPlayback()
        denyPendingApprovals(
            reason: "continuation", message: "Interrupted by the user.", note: "interrupted"
        )
        if inTurn {
            claude?.interrupt()
            pendingInterruptAcks += 1
        }
        inTurn = false
        // Restore the original finalized segments (not the joined string) so
        // the recognizer's extended re-emission of the last segment still
        // matches the dedup's prefix check instead of duplicating words.
        finals = lastSentFinals.isEmpty ? [lastSentUtterance] : lastSentFinals
        // Put the reclaimed words straight back on the preview line — waiting
        // for the next transcript event leaves a visible flicker gap.
        partialText = lastSentUtterance
        lastSentUtterance = ""
        lastSentFinals.removeAll()
        // Invisible repair: since no reply audio was heard (isContinuation
        // guarantees it), both the cancelled send's bubble AND the partial
        // reply bubble come out — the merged re-send replaces them wholesale.
        if let id = currentUserTurnID { transcriptLog.remove(id: id) }
        currentUserTurnID = nil
        if let id = currentAssistantTurnID { transcriptLog.remove(id: id) }
        currentAssistantTurnID = nil
        turnsAppended = false
        if running { status = .listening }
    }

    /// The silence needed before the accumulated speech is sent, scaled by how
    /// finished the utterance sounds: a trailing connective or filler word
    /// ("and", "uh", "you know", a comma) means the speaker is collecting
    /// their thoughts, so wait much longer; no terminal punctuation waits a
    /// little longer; a completed sentence sends at the configured pause.
    /// Smart pause DISABLED at the user's request (2026-08-25): the linguistic
    /// endpointing delayed sends noticeably for their speaking style while the
    /// transcription-stall bug was being chased. Flip to true to re-enable.
    private static let smartPauseEnabled = false

    private func requiredPauseSeconds() -> Double {
        guard Self.smartPauseEnabled else { return config.pauseSeconds }
        let text = finals.joined(separator: " ").trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty else { return config.pauseSeconds }
        if text.hasSuffix(",") { return min(config.pauseSeconds * 3, 2.5) }
        let stripped = text.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?…"))
        // Connectives and fillers only. Common words that legitimately end
        // sentences ("that", "is", "the", …) must NOT be here — they delayed
        // every send for speakers whose sentences end plainly.
        let danglers = [
            "and", "but", "or", "so", "because", "like", "uh", "um", "eh",
            "you know", "i mean", "kind of", "sort of", "also",
            "if", "when", "could you", "can you",
        ]
        if danglers.contains(where: { stripped == $0 || stripped.hasSuffix(" " + $0) }) {
            return min(config.pauseSeconds * 3, 2.5)
        }
        if text.hasSuffix(".") || text.hasSuffix("!") || text.hasSuffix("?") {
            return config.pauseSeconds
        }
        return min(config.pauseSeconds * 2, 1.8)
    }

    // Only finalized text is ever sent. Volatile text is display-only: the
    // recognizer will re-deliver that same audio as a final shortly after,
    // so sending it would duplicate the words when a continuation merges.
    private func takeUtterance() -> (utterance: String, segments: [String])? {
        let segments = finals
        let utterance = segments.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        finals.removeAll()
        return utterance.isEmpty ? nil : (utterance, segments)
    }

    private func sendUtterance(_ utterance: String, segments: [String]) {
        log("SEND \(String(utterance.prefix(80)))")
        if config.auditoryCues { Earcons.play(.turn(.sent)) }
        inTurn = true
        turnEpoch = epoch.current()
        replyBuffer = ""
        lastSentUtterance = utterance
        lastSentFinals = segments
        turnStartedAt = Date()
        turnSentenceCount = 0
        turnAudioFinishedCount = 0
        endOfSpeechCuePending = true
        turnsAppended = false
        currentAssistantTurnID = nil
        partialText = ""
        // The user's bubble appears the moment the send happens; a
        // continuation that cancels this send removes it again (unless the
        // reply had already surfaced, where the seam gets a notice instead).
        let userID = UUID()
        currentUserTurnID = userID
        transcriptLog.append(ChatTurn(id: userID, role: .user, text: utterance, isComplete: true))
        if running { status = .thinking }
        claude?.send(utterance)
    }

    /// Appends the empty assistant turn the first time the reply produces
    /// output, so a turn that never answers (cancelled by a continuation)
    /// leaves no empty bubble.
    private func appendTurnsIfNeeded() {
        guard !turnsAppended else { return }
        turnsAppended = true
        let assistantID = UUID()
        currentAssistantTurnID = assistantID
        transcriptLog.append(ChatTurn(id: assistantID, role: .assistant, text: "", isComplete: false))
    }

    private func markAssistantTurnComplete() {
        if let id = currentAssistantTurnID { transcriptLog.markComplete(id: id) }
        currentAssistantTurnID = nil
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
        sentenceBuilder?.yield(SpeechRequest(
            text: cleanForSpeech(text), type: type, voice: voice, epoch: queuedEpoch
        ))
        turnSentenceCount += 1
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

    private func appendNotice(_ text: String) {
        transcriptLog.append(ChatTurn(id: UUID(), role: .notice, text: text, isComplete: true))
    }

    // MARK: tool-permission approvals

    /// Starts the approval announcement. The narrator gets a bounded head
    /// start to turn the tool's argument into speakable words; whatever it
    /// has by the deadline — possibly nothing — is what gets spoken.
    private func announce(_ ask: PermissionAsk) {
        cancelNarration()
        // ApprovalNarrator is an actor, so the child tasks can hold it
        // directly instead of hopping back through the engine for it.
        let narrator = self.narrator
        narration = (ask.requestID, Task { [weak self] in
            let object = await Self.narrate(ask, with: narrator)
            await self?.speakAnnouncement(for: ask, object: object)
        })
    }

    /// Drops the in-flight narration. `requestID` cancels only the narration
    /// belonging to that ask; nil cancels whatever is running.
    private func cancelNarration(for requestID: String? = nil) {
        guard let narration else { return }
        if let requestID, narration.requestID != requestID { return }
        narration.task.cancel()
        self.narration = nil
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
    /// recognizer cannot feed it back to us as an answer.
    private func speakAnnouncement(for ask: PermissionAsk, object: String?) {
        // The narrator's head start is time the user can act in: a spoken
        // "yes", a click, a withdrawn request and a barge-in all land through
        // the same actor. Asking about an ask that is no longer the one in
        // front of the user is worse than not asking at all.
        guard pendingApprovals.first?.requestID == ask.requestID else {
            log("perm narrate dropped (ask gone) [\(ask.requestID.prefix(8))]")
            return
        }
        let line = ask.spokenAnnouncement(object: object)
        log("perm narrate \(object == nil ? "template" : "model") \(line)")
        announcementEcho = (Self.dedupNormalize(line), Date().addingTimeInterval(6))
        // Current epoch, NOT turnEpoch: the ask can outlive the epoch its
        // turn started in, and a stale epoch would silently drop the audio.
        // Read HERE and not when the ask arrived — the narrator's head start
        // is long enough for an interruption to bump it in between.
        speak(line, as: .announcement, epoch: epoch.current())
        // The hold cue's lead-in is measured from the QUESTION, not from the
        // ask landing (see approvalHoldCueLeadIn). With the narrator's head
        // start in between the two, re-arming at arrival would start the
        // count up to a deadline early and drop the ping onto the
        // announcement it is supposed to wait behind.
        rearmApprovalHoldCue()
    }

    private func isOwnAnnouncementEcho(_ text: String) -> Bool {
        guard let echo = announcementEcho, Date() < echo.until else { return false }
        let candidate = Self.dedupNormalize(text)
        return !candidate.isEmpty && echo.normalized.contains(candidate)
    }

    /// Answers one ask and records what happened. `allowAlways` also grows
    /// the in-session rule set, so the same tool stops prompting immediately
    /// — the app persists it in parallel for the next session.
    private func resolve(_ ask: PermissionAsk, decision: PermissionDecision, via: String) {
        // Before the respond() round trip: eyes-free, the confirmation is the
        // answer landing, and it has to follow the user's "yes" immediately
        // enough to read as a response to it. Approved and denied are
        // deliberately different sounds — "did it register" and "which way
        // did it go" are the same question when you can't see the card.
        if config.auditoryCues {
            Earcons.play(.approval(decision.isAllow ? .granted : .denied))
        }
        pendingApprovals.removeAll { $0.requestID == ask.requestID }
        rearmApprovalHoldCue()
        if decision == .allowAlways { alwaysAllowed.insert(ask.toolName) }
        claude?.respond(
            permission: ask.requestID,
            allow: decision.isAllow,
            message: decision.isAllow ? nil : "The user denied this tool."
        )
        log("perm \(decision.rawValue) \(ask.toolName) via=\(via)")
        appendTurnsIfNeeded()
        appendNotice("[\(ask.friendlyName) — \(decision.displayName.lowercased())]")
        // The next queued ask (parallel tool calls) gets its own announcement.
        if let next = pendingApprovals.first { announce(next) }
    }

    /// Refuses everything still parked, so the subprocess is never left
    /// waiting — and a resumed session has no dangling tool_use. Used by
    /// barge-in, continuation repair, and teardown.
    ///
    /// `note` is nil only at teardown, where the transcript is about to be
    /// settled and a trailing notice would be noise. Everywhere else the
    /// user must be able to see that their interruption also refused a tool
    /// — a silently-dropped prompt looks like the app forgot the question.
    private func denyPendingApprovals(reason: String, message: String, note: String?) {
        guard !pendingApprovals.isEmpty else { return }
        log("perm deny-all (\(reason)) n=\(pendingApprovals.count)")
        // Once for the batch, not per ask, and on exactly the condition the
        // visible note uses: an interruption that also refused a tool must
        // not be silent, but teardown (note == nil) has no one left to tell.
        if note != nil, config.auditoryCues { Earcons.play(.approval(.denied)) }
        for ask in pendingApprovals {
            claude?.respond(permission: ask.requestID, allow: false, message: message)
            if let note { appendNotice("[\(ask.friendlyName) — denied (\(note))]") }
        }
        pendingApprovals.removeAll()
        rearmApprovalHoldCue()
        announcementEcho = nil
        // Nothing is left to announce. speakAnnouncement would refuse anyway
        // (its ask is gone), but a model call still running for a question
        // no one will be asked is pure waste.
        cancelNarration()
    }

    /// Single writer for the hold-cue schedule, following `refreshMicGate`'s
    /// rule: every change to `pendingApprovals` comes through here, so the
    /// cue cannot outlive the ask it belongs to. Each newly-parked ask gets
    /// its own budget — it is its own unanswered question.
    private func rearmApprovalHoldCue() {
        approvalHoldCuesPlayed = 0
        guard !pendingApprovals.isEmpty else {
            nextApprovalHoldCueAt = .distantFuture
            approvalHoldCueUntil = .distantPast
            return
        }
        nextApprovalHoldCueAt = Date().addingTimeInterval(Self.approvalHoldCueLeadIn)
        approvalHoldCueUntil = Date().addingTimeInterval(Self.approvalHoldCueWindow)
    }

    private func failAndStop(_ message: String) {
        if config.auditoryCues { Earcons.play(.session(.failure)) }
        stopInternal()
        status = .failed(message)
    }
}

/// Reads a wav file fully and converts it to `format` so it can be scheduled
/// on a player whose connection format never changes after engine start.
private func convertWavToBuffer(at url: URL, format: AVAudioFormat) -> AVAudioPCMBuffer? {
    guard let file = try? AVAudioFile(forReading: url), file.length > 0,
          let source = AVAudioPCMBuffer(
              pcmFormat: file.processingFormat,
              frameCapacity: AVAudioFrameCount(file.length)
          ),
          (try? file.read(into: source)) != nil
    else { return nil }
    if file.processingFormat == format { return source }
    guard let converter = AVAudioConverter(from: file.processingFormat, to: format) else { return nil }
    let ratio = format.sampleRate / file.processingFormat.sampleRate
    let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 16
    guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
    var fed = false
    var convError: NSError?
    converter.convert(to: converted, error: &convError) { _, outStatus in
        if fed {
            outStatus.pointee = .endOfStream
            return nil
        }
        fed = true
        outStatus.pointee = .haveData
        return source
    }
    guard convError == nil, converted.frameLength > 0 else { return nil }
    return converted
}

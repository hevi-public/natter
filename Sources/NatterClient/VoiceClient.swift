import Foundation
import NatterAudio
import NatterCues
import NatterProtocol
import NatterSpeech
import NatterSupport
import NatterTrace
import NatterUtterance
import NatterVoiceGate

// VoiceClient — the client side of the split (plan §1.1, §1.4, §3 Phase 6.2).
//
// It owns what §1.4 assigns to the client: the audio graph and the recognizer
// behind their protocols, the TTS pipeline and the interruption epoch, the voice
// gate and its calibration, the mic gate's policy, the utterance assembler, the
// cue player and both schedulers, the tick watchdog and heartbeat, the reply
// chunker, and the continuation / barge-in / end-of-speech-cue decisions that
// are judgements about what the USER has heard.
//
// THREE things about its shape:
//
// 1. A `final class` the engine actor owns and calls SYNCHRONOUSLY from
//    `handle`, not an actor. Plan §1.6 has `actor VoiceClient` with its own
//    merged event loop, and that is what 6.3 builds — but the engine's single
//    event loop must remain the only serialization point until then, because two
//    loops during the PR that moves the fields would make every ordering
//    question a race rather than a line of code. ADR 0003's rule for the pivot
//    is the same rule: both halves on one executor, direct calls, no awaits.
//
// 2. Every step returns `[ClientEffect]`. The flight recorder is the host's (one
//    shared recorder at 6.3) and the conversation is the server's, so the two
//    things a client step must be able to cause — a trace line and a server
//    event — come back as values in order. See `ClientEffect`.
//
// 3. It takes `now` everywhere and holds a clock only for the places that used
//    to read `clock.now` inside a moved block. Same rule as the reducers.
//
// Since PR 6.3 it also owns the two cases 6.2 had to leave behind — `.transcript`
// and `.userText` — and its own view of the conversation:
//
// 4. The CLASSIFICATION of a spoken or typed answer is here, because the client
//    owns the utterance: a "yes" has to be recognised before it can become a
//    barge-in or ordinary speech, which is one event with no room for a round
//    trip. `ApprovalVoiceAnswer.parse` and `AnnouncementEcho` moved to
//    NatterSupport for exactly this (ADR 0010's amendment of 2026-09-13). What
//    the client CANNOT do is decide that the answer counts: it hands the host an
//    `.approvalAnswer` effect, the host sends `ClientMessage.approvalDecision`,
//    and the server accepts `via: .voice` only from the audio-lease holder.
//
// 5. `ClientProjection` — the transcript, the parked asks and `stateCore` reduced
//    from the wire — is held here and is what the host's frame is built from
//    (§B.7). 6.2 kept it as a shadow beside the legacy state; the lag that made
//    the shadow unreliable is gone now that the link hands envelopes over
//    synchronously, so this is the source of truth for what the app shows.
public final class VoiceClient {
    // MARK: configuration

    /// The per-device half of the config (§1.4). PR 6.2 declared this as "the
    /// subset of `ClientAudioConfig` the moved code reads … 7.4 still owns the
    /// persisted split"; PR 7.4b IS that split, so the subset and the real type
    /// are one thing again and this is its name at the call sites.
    ///
    /// Declaration: `ClientAudioConfig.swift`.
    public typealias Config = ClientAudioConfig

    /// What the mic tap, the device-change observer and the TTS pipeline yield
    /// into. The host supplies them from its event-stream continuation, so each
    /// closure captures a `Sendable` continuation and never the actor (L1/G1).
    public struct Hooks: Sendable {
        public var onLevel: @Sendable (Float) -> Void
        public var onAudioConfigChanged: @Sendable () -> Void
        public var onSpokenStart: @Sendable () -> Void
        public var onSpokenEnd: @Sendable (Bool, SpeechType) -> Void
        /// natter#49: a sentence the audio graph purged before a frame of it
        /// was rendered, and which nobody cancelled. It comes back through the
        /// event stream rather than straight into `recovery` because the
        /// pipeline's playback stage is a detached task and this client's state
        /// is only ever touched from the host's one event loop (L1/G1).
        /// `wasReplay` is false for the first drop and true when the single
        /// replay dropped too — at which point the sentence is reported unheard.
        public var onPlaybackDropped: @Sendable (Bool) -> Void
        /// natter#49: the playback stage's replay circuit breaker has opened.
        /// Fires at most once per session.
        public var onReplayDisabled: @Sendable (Int) -> Void

        public init(
            onLevel: @escaping @Sendable (Float) -> Void,
            onAudioConfigChanged: @escaping @Sendable () -> Void,
            onSpokenStart: @escaping @Sendable () -> Void,
            onSpokenEnd: @escaping @Sendable (Bool, SpeechType) -> Void,
            onPlaybackDropped: @escaping @Sendable (Bool) -> Void = { _ in },
            onReplayDisabled: @escaping @Sendable (Int) -> Void = { _ in }
        ) {
            self.onLevel = onLevel
            self.onAudioConfigChanged = onAudioConfigChanged
            self.onSpokenStart = onSpokenStart
            self.onSpokenEnd = onSpokenEnd
            self.onPlaybackDropped = onPlaybackDropped
            self.onReplayDisabled = onReplayDisabled
        }
    }

    /// Probe seam, in the same spirit as `NATTER_NO_NARRATOR`: one factor
    /// scaling every thinking-cue duration in `CueTimings` (see `scaled(by:)`
    /// there for which ones, and why the rest are left alone), so a script can
    /// compress the whole ladder and still be testing its shape.
    ///
    /// It exists because the escalation is 45 seconds into an UNBROKEN think,
    /// and no probe can summon that from a live model on demand. Measured while
    /// building it: asking for `sleep 60` gets the command backgrounded and the
    /// turn ENDED at 14.7 s — correct behaviour, and useless as a fixture;
    /// asking harder just reached for tools that needed approval, which
    /// suppresses this cue by design. Waiting on real agent latency would make
    /// the probe slow and flaky forever.
    ///
    /// 1.0 in every real session. Only the escalation ladder is run scaled — the
    /// "an ordinary turn stays silent" contract is checked at true timings, since
    /// that one is about the real numbers being right.
    public static let thinkingCueScale: Double = {
        guard let raw = ProcessEnvironment.thinkingCueScale, let value = Double(raw), value > 0
        else { return 1.0 }
        return value
    }()

    /// The scale applied once, at composition time, to the values that carry
    /// their own reasoning in `CueTimings`.
    private static let cueTimings = CueTimings.production.scaled(by: thinkingCueScale)

    private let config: Config
    private let clock: any EngineClock
    private let cues: any CuePlayer

    // MARK: the conversation, as this client knows it

    /// Reduced from the `ServerMessage`s the link delivers; what the host's frame
    /// is built from since PR 6.3 (see `ClientProjection`).
    private let projection: ClientProjection
    /// The window over the announcement THIS client spoke, so our own voice coming
    /// back through the microphone cannot answer our own question (natter#81, ADR
    /// 0010 §3 — "the client's own announcement-echo window remains as defence in
    /// depth"). Opened by `speak` for an `.announcement`, which is the only place a
    /// line is handed to the pipeline, so it cannot be forgotten at a call site.
    /// The server's `ApprovalQueue` holds one over the line it COMPOSED; both are
    /// `NatterSupport.AnnouncementEcho`, one implementation.
    private var announcementEcho = AnnouncementEcho()

    // MARK: devices (nil while stopped)

    /// The audio graph, the recognizer and the synthesizer behind their PR 0.6
    /// protocols. The host builds them (`PipelineBackends` stays in the legacy
    /// target: `.live`'s harness factory is a SERVER concern and a client module
    /// may not import NatterAgent) and hands them over here.
    public private(set) var audio: (any AudioBackend)?
    public private(set) var speech: (any SpeechSource)?
    private var synthesizer: (any Synthesizer)?
    private var speechPipeline: SpeechPipeline?
    /// Whether voice processing actually engaged, not merely was requested.
    public private(set) var aecActive = false

    // MARK: interruption

    /// Interruption epoch: bumping it invalidates every queued/playing sentence.
    public let epoch = Epoch()

    // MARK: the mic

    /// Mic gate for push-to-talk / toggle: when closed, the tap drops buffers
    /// before STT and level metering (read on the audio thread, flipped here).
    /// Always open in `.open` mode.
    ///
    /// TWO independent reasons close it, combined in `refreshMicGate()`:
    /// `micArmed` (the user's mic mode) and `speechMuted` (barge-in off, reply
    /// audio playing). Never write the gate directly — the other reason would be
    /// silently dropped.
    private let micGate = GateFlag(open: true)
    private var micGatePolicy = MicGatePolicy()
    /// Mirror of the gate, for the talk button. Can lag the gate without any
    /// effect on whether the mic is actually live.
    public private(set) var micOpen = true { didSet { viewVersion &+= 1 } }

    // MARK: speech in

    /// Noise floor / speech-sample calibration and the two-signal endpoint
    /// arbiter (NatterVoiceGate, PR 3.3).
    private var voiceGate = VoiceGate()
    /// Finals/volatile/lastActivity/lastSentUtterance/lastSentFinals
    /// (NatterUtterance, PR 3.2).
    private var assembler: UtteranceAssembler
    /// Without echo cancellation, transcripts of the bot's own voice keep
    /// arriving for a while after playback ends (recognition lags the audio).
    private var echoCooldownUntil = Date.distantPast
    /// Set when a gated-mode close requested a send. The tick flushes it once the
    /// recognizer's tail has settled (or a ceiling passes) — a state-checked flush
    /// instead of the audited fire-and-forget 600 ms timer that couldn't be
    /// cancelled by a reopen and was silently dropped whenever a turn happened to
    /// be in flight.
    private var micClosePendingAt: Date?
    private var lastTranscriptEventAt = Date.distantPast
    private var lastFinalAt = Date.distantPast

    // MARK: speech out

    private var speaking = false
    /// Recognized speech preview: finalized segments plus the volatile tail.
    public private(set) var partialText = "" { didSet { viewVersion &+= 1 } }
    /// The sentence buffer the chunker consumes. Client-side by §1.4
    /// ("`replyBuffer`, sentence extraction → `SentenceChunker` on
    /// `replyDelta`/`replyBlockDone` | C"), which is also where the wire puts it.
    private var replyBuffer = ""
    /// Lazily resolved announcement voice (see `voice(for:)`). Config is fixed for
    /// a client's lifetime, so one resolution is enough.
    private var announcementVoice: String?
    private var announcementVoiceResolved = false

    // MARK: cues

    private var approvalHoldCue = ApprovalHoldCueScheduler(timings: VoiceClient.cueTimings)
    private var thinkingCue = ThinkingCueScheduler(timings: VoiceClient.cueTimings)

    // MARK: policy

    // INV-AUDIORECOVERY-single-writer: see
    // docs/invariants/INV-AUDIORECOVERY-single-writer.md — this is the only
    // instance and `driveAudioRecovery` is its only caller.
    /// The recovery episode's state machine (`NatterAudio`, ADR 0014). Inert
    /// until `handleAudioConfigChange` notes a change.
    private var recovery = AudioRecoveryPolicy()

    /// Cleared for the rest of the session when the pipeline's replay breaker
    /// trips: a drop signal that has been wrong three times running does not
    /// get to drive graph recovery either. `reset()` restores it with the
    /// policy, since a new session gets a new graph and a fresh judgement.
    private var dropSignalTrusted = true

    /// Live barge-in policy. Seeded from `config.bargeIn` and then owned here: the
    /// app flips it mid-session through `setBargeIn`, without the engine rebuild a
    /// config change would cost. (Same seed-only contract as
    /// `alwaysAllowedTools`.)
    public private(set) var bargeInMode: BargeInMode { didSet { viewVersion &+= 1 } }

    // MARK: watchdog

    private var tickCount = 0
    /// Event-loop latency watchdog: ticks arrive every 250 ms, so a large gap
    /// between consecutive tick *handlings* means the MainActor was blocked
    /// (observed in the field: a 13.5 s stall queued every event, then burst).
    private var lastTickAt = Date.distantPast
    private var lastHoldLogAt = Date.distantPast
    private var lastLagLogAt = Date.distantPast
    /// Rate limit for "the mic said something and barge-in off dropped it" — one
    /// line per couple of seconds is enough to diagnose "it stopped hearing me"
    /// without burying the trace under a noisy room.
    private var lastBargeOffLogAt = Date.distantPast

    // MARK: UI

    /// Bumped by every change to a fact `ClientViewState` carries. The host
    /// compares it in `flushSnapshotIfDirty`, exactly as it does
    /// `SessionServer.stateVersion` — one counter per owner, instead of a `didSet`
    /// reaching into another object's dirty flag.
    public private(set) var viewVersion: UInt64 = 0

    public init(
        config: Config,
        clock: any EngineClock,
        cues: any CuePlayer,
        restoredPendingSpeech: String? = nil,
        restoredTranscript: [ChatTurn] = []
    ) {
        self.config = config
        self.clock = clock
        self.cues = cues
        // Seeded with the restored rows AND their identities: the `snapshot` that
        // arrives when this client subscribes is those same rows coming back, so the
        // fold recognises them and the app's stored record is not re-identified.
        projection = ClientProjection(restored: restoredTranscript)
        bargeInMode = config.bargeIn
        assembler = UtteranceAssembler(now: clock.now)
        if let pending = restoredPendingSpeech {
            assembler.finals = [pending]   // property observers do not fire in init;
            partialText = pending          // the VM seed carries the same values.
        }
    }

    // MARK: - reading, for the host's frame

    public var isSpeaking: Bool { speaking }
    /// The client's view of the conversation — every server-derived field of one
    /// frame (§B.7). `version` is the dirty signal, like `viewVersion` for the
    /// device facts.
    public var transcript: [ChatTurn] { projection.turns }
    public var transcriptRevision: UInt64 { projection.transcriptRevision }
    public var structureRevision: UInt64 { projection.structureRevision }
    public var pendingApprovals: [PermissionAsk] { projection.pendingApprovals }
    public var hasPendingApprovals: Bool { projection.pendingApprovalCount > 0 }
    public var claudeSessionID: String? { projection.claudeSessionID }
    public var activeModel: String? { projection.activeModel }
    public var conversationPhase: ConversationPhase? { projection.conversationPhase }
    public var projectionVersion: UInt64 { projection.version }
    public var projectionCursor: Seq? { projection.cursor }

    /// One envelope off the link, folded into the view. Called by the host inside
    /// the same `handle` that produced it — the whole point of the synchronous link
    /// (ADR 0003): the frame published at the end of an event already describes that
    /// event.
    public func receive(_ envelope: ServerEnvelope) {
        projection.apply(envelope)
    }

    /// Report-only, and the host calls it in DEBUG only: does the wire describe the
    /// conversation the server holds? See `ClientProjection.divergence`.
    public func projectionDivergence(
        transcript: [ChatTurn], pendingApprovals: [PermissionAsk]
    ) -> String? {
        projection.divergence(transcript: transcript, pendingApprovals: pendingApprovals)
    }

    /// How many finalized segments are accumulated — the `fin=` field of the `stt`
    /// trace line, which the host writes.
    public var finalsCount: Int { assembler.finals.count }
    /// Recognized-but-unsent speech (finalized segments plus the volatile tail).
    public var pendingSpeechText: String? { assembler.pendingSpeechText }
    public var speechEpoch: Int { epoch.current() }

    // MARK: - lifecycle

    /// The mic's starting state. Push-to-talk / toggle sessions start gated shut —
    /// the user opens the mic per utterance; open mode listens from the start.
    public func armMicForStart() -> [ClientEffect] {
        micGatePolicy.micArmed = !config.micMode.isGated
        var effects = refreshMicGate()
        if config.micMode.isGated {
            effects.append(.log("mic mode \(config.micMode.rawValue): starting gated"))
        }
        if bargeInMode != .full { effects.append(.log("barge-in \(bargeInMode.rawValue)")) }
        return effects
    }

    /// Builds the graph and wires the tap. `configure` reports whether voice
    /// processing engaged; the two trace lines are built here so the bytes are
    /// unchanged and the backend still never logs.
    public func attach(
        audio: any AudioBackend, speech: any SpeechSource, hooks: Hooks
    ) throws -> [ClientEffect] {
        let report = try audio.configure(echoCancellation: config.echoCancellation)
        self.audio = audio
        self.speech = speech
        self.hooks = hooks
        var effects: [ClientEffect] = []
        if let failure = report.aecFailure { effects.append(.log("AEC enable FAILED: \(failure)")) }
        aecActive = report.aecActive
        // The trace previously carried only aecRequested (the config), never
        // whether voice processing actually engaged.
        effects.append(.log(
            "aec active=\(aecActive ? 1 : 0) requested=\(config.echoCancellation ? 1 : 0)"))
        try installMicTap()
        // A default-device change stops the graph (why, and what it did to
        // transcription in the field: AVAudioBackend.observeConfigurationChanges);
        // it is handled on the host's own loop like every other event.
        audio.observeConfigurationChanges(hooks.onAudioConfigChanged)
        return effects
    }

    private var hooks: Hooks?

    public func startAudio() throws { try audio?.start() }

    /// Installs (or reinstalls) the mic tap for the input node's CURRENT format —
    /// the tap itself is the backend's (moved verbatim in PR 0.6); this wires its
    /// two outputs to the host's event stream (levels) and the recognizer
    /// (converted buffers). Called at startup and again after an audio
    /// configuration change, when the format may differ.
    private func installMicTap() throws {
        guard let audio, let speech, let hooks else {
            throw CLIError("installMicTap called before pipeline setup")
        }
        try audio.installMicTap(
            gate: micGate,
            analyzerFormat: speech.analyzerFormat,
            onLevel: hooks.onLevel,
            onBuffer: { speech.feed($0) })
    }

    /// TTS pipeline: sentences → (generate wav) → wavs → (play). Two stages so
    /// the next sentence is synthesized while the current one plays. Returns its
    /// tasks so the host folds them into the same cancellation sweep as its pumps.
    public func startSpeechPipeline(
        synthesizer: any Synthesizer, hooks: Hooks
    ) -> [Task<Void, Never>] {
        guard let audio else { return [] }
        self.synthesizer = synthesizer
        let (pipeline, tasks) = SpeechPipeline.start(
            synthesizer: synthesizer,
            epoch: epoch,
            playbackFormat: audio.playbackFormat,
            convert: { wav, format in convertWavToBuffer(at: wav, format: format) },
            play: { buffer, isCurrent in await audio.play(buffer, whileCurrent: isCurrent) },
            onSpokenStart: hooks.onSpokenStart,
            onSpokenEnd: hooks.onSpokenEnd,
            onPlaybackDropped: hooks.onPlaybackDropped,
            awaitPlaybackReady: Self.playbackReadiness(of: audio),
            onReplayDisabled: hooks.onReplayDisabled)
        speechPipeline = pipeline
        return tasks
    }

    /// How long a dropped sentence waits for the audio graph to come back
    /// before its replay is abandoned: 2.5 s. Sized against
    /// `AudioRecoveryPolicy`'s settle (0.5 s) plus one rung's verify window
    /// (1.5 s), so the cheap rung of the ladder has a chance to land; waiting
    /// for the whole ladder would hold a sentence past the point where
    /// replaying it still makes sense in the conversation.
    /// Expressed as a count of 100 ms polls — the same granularity the playback
    /// wait loop itself uses.
    static let playbackReadySteps = 25

    /// The readiness half of natter#49's replay, built here because
    /// `NatterSpeech` may not import `NatterAudio` and so cannot ask a backend
    /// anything (`Sources/NatterSpeech/README.md`).
    ///
    /// "Alive" is `outputRenderCount` moving, and nothing else. The mixer
    /// renders every cycle the output pulls it, silence included, so the
    /// counter advancing is the one available claim that the OUTPUT half is
    /// being driven again — and it is the same signal
    /// `INV-AUDIORECOVERY-single-writer` already rests on, rather than a second
    /// notion of health that could disagree with the policy's. `isRunning`
    /// deliberately plays no part: it reports true on the dead graph this whole
    /// change is about (ADR 0014).
    ///
    /// Captures the backend and nothing else — no `self`, so it is safe to call
    /// from the pipeline's detached playback task.
    static func playbackReadiness(of audio: any AudioBackend) -> @Sendable () async -> Bool {
        {
            let baseline = audio.outputRenderCount
            for _ in 0..<playbackReadySteps {
                try? await Task.sleep(for: .milliseconds(100))
                if audio.outputRenderCount > baseline { return true }
            }
            return false
        }
    }

    /// The client half of a dropped sentence (natter#49). The policy owns what
    /// it means; this only stamps it and hands it over, which keeps
    /// `INV-AUDIORECOVERY-single-writer` intact — the drop is evidence, not a
    /// second thing that may start an attempt.
    public func playbackDropped(wasReplay: Bool) -> [ClientEffect] {
        guard let audio else { return [] }
        // Recorded either way, acted on only while the signal is trusted. Once
        // the pipeline's breaker has tripped, the drops are more likely to be
        // the detector misreading a healthy graph than a graph that needs
        // rebuilding — and feeding them on would churn the ladder to `.failed`
        // for as long as the session lasts, putting a red capsule and a
        // "stop and restart" notice in front of a user whose audio is fine.
        // Evidence preserved, action stopped (ADR 0014).
        if dropSignalTrusted {
            recovery.notePlaybackDropped(
                now: clock.now, counters: AudioRecoveryPolicy.Counters(reading: audio))
        }
        return [.record(.audioPlaybackDropped(replay: wasReplay))]
    }

    /// The playback stage has stopped replaying dropped sentences (natter#49).
    /// Two things happen: the trip is recorded, and `dropSignalTrusted` is
    /// cleared for the rest of the session.
    ///
    /// The trip is never handed to `AudioRecoveryPolicy` as an input — it is a
    /// fact about our confidence in the detector, not about the graph. It is
    /// what CLOSES the gate on the drops that follow: those are still recorded,
    /// because the trace has to stay truthful about what the user did not hear,
    /// but they no longer open or extend a recovery episode. Evidence
    /// preserved, action stopped — see `playbackDropped(wasReplay:)` for why
    /// the alternative (keep feeding them) is worse than a less actionable
    /// trace.
    public func replayDisabled(afterDrops: Int) -> [ClientEffect] {
        dropSignalTrusted = false
        return [.record(.audioReplayDisabled(afterDrops: afterDrops))]
    }

    /// The "pipeline is up" cue. Deliberately here and not in `openMic()`: a
    /// gated-mode unmute happens per utterance and must stay silent.
    public func playReadyCue() {
        if config.auditoryCues { cues.play(.session(.ready)) }
    }

    public func playFailureCue() {
        if config.auditoryCues { cues.play(.session(.failure)) }
    }

    /// A stall whose ticks never resumed before stop would otherwise leave no
    /// trace (the watchdog logs on the NEXT tick, which never came).
    public func stallLineAtStop() -> [ClientEffect] {
        guard lastTickAt != Date.distantPast else { return [] }
        let gap = clock.now.timeIntervalSince(lastTickAt)
        guard gap > 1.5 else { return [] }
        return [.log("EVENT LOOP STALL \(String(format: "%.1f", gap))s at stop (ticks never resumed)")]
    }

    /// Stops everything that makes or consumes sound, in the order
    /// `ChatEngine.stopInternal` has always used.
    public func stopDevices() {
        _ = epoch.bump()
        audio?.stopPlayback()
        // Tap removal, the configuration-change observer and the graph stop.
        audio?.stop()
        speech?.stop()
        speechPipeline?.finish()
    }

    /// Separate from `stopDevices` because its position is load-bearing: the
    /// synthesizer is shut down AFTER the agent has been answered and killed, so a
    /// reply still being generated is not the thing that delays the deny-all.
    public func shutdownSynthesizer() { synthesizer?.shutdown() }

    /// Everything else `stopInternal` resets, in its order.
    public func reset() {
        speechPipeline = nil
        synthesizer = nil
        audio = nil
        speech = nil
        hooks = nil
        speaking = false
        approvalHoldCue.reset()
        thinkingCue.reset()
        assembler.finals.removeAll()
        assembler.volatileText = ""
        replyBuffer = ""
        assembler.lastSentUtterance = ""
        assembler.lastSentFinals.removeAll()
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
        micClosePendingAt = nil
        lastTranscriptEventAt = .distantPast
        lastFinalAt = .distantPast
        lastTickAt = .distantPast
        lastHoldLogAt = .distantPast
        lastBargeOffLogAt = .distantPast
        announcementEcho.clear()
        // A new session gets a new episode: whatever rung the last one died on
        // says nothing about the graph the next `attach` builds.
        recovery = AudioRecoveryPolicy()
        dropSignalTrusted = true
        // `projection` is deliberately NOT reset. It is this client's view of the
        // CONVERSATION, which outlives the pipeline exactly as the server's
        // `TranscriptLog` does (`stopInternal` never cleared that either): `stop()`
        // returns this transcript, and a restart re-subscribes and is handed a
        // snapshot of the same rows, which keeps their identities. Clearing it here
        // would hand the app an empty conversation to persist.
    }

    /// The client's view of the conversation, emptied — a different conversation, not
    /// a restart of this one. Nothing in the package calls it yet (the app builds a
    /// new engine per conversation); it exists because `reset()` deliberately does
    /// not, and the distinction should be nameable.
    public func forgetConversation() { projection.reset() }

    /// The client half of a device/route change. Since natter#49 it only NOTES
    /// the change: the burst has to settle before anything is attempted, and the
    /// attempt is the tick's to make (ADR 0014). Nothing here restarts anything,
    /// and nothing here claims recovery — the calibration reset and the
    /// `.session(.recovered)` cue moved behind the verified verdict in
    /// `perform(_:audio:)`, because until #49 they fired after any restart that
    /// did not throw, which is every dead transition.
    public func handleAudioConfigChange() -> [ClientEffect] {
        guard let audio else { return [] }
        recovery.noteConfigChange(
            now: clock.now, counters: AudioRecoveryPolicy.Counters(reading: audio))
        return [.record(.audioConfigChanged)]
    }

    /// The recovery episode's heartbeat, called once per tick and nowhere else.
    ///
    /// `running` is the host's: a `stop()` mid-episode must not spend another
    /// rung on a graph that is being torn down, and `reset()` puts a fresh
    /// policy back for the next session.
    private func driveAudioRecovery(running: Bool) -> [ClientEffect] {
        guard running, let audio else { return [] }
        return perform(
            recovery.tick(now: clock.now, counters: AudioRecoveryPolicy.Counters(reading: audio)),
            audio: audio)
    }

    /// Carries out the policy's actions and feeds each outcome straight back, so
    /// a throw escalates within the same tick instead of waiting out a
    /// verification window with nothing to verify. Recursive for exactly that
    /// reason, and bounded by the ladder's length.
    private func perform(
        _ actions: [AudioRecoveryPolicy.Action], audio: any AudioBackend
    ) -> [ClientEffect] {
        var effects: [ClientEffect] = []
        for action in actions {
            switch action {
            case .attempt(let strategy, let attempt):
                effects.append(.record(.audioRecoveryAttempt(
                    strategy: strategy.traceName, attempt: attempt + 1)))
                effects.append(contentsOf: perform(
                    strategy, attempt: attempt, audio: audio))
            case .recovered(let strategy, let attempt):
                effects.append(.record(.audioRecovered(
                    strategy: strategy.traceName, attempt: attempt + 1,
                    inputRate: audio.inputSampleRate)))
                // A different input device measures differently — the collected
                // speech samples and threshold no longer describe this mic. Behind
                // the verdict since natter#49: on a dead graph there is nothing to
                // recalibrate against, and the cue would be a lie.
                voiceGate.resetCalibration()
                effects.append(.log("calibration reset (input device changed)"))
                if config.auditoryCues { cues.play(.session(.recovered)) }
            case .failed(let attempts):
                effects.append(.record(.audioRecoveryFailed(attempts: attempts)))
                // Three surfaces, none of them audible through the dead graph: the
                // typed event, a transcript row that says what to DO, and the red
                // capsule `.fail` produces (ADR 0014).
                effects.append(.notice(
                    "Audio stopped working after the device changed, and \(attempts) "
                    + "attempts to recover it failed. Stop the session and start it "
                    + "again to use the new device."))
                effects.append(.fail(
                    "audio device changed and did not recover after \(attempts) attempts"))
            }
        }
        return effects
    }

    /// One rung. The outcome goes back to the policy before anything else
    /// happens, because a throw means the next rung is due NOW.
    private func perform(
        _ strategy: AudioRecoveryStrategy, attempt: Int, audio: any AudioBackend
    ) -> [ClientEffect] {
        var effects: [ClientEffect] = []
        let result: AudioRecoveryPolicy.AttemptResult
        do {
            switch strategy {
            case .restart:
                _ = try audio.restartAfterConfigChange()
            case .rebuild:
                // A rebuilt graph re-enables voice processing on a NEW input
                // node, so whether AEC came back has to be re-read: it gates
                // the energy barge-in path.
                aecActive = try audio.rebuildAfterConfigChange().aecActive
            }
            result = .succeeded
        } catch {
            // Typed, not prose (CONVENTIONS.md §5): a thrown rung escalates in
            // the same tick, so without this the trace would show two attempts
            // back to back and no reason for either.
            effects.append(.record(.audioRecoveryAttemptFailed(
                strategy: strategy.traceName, attempt: attempt + 1,
                error: error.localizedDescription)))
            result = .threw
        }
        effects.append(contentsOf: perform(
            recovery.noteAttemptResult(
                result, now: clock.now,
                counters: AudioRecoveryPolicy.Counters(reading: audio)),
            audio: audio))
        return effects
    }

    // MARK: - the mic gate

    /// The ONLY writer of the mic gate. Two independent reasons can hold it shut
    /// and both have to be honored at once: `micArmed` (the user's mic mode) and
    /// the barge-in-off mute (reply audio is playing, so the mic must not hear the
    /// assistant's own voice). Writing `micGate` directly anywhere else silently
    /// drops whichever reason the writer forgot.
    public func refreshMicGate() -> [ClientEffect] {
        var effects: [ClientEffect] = []
        for action in micGatePolicy.refresh(
            pausesMicWhileSpeaking: bargeInMode.pausesMicWhileSpeaking,
            speaking: speaking, now: clock.now) {
            switch action {
            case .setGate(let open):
                micGate.set(open)
                micOpen = open
            case .log(let line):
                effects.append(.log(line))
            }
        }
        return effects
    }

    public var micArmed: Bool { micGatePolicy.micArmed }
    /// Is the user's mode gated AND the gate currently shut by them?
    public var isGatedAndClosed: Bool { config.micMode.isGated && !micGatePolicy.micArmed }

    /// Push-to-talk press / toggle open. The barge-in or continuation it implies
    /// comes back as an effect, because only the conversation can carry it out.
    public func openMic(facts: TurnFacts) -> [ClientEffect] {
        guard let actions = micGatePolicy.openMic(micModeLabel: config.micMode.rawValue) else {
            return []
        }
        // Reopening cancels a pending close-flush — the user is talking again, so
        // their words merge into one utterance instead of racing a timer (the
        // audited un-cancellable 600 ms fuse).
        micClosePendingAt = nil
        var effects: [ClientEffect] = []
        for case .log(let line) in actions { effects.append(.log(line)) }
        // Pressing to talk over a playing/pending reply is an interrupt — or a
        // continuation when nothing of the reply has been heard yet.
        if speaking || facts.inTurn || isContinuation(facts: facts) {
            effects.append(isContinuation(facts: facts)
                ? .continuation(cause: "mic press") : .bargeIn(cause: "mic press"))
        }
        // Everything else has to happen AFTER that interrupt, which is the host's
        // to carry out — see `ClientEffect.finishOpeningMic`.
        effects.append(.finishOpeningMic)
        return effects
    }

    /// The tail of `openMic`, run once the interrupt it asked for has happened.
    public func finishOpeningMic() -> [ClientEffect] {
        // A barge-in clears the playback mute, and the gate has to reflect both
        // that and the arming `openMic` did.
        let effects = refreshMicGate()
        // Fresh utterance boundary for the silence bookkeeping.
        assembler.lastActivity = clock.now
        // The published status used to be an effect here (`.status(.listening)` when
        // not speaking). It is composed now — `speaking` is false by the time this
        // runs, because the interrupt this tail is deferred behind has happened, and
        // the conversation's phase is the server's half (`ClientStatus`).
        return effects
    }

    /// Closes the mic and arms the gated flush. `refreshMicGate()` runs BEFORE
    /// this method's own log line, exactly as before: a "mic MUTED/unmuted" line
    /// (if any) precedes "mic CLOSED" in the trace.
    public func closeMicAndSend() -> [ClientEffect] {
        guard let actions = micGatePolicy.closeMic() else { return [] }
        var effects = refreshMicGate()
        for case .log(let line) in actions { effects.append(.log(line)) }
        // The recognizer lags the audio by seconds; the gate now feeds it silence
        // so it can flush what it already heard. The tick sends once a post-close
        // final has settled, or at the ceiling.
        micClosePendingAt = clock.now
        return effects
    }

    public func micPress(facts: TurnFacts) -> [ClientEffect] {
        switch config.micMode {
        case .open: return []
        case .pushToTalk: return openMic(facts: facts)
        case .toggle: return micGatePolicy.micArmed ? closeMicAndSend() : openMic(facts: facts)
        }
    }

    public func micRelease() -> [ClientEffect] {
        guard config.micMode.isHoldToTalk, micGatePolicy.micArmed else { return [] }
        return closeMicAndSend()
    }

    public func micToggle(facts: TurnFacts) -> [ClientEffect] {
        guard config.micMode.isGated else { return [] }
        return micGatePolicy.micArmed ? closeMicAndSend() : openMic(facts: facts)
    }

    public func setBargeIn(_ mode: BargeInMode) -> [ClientEffect] {
        guard mode != bargeInMode else { return [] }
        var effects: [ClientEffect] = [.log("barge-in \(bargeInMode.rawValue) -> \(mode.rawValue)")]
        bargeInMode = mode
        // Takes effect on the reply already playing: switching to .off shuts the
        // mic now, switching away reopens it now.
        effects.append(contentsOf: refreshMicGate())
        return effects
    }

    // MARK: - recognized speech

    public func noteTranscriptArrived(isFinal: Bool) {
        lastTranscriptEventAt = clock.now
        if isFinal { lastFinalAt = clock.now }
    }

    /// Likely echo of the bot's own voice trailing the reply: the caller drops the
    /// EVENT only. (The old code wiped finals wholesale, erasing accumulated user
    /// speech — audited data loss.)
    public func isEchoCooldown() -> Bool { !aecActive && clock.now < echoCooldownUntil }

    /// A parked approval's answer consumed the utterance.
    public func clearAccumulatedSpeech() {
        assembler.finals.removeAll()
        assembler.volatileText = ""
        partialText = ""
    }

    public func isBackchannel(_ text: String) -> Bool {
        UtteranceAssembler.isBackchannel(text)
    }

    public func isGatedTailDuplicate(_ text: String) -> Bool {
        assembler.isGatedTailDuplicate(text)
    }

    /// Arms the gated flush for a tail that will become a follow-up send.
    public func armGatedFlush(reset: Bool) {
        micClosePendingAt = reset ? clock.now : (micClosePendingAt ?? clock.now)
    }

    /// Barge-in off: while the assistant has the floor the mic cannot interrupt
    /// it, reclaim it, OR accumulate. One line per couple of seconds.
    public func bargeInOffLine(text: String, facts: TurnFacts) -> ClientEffect? {
        guard clock.now.timeIntervalSince(lastBargeOffLogAt) > 2.0 else { return nil }
        lastBargeOffLogAt = clock.now
        return .log(
            "barge-in off: mic ignored [spk=\(speaking ? 1 : 0) turn=\(facts.inTurn ? 1 : 0)]"
            + " \(String(text.prefix(40)))")
    }

    /// Finals/volatile/partial accumulation (`UtteranceAssembler.accumulate`, PR
    /// 3.2) plus the speech-sample harvesting that fires exactly when it bumped
    /// `lastActivity` off a non-final change — mirroring the original single `if`.
    public func accumulate(text: String, isFinal: Bool, facts: TurnFacts) {
        let accumulation = assembler.accumulate(
            text: text, isFinal: isFinal, inTurn: facts.inTurn, now: clock.now)
        if accumulation.activityBumped, !isFinal {
            voiceGate.harvestSpeechSample(now: clock.now)
        }
        if let preview = accumulation.partialPreview { partialText = preview }
    }

    /// Typed text feeds the same send path as finalized speech: it merges with any
    /// pending finals, and repairs an eager send the same way resumed speech would.
    public func appendTyped(_ trimmed: String) -> [ClientEffect] {
        assembler.volatileText = ""
        assembler.finals.append(trimmed)
        guard let taken = assembler.takeUtterance() else { return [] }
        return [.send(utterance: taken.utterance, segments: taken.segments, source: .typed)]
    }

    /// Explicit gesture: send everything now, volatile included — through the
    /// dedup gate, without waiting for finalization.
    public func forceSend(facts: TurnFacts) -> [ClientEffect] {
        guard !facts.inTurn, !speaking, let taken = assembler.promoteAndTake() else { return [] }
        return [.send(
            utterance: taken.utterance, segments: taken.segments,
            source: .voice(segments: taken.segments))]
    }

    // MARK: - one transcript, one typed line (PR 6.3)
    //
    // INV-INTERCEPT-order: see docs/invariants/INV-INTERCEPT-order.md
    // `ChatEngine.handle`'s `.transcript` and `.userText` cases, moved whole. The
    // interception ORDER is the behaviour and is unchanged: echo cooldown → our own
    // announcement → a spoken answer → backchannel → gated tail → barge-in-off
    // guard → the length gates → accumulation. Every `return` below is one of that
    // switch's early returns, and every log line is byte-identical (the probes read
    // them).
    //
    // Two effects come back last rather than being done here: `.accumulate` and
    // `.appendTyped`. Both have to happen AFTER the interrupt the host carries out —
    // a continuation replaces `finals` with the segments it reclaims, and the
    // reclaimed count is in the `CONTINUE` line the server writes before that — so
    // they are handed back for the host to apply in order. See `ClientEffect`.

    /// One recognizer result.
    public func transcript(text: String, isFinal: Bool, facts: TurnFacts) -> [ClientEffect] {
        noteTranscriptArrived(isFinal: isFinal)
        if isEchoCooldown() {
            // Likely echo of the bot's own voice trailing the reply: drop the EVENT
            // only. (The old code wiped finals wholesale here, erasing accumulated
            // user speech — audited data loss.)
            return []
        }
        // A pending approval owns the next short yes/no. This MUST sit above the
        // backchannel guard ("yes", "ok", "sure" are all on that list and would be
        // dropped) and above the barge-in branch (its `text.count >= 4` gate
        // discards "yes" outright). Only a short, unambiguous utterance counts —
        // anything else falls through and reaches the agent as ordinary speech.
        if let intercepted = approvalAnswer(text: text, isFinal: isFinal) { return intercepted }
        // Backchannels while a reply is playing or pending ("mm-hmm", "yeah",
        // "okay") are the user following along, not an interruption and not content
        // — a field trace showed "Mm-hmm." killing playback and then getting sent as
        // its own turn.
        if isBackchannel(text), speaking || facts.inTurn || isContinuation(facts: facts) {
            return [.log(
                "backchannel ignored [spk=\(speaking ? 1 : 0) turn=\(facts.inTurn ? 1 : 0)]:"
                + " \(String(text.prefix(30)))")]
        }
        var effects: [ClientEffect] = []
        if isGatedAndClosed {
            // Tail results for PRE-close audio, arriving after the gated send (the
            // recognizer lags by seconds). These are the user's words, not new
            // input: they must never barge into or cancel a reply as if freshly
            // spoken, and they must not strand.
            if isFinal, isGatedTailDuplicate(text) {
                // Re-recognition of audio the send already covered.
                return [.log("gated tail duplicate dropped: \(String(text.prefix(40)))")]
            }
            if isContinuation(facts: facts), isFinal || text.count >= 4,
               bargeInMode.allowsSpeechInterrupt {
                // Nothing of the reply has been heard yet — reclaim the sent
                // fragment, merge the tail in, and let the close-flush re-send the
                // whole thought. With barge-in off nothing from the mic may cancel a
                // reply, so the tail falls through to the follow-up leg below
                // instead: the words still land, just after the turn ends.
                effects.append(.continuation(cause: "gated tail"))
                armGatedFlush(reset: true)
            } else if isFinal, !text.isEmpty {
                // Reply already heard (or long past): the tail becomes a follow-up
                // send once the turn is idle.
                armGatedFlush(reset: false)
            }
            // Fall through to the shared accumulation below.
        } else if speaking || facts.inTurn {
            // Barge-in off: while the assistant has the floor the mic cannot
            // interrupt it, reclaim it, OR accumulate — the whole point of the
            // switch is that a noisy room cannot reach the reply, and words kept
            // here would surface as a spurious follow-up turn the moment it ended.
            // The user waits the reply out; explicit gestures (Interrupt, talk key,
            // typing) still cut in, and a parked permission ask still owns the next
            // "yes"/"no" (handled above this branch).
            guard bargeInMode.allowsSpeechInterrupt else {
                if let line = bargeInOffLine(text: text, facts: facts) { return [line] }
                return []
            }
            // Without echo cancellation the bot hears its own voice while audio
            // plays — ignore the mic in that mode. Short fragments are ignored as
            // echo/noise everywhere.
            if speaking, !aecActive { return [] }
            guard text.count >= 4 else { return [] }
            // While the agent is silently working (tools running, nothing playing),
            // demand a longer utterance before cancelling — a cough or side remark
            // shouldn't kill a coding task mid-run.
            if facts.inTurn, !speaking, !isContinuation(facts: facts), text.count < 12 {
                return []
            }
            effects.append(interrupt(facts: facts, cause: "speech \"\(String(text.suffix(24)))\""))
        } else if isContinuation(facts: facts), text.count >= 4,
                  bargeInMode.allowsSpeechInterrupt {
            // Turn already completed but its audio hasn't reached the user yet
            // (still synthesizing / queued): resuming speech reclaims the utterance
            // the same way — the reply is discarded unheard and the merged thought
            // re-sends. Skipped with barge-in off; the words fall through to the
            // accumulation below as a fresh utterance, since the turn itself is
            // already over here.
            effects.append(.continuation(cause: "speech \"\(String(text.suffix(24)))\""))
        }
        effects.append(.accumulate(text: text, isFinal: isFinal))
        return effects
    }

    /// One typed line (the app's text field, the CLI's stdin).
    public func typed(_ text: String, facts: TurnFacts) -> [ClientEffect] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        // A typed "yes"/"no" answers a pending prompt too (no echo risk here, which
        // is why the window is not consulted).
        if let ask = projection.pendingApprovals.first,
           let answer = ApprovalVoiceAnswer.parse(trimmed) {
            return [.approvalAnswer(
                requestID: ask.requestID, decision: answer.decision, via: .typed)]
        }
        // Typed text feeds the same send path as finalized speech: it merges with
        // any pending finals, and repairs an eager send the same way resumed speech
        // would.
        var effects: [ClientEffect] = []
        if speaking || facts.inTurn {
            effects.append(interrupt(facts: facts, cause: "typed"))
        }
        effects.append(.appendTyped(trimmed))
        return effects
    }

    /// Has a parked ask just been answered out loud? nil = the utterance is not
    /// about the approval and belongs to the conversation.
    ///
    /// The client's half of ADR 0010 §3, and the two steps are in this order for a
    /// reason each: our own announcement is refused FIRST, including for volatiles
    /// (a volatile of our own voice reaching the barge-in branch would cancel the
    /// very question we are waiting on), and only a FINAL heard while we are not
    /// speaking can be an answer (a "yes" under the announcement is either the
    /// announcement or a user who cannot yet have heard the question). Whether the
    /// answer is ALLOWED is the server's: it refuses `via: .voice` from a client
    /// that does not hold the audio lease, and this client says so by handing the
    /// host an `.approvalAnswer` rather than a decision.
    private func approvalAnswer(text: String, isFinal: Bool) -> [ClientEffect]? {
        guard let ask = projection.pendingApprovals.first else { return nil }
        // INV-S81-no-decision-without-input: see docs/invariants/INV-S81-no-decision-without-input.md
        if announcementEcho.contains(text, now: clock.now) {
            // `log` only for finals: the recognizer emits a volatile per word, and
            // logging each one buried the trace (9 lines for one sentence, observed).
            return isFinal
                ? [.log("perm own-announcement echo dropped: \(String(text.prefix(40)))")]
                : []
        }
        guard isFinal, !speaking, let answer = ApprovalVoiceAnswer.parse(text) else { return nil }
        // The answer consumed the utterance — it must not also reach the agent.
        clearAccumulatedSpeech()
        return [.approvalAnswer(
            requestID: ask.requestID, decision: answer.decision, via: .voice)]
    }

    /// Barge-in or continuation, the one judgement both moved cases make.
    private func interrupt(facts: TurnFacts, cause: String) -> ClientEffect {
        isContinuation(facts: facts) ? .continuation(cause: cause) : .bargeIn(cause: cause)
    }

    // MARK: - mic level

    /// The energy path. The barge-in/continuation decision needs
    /// `isContinuation()`, which reads turn state `VoiceGate` does not own, so it
    /// stays here.
    public func micLevel(_ level: Float, facts: TurnFacts) -> [ClientEffect] {
        let outcome = voiceGate.ingest(
            level: level, now: clock.now, speaking: speaking,
            energyInterruptAllowed: bargeInMode.allowsEnergyInterrupt && aecActive)
        guard case .energyTrip(let level, let floor) = outcome else { return [] }
        let cause = "energy lvl=\(VoiceGate.fmt4(level)) floor=\(VoiceGate.fmt4(floor))"
        return [isContinuation(facts: facts)
            ? .continuation(cause: cause) : .bargeIn(cause: cause)]
    }

    // MARK: - the tick

    /// The client's spine: watchdog → mute-tail expiry → calibration → heartbeat →
    /// cue ladders → endpointing / gated flush. The ORDER is §1.4's and is
    /// preserved exactly.
    public func tick(produced: Date, running: Bool, facts: TurnFacts) -> [ClientEffect] {
        var effects: [ClientEffect] = []
        tickCount += 1
        // The produced timestamp separates the failure modes exactly: consumer lag
        // = ticks were made but sat unconsumed. Rate-limited: a stall drains its
        // whole tick backlog in one burst, and the first drained tick carries the
        // largest lag — one line per burst says everything 19 lines said.
        let consumerLag = clock.now.timeIntervalSince(produced)
        if consumerLag > 1.0, clock.now.timeIntervalSince(lastLagLogAt) > 2.0 {
            lastLagLogAt = clock.now
            effects.append(.log(
                "tick consumer lag \(String(format: "%.1f", consumerLag))s (produced but not handled)"))
        }
        if lastTickAt != Date.distantPast {
            let gap = clock.now.timeIntervalSince(lastTickAt)
            if gap > 1.5 {
                effects.append(.log(
                    "EVENT LOOP STALL \(String(format: "%.1f", gap))s (tick period is 0.25s)"))
            }
        }
        lastTickAt = clock.now
        // Audio recovery, above everything else and above the guards below: a
        // device change can land mid-reply, and an episode that waited for the
        // turn to end would be waiting on a graph that cannot finish it.
        effects.append(contentsOf: driveAudioRecovery(running: running))
        // The only thing that expires the post-playback mute tail: the last
        // spokenEnd set a deadline, and nothing else is guaranteed to fire after
        // it. Cheap and self-limiting — once the mute clears, this stops doing
        // anything.
        if micGatePolicy.speechMuted { effects.append(contentsOf: refreshMicGate()) }
        if let line = voiceGate.recalibrateVoiceThreshold() { effects.append(.log(line)) }
        // Heartbeat (~10 s): proves in traces that the event loop is alive, and
        // carries the mic-level stats calibration runs on.
        if tickCount % 40 == 0 { effects.append(.log(heartbeatLine(facts: facts))) }
        // "Still waiting on you." Sits ABOVE the guard below on purpose: a parked
        // ask holds the turn open, so `inTurn` is true the whole time the user is
        // being waited on and nothing past that guard would ever run. Rides the
        // tick rather than its own timer — every other hosting of a periodic job
        // in this app froze in the field.
        effects.append(contentsOf: apply(approvalHoldCue.tick(
            now: clock.now,
            inputs: ApprovalHoldInputs(
                hasPendingApprovals: hasPendingApprovals,
                auditoryCues: config.auditoryCues,
                speaking: speaking))))
        // "Still working." Above the guard for the same reason.
        effects.append(contentsOf: apply(thinkingCue.tick(
            now: clock.now,
            inputs: ThinkingInputs(
                running: running,
                inTurn: facts.inTurn,
                speaking: speaking,
                hasPendingApprovals: hasPendingApprovals,
                turnAudioFinishedCount: facts.audioFinishedCount,
                turnSentenceCount: facts.sentenceCount,
                lastVoiceAt: voiceGate.lastVoiceAt,
                auditoryCues: config.auditoryCues))))
        guard !speaking, !facts.inTurn else { return effects }
        // Which modes let silence decide the send, and when, lives on MicMode
        // itself (see endpoints(micArmed:)).
        guard config.micMode.endpoints(micArmed: micGatePolicy.micArmed) else {
            effects.append(contentsOf: gatedFlushIfDue())
            return effects
        }
        effects.append(contentsOf: endpoint())
        return effects
    }

    private func heartbeatLine(facts: TurnFacts) -> String {
        let vIdleStamp = voiceGate.lastVoiceAt == Date.distantPast
            ? -1 : clock.now.timeIntervalSince(voiceGate.lastVoiceAt)
        let stats = voiceGate.heartbeatStats()
        return "tick alive [spk=\(speaking ? 1 : 0) turn=\(facts.inTurn ? 1 : 0) fin=\(assembler.finals.count) vol=\(assembler.volatileText.isEmpty ? 0 : 1) tIdle=\(String(format: "%.1f", clock.now.timeIntervalSince(assembler.lastActivity))) vIdle=\(String(format: "%.1f", vIdleStamp)) floor=\(VoiceGate.fmt4(stats.floor)) lvl50=\(VoiceGate.fmt4(stats.lvl50)) lvl95=\(VoiceGate.fmt4(stats.lvl95)) thr=\(VoiceGate.fmt4(stats.threshold))/\(stats.mode) trips=\(stats.trips) spN=\(stats.speechSampleCount)]"
    }

    /// Gated close-flush: send once the recognizer has delivered the tail of the
    /// pre-close audio, or when it has clearly gone quiet, or at a hard ceiling.
    /// The decision is `VoiceGate.gatedFlushDecision`; the reason strings (with
    /// their timings) are still built here.
    private func gatedFlushIfDue() -> [ClientEffect] {
        guard let closeAt = micClosePendingAt,
              let decision = voiceGate.gatedFlushDecision(
                  now: clock.now, closeAt: closeAt,
                  lastTranscriptEventAt: lastTranscriptEventAt, lastFinalAt: lastFinalAt,
                  volatileTextEmpty: assembler.volatileText.isEmpty)
        else { return [] }
        switch decision {
        case .tailSettled(let sinceClose):
            return flushGatedSend(reason: "tail settled \(String(format: "%.2f", sinceClose))s after close")
        case .preSettled:
            return flushGatedSend(reason: "pre-settled before close")
        case .tailQuiet(let sinceClose):
            return flushGatedSend(reason: "recognizer quiet \(String(format: "%.2f", sinceClose))s after close")
        case .ceiling(let sinceClose):
            return flushGatedSend(reason: "ceiling (\(String(format: "%.2f", sinceClose))s after close)")
        }
    }

    /// Sends everything accumulated for a gated-mode close. Runs from the tick
    /// only when no turn is in flight, so the send can't be lost.
    private func flushGatedSend(reason: String) -> [ClientEffect] {
        micClosePendingAt = nil
        var effects: [ClientEffect] = [.log("gated flush [\(reason)]")]
        guard let taken = assembler.promoteAndTake() else { return effects }
        effects.append(.send(
            utterance: taken.utterance, segments: taken.segments,
            source: .voice(segments: taken.segments)))
        return effects
    }

    /// End-of-speech = BOTH silence signals agreeing, not either one
    /// (`VoiceGate.endpointDecision`, PR 3.3 — see its doc for the reasoning).
    private func endpoint() -> [ClientEffect] {
        let textIdle = clock.now.timeIntervalSince(assembler.lastActivity)
        let requiredPause = VoiceGate.requiredPauseSeconds(pauseSeconds: config.pauseSeconds)
        switch voiceGate.endpointDecision(
            now: clock.now, textIdle: textIdle, requiredPauseSeconds: requiredPause) {
        case .hold(let voiceIdle):
            // Something is accumulated but the endpoint is holding — log why
            // (rate-limited) so "it didn't send" is diagnosable from the trace.
            guard !assembler.finals.isEmpty || !assembler.volatileText.isEmpty,
                  clock.now.timeIntervalSince(lastHoldLogAt) > 2.0 else { return [] }
            lastHoldLogAt = clock.now
            let vStr = voiceIdle == .infinity ? "inf" : String(format: "%.2f", voiceIdle)
            return [.log("endpoint hold [tIdle=\(String(format: "%.2f", textIdle)) vIdle=\(vStr) thr=\(VoiceGate.fmt4(voiceGate.currentVoiceThreshold()))/\(voiceGate.thresholdMode()) fin=\(assembler.finals.count) vol=\(assembler.volatileText.isEmpty ? 0 : 1)]")]
        case .fire(let via, let voiceIdle):
            guard !assembler.finals.isEmpty || !assembler.volatileText.isEmpty else { return [] }
            let vStr = voiceIdle == .infinity ? "inf" : String(format: "%.2f", voiceIdle)
            var effects: [ClientEffect] = [
                .log("endpoint fire [tIdle=\(String(format: "%.2f", textIdle)) vIdle=\(vStr) thr=\(VoiceGate.fmt4(voiceGate.currentVoiceThreshold()))/\(voiceGate.thresholdMode()) via=\(via)]"),
            ]
            // Promote the hanging volatile through the dedup gate (a raw append
            // here welded duplicates in, per the field trace).
            guard let taken = assembler.promoteAndTake() else { return effects }
            if let promoted = taken.promotedVolatile {
                effects.append(.log("PROMOTE volatile at endpoint: \(String(promoted.prefix(60)))"))
            }
            effects.append(.send(
                utterance: taken.utterance, segments: taken.segments,
                source: .voice(segments: taken.segments)))
            return effects
        }
    }

    // MARK: - continuation and barge-in, client halves

    /// The user resumed talking right after an eager send, before the reply got
    /// anywhere — they weren't done. A resumed thought counts as a continuation of
    /// the just-sent utterance while (a) the send is recent and (b) the user hasn't
    /// HEARD a full reply sentence yet. What the agent has silently generated is
    /// irrelevant — text costs nothing to cancel; audio the user already listened
    /// to means they were answered, so their speech is a new thought.
    public func isContinuation(facts: TurnFacts) -> Bool {
        !assembler.lastSentUtterance.isEmpty
            && facts.audioFinishedCount == 0
            && clock.now.timeIntervalSince(facts.startedAt) < config.newThoughtSeconds
    }

    /// Stops playback and invalidates queued speech. Every caller is an explicit
    /// gesture or a barge-in — the user is talking NOW, not 0.4 s from now — so the
    /// mute tail is dropped rather than re-armed.
    public func interruptPlayback() -> [ClientEffect] {
        _ = epoch.bump()
        audio?.stopPlayback()
        speaking = false
        replyBuffer = ""
        micGatePolicy.speechMuteUntil = .distantPast
        return refreshMicGate()
    }

    /// The user cut the assistant off: forget what was last sent, which is the
    /// assembler's half of `bargeIn`.
    public func forgetLastSent() {
        assembler.lastSentUtterance = ""
        assembler.lastSentFinals.removeAll()
    }

    /// Restores the original finalized segments (not the joined string) so the
    /// recognizer's extended re-emission of the last segment still matches the
    /// dedup's prefix check instead of duplicating words. Puts the reclaimed words
    /// straight back on the preview line — waiting for the next transcript event
    /// leaves a visible flicker gap.
    public func restoreForContinuation() {
        partialText = assembler.restoreForContinuation()
    }

    /// How many finalized segments a continuation would restore — the trace line's
    /// number, which the conversation does not own.
    public var restorableSegmentCount: Int { assembler.lastSentFinals.count }

    /// One user turn leaves: the `.sent` cue, the assembler's record of what was
    /// sent (which is what a continuation restores) and clearing the preview line.
    public func noteSent(utterance: String, segments: [String]) {
        if config.auditoryCues { cues.play(.turn(.sent)) }
        assembler.lastSentUtterance = utterance
        assembler.lastSentFinals = segments
        partialText = ""
    }

    // MARK: - playback

    public func spokenStart() -> [ClientEffect] {
        speaking = true
        // Cut any working cue still sounding. It is 1.4 s long and was fired
        // before this sentence existed, so without this it plays underneath the
        // reply's opening words (measured).
        var effects = apply(thinkingCue.spokenStart(at: clock.now))
        // Barge-in off: the mic goes deaf for the duration, so the assistant's own
        // voice never reaches the recognizer at all.
        effects.append(contentsOf: refreshMicGate())
        // `.status(.speaking)` was an effect here until PR 6.3; `speaking == true`
        // IS that status now (`ClientStatus.compose`).
        return effects
    }

    /// `answerExpected` is the host's: an approval announcement is the ONE
    /// utterance the user is meant to answer the instant it stops, so it does not
    /// get the mute tail. (See `MicGatePolicy.noteSpokenEnd` for why a cancelled
    /// sentence must not re-arm the tail, and the engine's call site for the whole
    /// of the reasoning.)
    public func spokenEnd(
        cancelled: Bool, type: SpeechType, facts: TurnFacts
    ) -> [ClientEffect] {
        // An approval announcement is the ONE utterance the user is meant to answer
        // the instant it stops, so it does not get the mute tail — and whether an ask
        // is still parked is this client's own view since PR 6.3, not a fact handed
        // in by the host.
        let answerExpected = type == .announcement && hasPendingApprovals
        speaking = false
        micGatePolicy.noteSpokenEnd(
            cancelled: cancelled, answerExpected: answerExpected, now: clock.now)
        let effects = refreshMicGate()
        // Restart the hold cue's lead-in after anything spoken — the announcement
        // included, deliberately (see approvalHoldCueLeadIn: the question's own
        // ending is the turn signal now, and this ping is not AEC-cancelled, so at
        // the re-arm it would sound straight into the answer). `speaking` flaps per
        // SENTENCE, so the tick's `!speaking` check alone would let a tick land in
        // an inter-sentence gap.
        if hasPendingApprovals { approvalHoldCue.restartLeadIn(at: clock.now) }   // see above
        assembler.lastActivity = clock.now
        // Echo is only possible if the mic was actually live during playback — in
        // gated modes with the gate shut there is nothing to cool down (the
        // cooldown was erasing gated-mode speech).
        if !aecActive, micGatePolicy.micArmed {
            echoCooldownUntil = clock.now.addingTimeInterval(2.0)
        }
        // `.status(facts.inTurn ? .thinking : .listening)` was an effect here until
        // PR 6.3. It is the same value composed: `speaking` is false now, so the
        // conversation's phase decides, and `.working`/`.awaitingApproval` →
        // `.thinking`, `.idle` → `.listening`.
        return effects
    }

    /// The "your turn" cue: the reply is over as a whole, not just this sentence.
    /// Requires the agent to have stopped producing, every sentence it produced to
    /// have played out, and at least one to have actually been heard (a silent turn
    /// signals nothing). Called from both ends of the race — the last `spokenEnd`
    /// and `turnDone` — since either can land second; the caller's
    /// `endOfSpeechCuePending` makes it fire exactly once, and a barge-in disarms
    /// that flag in `interruptPlayback`'s caller so an interrupted reply is silent.
    ///
    /// Returns whether it fired, so the host clears the flag it owns.
    public func endOfSpeechCue(facts: TurnFacts) -> Bool {
        guard facts.endOfSpeechCuePending, !facts.inTurn, !speaking,
              facts.audioFinishedCount > 0,
              facts.audioFinishedCount >= facts.sentenceCount else { return false }
        if config.auditoryCues { cues.play(.turn(.replyDone)) }
        return true
    }

    /// The turn is over as far as the conversation is concerned: restart the
    /// silence bookkeeping (`lastSentUtterance` deliberately survives — the reply
    /// audio may still be queued, and speech that resumes before any of it is heard
    /// reclaims the utterance as a continuation).
    public func noteTurnEnded() { assembler.lastActivity = clock.now }

    // MARK: - the reply chunker

    /// Reply text the user is still listening for: append it to the sentence
    /// buffer and speak whatever complete sentences that makes.
    public func replyText(_ text: String, epoch turnEpoch: Int) -> (effects: [ClientEffect], queued: Int) {
        replyBuffer += text
        var effects: [ClientEffect] = []
        var queued = 0
        for sentence in SentenceChunker.extractSentences(from: &replyBuffer) {
            effects.append(contentsOf: speak(sentence, as: .reply, epoch: turnEpoch))
            queued += 1
        }
        return (effects, queued)
    }

    /// End of a block (or of an uninterrupted turn): speak what is left, trimmed.
    public func replyFlush(epoch turnEpoch: Int) -> (effects: [ClientEffect], queued: Int) {
        let rest = replyBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        replyBuffer = ""
        guard !rest.isEmpty else { return ([], 0) }
        return (speak(rest, as: .reply, epoch: turnEpoch), 1)
    }

    public func replyDiscard() { replyBuffer = "" }

    /// Queues one utterance for synthesis. The caller counts it, which is what
    /// keeps the end-of-speech cue's accounting from drifting from what was
    /// actually queued — including the approval announcement, which plays through
    /// the same pipeline.
    public func speak(_ text: String, as type: SpeechType, epoch queuedEpoch: Int) -> [ClientEffect] {
        let voice = self.voice(for: type)
        // Our own question, for as long as its echo may still be arriving. Here and
        // not at a call site because this is the ONE place a line reaches the
        // pipeline: a window opened anywhere else could be forgotten by the next
        // path that learns to speak an announcement (natter#81).
        if type == .announcement { announcementEcho.spoke(text, at: clock.now) }
        var effects: [ClientEffect] = []
        // Replies are ~100 sentences a session and would drown the trace; an
        // announcement is rare and its voice is the thing worth proving.
        if type != .reply {
            effects.append(.log(
                "say \(type.rawValue) voice=\(voice ?? "engine default") \(String(text.prefix(40)))"))
        }
        speechPipeline?.enqueue(SpeechRequest(
            text: SentenceChunker.cleanForSpeech(text), type: type, voice: voice,
            epoch: queuedEpoch))
        return effects
    }

    /// The voice for a speech type. `.announcement` is resolved once and cached: on
    /// the Apple engine it scans the installed system voices, and this runs on the
    /// latency-critical actor.
    private func voice(for type: SpeechType) -> String? {
        guard type != .reply else { return config.ttsVoice }
        if !announcementVoiceResolved {
            announcementVoiceResolved = true
            announcementVoice = type.voice(
                engine: config.ttsEngine, conversationVoice: config.ttsVoice)
        }
        return announcementVoice
    }

    // MARK: - cues

    /// Single writer for the hold-cue schedule, following `refreshMicGate`'s rule:
    /// every change to the parked asks comes through here, so the cue cannot
    /// outlive the ask it belongs to. Each newly-parked ask gets its own budget —
    /// it is its own unanswered question.
    public func rearmApprovalHold() {
        guard hasPendingApprovals else {
            approvalHoldCue.reset()
            return
        }
        approvalHoldCue.rearm(now: clock.now)
    }

    /// The approval state machine names the sound and this side knows which sound
    /// that is: NatterApprovals is a server module and NatterCues a client one
    /// (§1.2). Exhaustive on purpose — a new cue fails the build rather than going
    /// silent — but the `switch` is the HOST's, because the enum is the server's.
    public func playApprovalCue(_ cue: Earcons.Cue.Approval) {
        guard config.auditoryCues else { return }
        cues.play(.approval(cue))
    }

    /// Carries out what a cue scheduler decided, in order (PR 1.3).
    ///
    /// `.stopWorking` is the one action anything is decided about: only the player
    /// can see whether a cue was still sounding, so the three outcomes are traced
    /// here rather than guessed in the scheduler.
    private func apply(_ actions: [CueAction]) -> [ClientEffect] {
        var effects: [ClientEffect] = []
        for action in actions {
            switch action {
            case .play(let cue):
                cues.play(cue)
            case .stopWorking:
                switch cues.stopWorking() {
                case .cut: effects.append(.log("think cue cut (reply starting)"))
                case .alreadyFinished: effects.append(.log("think cue clear (ended before the reply)"))
                case .none: break
                }
            case .log(let line):
                effects.append(.log(line))
            }
        }
        return effects
    }
}

private extension AudioRecoveryStrategy {
    /// The name the trace carries. NatterTrace is a shared leaf and may not
    /// import NatterAudio, so the strategy crosses that seam as a string
    /// (`EventKind.audioRecoveryAttempt`).
    var traceName: String {
        switch self {
        case .restart: "restart"
        case .rebuild: "rebuild"
        }
    }
}

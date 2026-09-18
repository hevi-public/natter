import Foundation

/// The "still working" ladder as a pure state machine (plan §1.1, PR 1.3).
///
/// Moved out of `ChatEngine`'s `.tick` case with its reasoning intact: the
/// constants now live in `CueTimings`, the state in the four properties below,
/// and the decision in `tick(now:inputs:)`, which returns what to do instead of
/// doing it. Nothing here reads a clock, a config or a player, so
/// `Tests/NatterCuesTests` drives the whole 45-second escalation under a
/// `ManualClock` in no wall time — which is what `scripts/verify-thinking.sh`
/// needed a live agent and a compressed-clock env var to approximate.
///
/// There is deliberately no `enterThinking()` / `turnStarted()`: see
/// `thinkingQuietSince`. Thinking is RE-DERIVED from `inputs` on every tick and
/// can only be entered or left by the facts changing, so a forgotten call site
/// cannot leave a cue running under speech.
public struct ThinkingCueScheduler: Sendable {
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
    private let timings: CueTimings

    public init(timings: CueTimings = .production) {
        self.timings = timings
    }

    /// One 0.25 s tick. The host passes the facts it already has and applies
    /// the returned actions in order; it makes no decision of its own.
    public mutating func tick(now: Date, inputs: ThinkingInputs) -> [CueAction] {
        // Derived from the turn primitives, never from `status` — that is
        // a display value several paths write, and deriving conversation
        // state from playback instead of from the turn is exactly the bug
        // in natter#50. `inTurn` is the truth here. A parked approval is
        // excluded: it is also thinking-shaped, but it is the user who is
        // being waited on, and `.approval(.waiting)` already says so.
        let thinkingQuietly = inputs.running && inputs.inTurn && !inputs.speaking
            && !inputs.hasPendingApprovals
        guard thinkingQuietly else {
            thinkingQuietSince = .distantFuture
            nextThinkingCueAt = .distantFuture
            thinkingCuesPlayed = 0
            thinkingWentLate = false
            return []
        }
        if thinkingQuietSince == .distantFuture {
            thinkingQuietSince = now
            // `turnAudioFinishedCount` is already "has the user
            // actually heard an answer" (it bounds continuations), so
            // zero means nothing of this turn has been spoken yet and
            // `.sent` is still the most recent thing the user heard.
            let heardSomething = inputs.turnAudioFinishedCount > 0
            nextThinkingCueAt = now.addingTimeInterval(
                heardSomething ? timings.thinkingCueGrace : timings.thinkingCueFirstPing)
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
        let userSpeaking = now.timeIntervalSince(inputs.lastVoiceAt) < timings.thinkingCueVoiceHold
        // Audio for this turn is already queued and about to start.
        // `cues.play` is fire-and-forget with no handle to stop, and
        // `Blow` runs 1.4s, so a cue started in the synthesis gap keeps
        // sounding underneath the reply's opening words. `speak()` is
        // the single writer of `turnSentenceCount`, and the same
        // comparison already means "all audio played" in
        // cueIfSpeechFinished. Bounded, unlike the voice hold: see
        // thinkingCueSpeechCeiling.
        let speechImminent = inputs.turnSentenceCount > inputs.turnAudioFinishedCount
            && now.timeIntervalSince(thinkingQuietSince) < timings.thinkingCueSpeechCeiling
        guard inputs.auditoryCues, now >= nextThinkingCueAt else { return [] }
        if userSpeaking || speechImminent {
            nextThinkingCueAt = now.addingTimeInterval(timings.thinkingCueDeferRetry)
            return [.log("think cue deferred (\(userSpeaking ? "voice" : "speech queued"))")]
        }
        var actions: [CueAction] = []
        let quiet = now.timeIntervalSince(thinkingQuietSince)
        let late = quiet >= timings.thinkingCueLateAfter
        if late, !thinkingWentLate {
            // The escalation replaces this repeat rather than
            // stacking on it — two cues at once would read as
            // one unfamiliar sound, not as a change.
            thinkingWentLate = true
            actions.append(.play(.turn(.workingLate)))
            actions.append(.log("think cue late (\(String(format: "%.0f", quiet))s quiet)"))
        } else {
            actions.append(.play(.turn(.working)))
            thinkingCuesPlayed += 1
            actions.append(.log("think cue \(thinkingCuesPlayed)\(late ? " (late rhythm)" : "")"))
        }
        // The pause after the FIRST ping of a pre-speech
        // stretch is longer than the rhythm, so that ping sits
        // alone: it covers the "did it hear me?" gap without
        // committing the turn to a metronome. `max` so this can
        // only ever delay the second ping, never rush it.
        let preSpeech = inputs.turnAudioFinishedCount == 0
        let nextIn: Double
        if late {
            nextIn = timings.thinkingCueLateInterval
        } else if preSpeech, thinkingCuesPlayed == 1 {
            nextIn = max(timings.thinkingCueInterval,
                         timings.thinkingCueFirstRepeatAt - quiet)
        } else {
            nextIn = timings.thinkingCueInterval
        }
        nextThinkingCueAt = now.addingTimeInterval(nextIn)
        return actions
    }

    /// The assistant's first sentence of this stretch has started playing.
    ///
    /// Always `.stopWorking`, never conditionally: a working cue is 1.4 s long
    /// and was fired before this sentence existed, so without the cut it plays
    /// underneath the reply's opening words (measured). Whether anything was
    /// actually cut is knowledge only the player has — it alone can see
    /// `isPlaying` — so the scheduler cannot and must not guess; the host
    /// traces whichever of the three outcomes came back.
    ///
    /// Non-mutating, and that is the point: the cut changes nothing here, since
    /// the next `tick` re-derives the stretch from `speaking` anyway. A
    /// `mutating` version would invite exactly the entered-by-call design
    /// `thinkingQuietSince` argues against.
    public func spokenStart(at now: Date) -> [CueAction] {
        [.stopWorking]
    }

    /// Teardown (`ChatEngine.stopInternal`). `tick` would re-derive the same
    /// thing from `running == false`, but stop must leave no state behind that
    /// a restart could read — the engine resets every field explicitly for the
    /// same reason.
    public mutating func reset() {
        thinkingQuietSince = .distantFuture
        nextThinkingCueAt = .distantFuture
        thinkingCuesPlayed = 0
        thinkingWentLate = false
    }
}

/// Exactly the engine facts the thinking-cue block read, and nothing else —
/// enumerated from `ChatEngine.tick` rather than designed, so the move cannot
/// quietly change what the decision depends on.
public struct ThinkingInputs: Sendable {
    /// `ChatEngine.running`: a stopped engine has no stretch.
    public var running: Bool
    /// `ChatEngine.inTurn` — the truth about whose turn it is (natter#50).
    public var inTurn: Bool
    /// `ChatEngine.speaking`, which flaps per SENTENCE.
    public var speaking: Bool
    /// `!pendingApprovals.isEmpty`. A parked ask is thinking-shaped too, but
    /// there it is the user being waited on and `.approval(.waiting)` says so.
    public var hasPendingApprovals: Bool
    /// `ChatEngine.turnAudioFinishedCount`: "has the user actually heard an
    /// answer yet". Decides grace-vs-first-ping and the pre-speech rhythm.
    public var turnAudioFinishedCount: Int
    /// `ChatEngine.turnSentenceCount`: with the line above, the speech-imminent
    /// signal. `speak()` is its single writer.
    public var turnSentenceCount: Int
    /// `ChatEngine.lastVoiceAt` — the voice-activity stamp, deliberately not
    /// the `finals` / `volatileText` buffers (see `tick`).
    public var lastVoiceAt: Date
    /// `ChatEngine.config.auditoryCues`.
    public var auditoryCues: Bool

    public init(
        running: Bool,
        inTurn: Bool,
        speaking: Bool,
        hasPendingApprovals: Bool,
        turnAudioFinishedCount: Int,
        turnSentenceCount: Int,
        lastVoiceAt: Date,
        auditoryCues: Bool
    ) {
        self.running = running
        self.inTurn = inTurn
        self.speaking = speaking
        self.hasPendingApprovals = hasPendingApprovals
        self.turnAudioFinishedCount = turnAudioFinishedCount
        self.turnSentenceCount = turnSentenceCount
        self.lastVoiceAt = lastVoiceAt
        self.auditoryCues = auditoryCues
    }
}

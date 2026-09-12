import Foundation

/// Every tunable the two cue schedulers read, in one `Sendable` value.
///
/// They were twelve `private static` members of `ChatEngine` until PR 1.3
/// (ChatEngine.swift:245–261 and 302–371 on `refactor/phase-0-foundations`);
/// the rationale comments moved here with them, unchanged, because each number
/// is a by-ear field decision and the reason is the only thing that stops the
/// next person re-litigating it.
///
/// `production` is what every real session uses. `scaled(by:)` reproduces the
/// `SPEECHCHAT_THINK_CUE_SCALE` seam exactly: it multiplies the eight ladder
/// durations the engine multiplied and leaves `thinkingCueVoiceHold` and the
/// three approval-hold constants alone — see `scaled(by:)` for why each one is
/// on the side it is on. The engine still reads the env var (it is the only
/// `ProcessInfo` reader allowed outside NatterSupport for now) and passes the
/// factor in here once, at composition time.
public struct CueTimings: Sendable {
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
    public var approvalHoldCueLeadIn: Double = 1.5
    public var approvalHoldCueInterval: Double = 2.5
    public var approvalHoldCueWindow: Double = 120.0

    /// Nothing sounds until thinking has lasted this long, and the clock
    /// restarts whenever the agent speaks. Load-bearing, not politeness:
    /// `speaking` flaps per SENTENCE (see the spokenEnd comment about the
    /// hold cue's lead-in), so without a grace period the cue would fire in
    /// the gap between every pair of sentences and turn an ordinary reply
    /// into a metronome. An agent that is producing speech is audibly making
    /// progress and needs no cue at all.
    public var thinkingCueGrace: Double = 4.0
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
    public var thinkingCueFirstPing: Double = 5.0
    /// Kept as an absolute offset from the start of the stretch, not as "one
    /// interval after the ping": expressed relatively, retuning
    /// `thinkingCueInterval` downwards would quietly pull the second ping
    /// forward and put the metronome back on ordinary turns — the two would
    /// move together when the whole point is that they are independent.
    public var thinkingCueFirstRepeatAt: Double = 11.0
    /// Slower than the approval hold cue's 2.5s on purpose. That one is a
    /// question being repeated; this one is a reassurance. "I'm fine, still
    /// working" must not press like "answer me".
    public var thinkingCueInterval: Double = 6.0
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
    public var thinkingCueLateAfter: Double = 45.0
    public var thinkingCueLateInterval: Double = 20.0
    /// How recently the mic must have heard voice for the cue to hold off.
    /// Deliberately NOT scaled: it measures a human talking, not the cue's own
    /// rhythm, and a compressed probe run must not shrink it into uselessness.
    public var thinkingCueVoiceHold: Double = 2.0
    /// How long a deferred cue waits before trying again. Scaled with the rest
    /// of the ladder: unscaled, one deferral would be longer than the whole
    /// interval under a compressed run and would skew the spacing the probe
    /// measures.
    public var thinkingCueDeferRetry: Double = 1.0
    /// Ceiling on holding off for queued-but-unplayed audio. `speechImminent`
    /// is a pair of counters, and counters can fail to converge — if synthesis
    /// never delivers, honouring it forever would be a silent wedge, which is
    /// the bug this whole feature exists to remove. Past this, sound anyway.
    public var thinkingCueSpeechCeiling: Double = 10.0

    /// Memberwise, with every default spelled next to its reasoning above —
    /// so `production` is literally "the numbers as documented" and a retune
    /// is a one-line diff at the comment that justifies it.
    public init() {}

    /// What every real session uses: scale 1.0, the values as written above.
    public static let production = CueTimings()

    /// The `SPEECHCHAT_THINK_CUE_SCALE` seam, moved verbatim: the engine used
    /// to spell `N * thinkingCueScale` on each of these eight and nowhere
    /// else, so this list IS the old behaviour, not a new policy.
    ///
    /// Deliberately NOT scaled, and each for its own reason:
    /// - `thinkingCueVoiceHold` measures a human talking, not the cue's own
    ///   rhythm (its comment above says so), so a compressed probe run must
    ///   not shrink it into uselessness;
    /// - the three `approvalHoldCue*` values were `static let` with no scale
    ///   factor applied: the approval ladder is exercised by
    ///   `verify-permission.sh` with `SPEECHCHAT_HOLD`, which holds the ask
    ///   open in real time rather than compressing the clock.
    ///
    /// No validation here: `scale > 0` is checked once where the env var is
    /// read, in the engine, exactly as before.
    public func scaled(by scale: Double) -> CueTimings {
        var scaled = self
        scaled.thinkingCueGrace *= scale
        scaled.thinkingCueFirstPing *= scale
        scaled.thinkingCueFirstRepeatAt *= scale
        scaled.thinkingCueInterval *= scale
        scaled.thinkingCueLateAfter *= scale
        scaled.thinkingCueLateInterval *= scale
        scaled.thinkingCueDeferRetry *= scale
        scaled.thinkingCueSpeechCeiling *= scale
        return scaled
    }
}

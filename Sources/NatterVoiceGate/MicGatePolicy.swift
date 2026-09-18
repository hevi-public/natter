import Foundation

/// Client side. Push-to-talk / toggle mic arming and the barge-in-off mute
/// tail, moved verbatim out of `ChatEngine` (plan §3 PR 3.5): the two
/// independent reasons that can hold the mic shut (`micArmed`, the user's
/// mic mode; `speechMuted`, reply audio playing with barge-in off) and their
/// combination, arming/disarming, and the `.spokenEnd` mute-tail deadline.
///
/// This type never touches the audio-thread `GateFlag` — that stays
/// `ChatEngine`'s own field and single ground truth. Every mutating method
/// here returns the actions the engine must carry out: `.setGate(open:)`
/// (apply to `GateFlag` and to the UI's `micOpen`) and `.log(String)`
/// (forward to `log(...)`). `ChatEngine`'s `refreshMicGate()`/`openMic()`/
/// `closeMicAndSend()` stay as named wrapper methods — the ONLY things that
/// call into this type and apply its actions — because arming/disarming is
/// entangled with barge-in/continuation orchestration (harness interrupts,
/// transcript edits) this type has no business owning; it supplies the
/// mic-gate state transition and the log line, the engine keeps the
/// sequencing.
///
/// `flushGatedSend` (also named in the plan) has no state of its own to move
/// here: its only field, `micClosePendingAt`, is gated close-flush
/// bookkeeping that PR 3.3 left on `ChatEngine` (read by
/// `VoiceGate.gatedFlushDecision` as a parameter, not owned by either
/// VoiceGate or MicGatePolicy) — so it stays exactly as it was.
public struct MicGatePolicy: Sendable {
    /// The user's mic mode arming state: open in `.open` mode; tracks
    /// press/toggle state in `.pushToTalk`/`.toggle`.
    public var micArmed = true
    /// With barge-in off, the mic is held shut while reply audio plays. The
    /// deadline outlives the last `spokenEnd` by `speechMuteTailSeconds`
    /// because `speaking` flaps per SENTENCE — without the tail the gate
    /// flicks open in every inter-sentence gap. It is also why the mute
    /// cannot get stuck: it decays on its own even if a sentence fails to
    /// synthesize and never reports an end at all.
    ///
    /// Two utterances end without a tail, both because the user is already
    /// talking into it: a tool-approval announcement (the question is the
    /// cue to answer) and anything `interruptPlayback()` cancelled.
    public var speechMuteUntil: Date = .distantPast
    public var speechMuted = false
    public static let speechMuteTailSeconds = 0.4

    public init() {}

    public enum Action: Sendable, Equatable {
        case setGate(open: Bool)
        case log(String)
    }

    // INV-MICGATE-single-writer: see docs/invariants/INV-MICGATE-single-writer.md
    /// The single writer of "should the gate be open" — TWO independent
    /// reasons can hold it shut and BOTH have to be honored at once:
    /// `micArmed` and the barge-in-off mute. `pausesMicWhileSpeaking` and
    /// `speaking` are `ChatEngine`'s own facts (`bargeInMode`/`speaking`),
    /// passed in rather than owned here.
    public mutating func refresh(pausesMicWhileSpeaking: Bool, speaking: Bool, now: Date) -> [Action] {
        var actions: [Action] = []
        let muted = pausesMicWhileSpeaking && (speaking || now < speechMuteUntil)
        if muted != speechMuted {
            actions.append(.log("mic \(muted ? "MUTED (barge-in off, audio playing)" : "unmuted (audio over)")"))
            speechMuted = muted
        }
        let open = micArmed && !muted
        actions.append(.setGate(open: open))
        return actions
    }

    /// Arms the mic (push-to-talk press / toggle-to-open). nil (no actions)
    /// if already armed — the engine's `openMic()` guard.
    /// `micModeLabel` is `config.micMode.rawValue`; this type owns no config.
    public mutating func openMic(micModeLabel: String) -> [Action]? {
        guard !micArmed else { return nil }
        micArmed = true
        return [.log("mic OPEN (\(micModeLabel))")]
    }

    /// Disarms the mic so the tap starts feeding the recognizer silence
    /// (push-to-talk release / toggle-to-close). nil if already disarmed —
    /// the engine's `closeMicAndSend()` guard.
    public mutating func closeMic() -> [Action]? {
        guard micArmed else { return nil }
        micArmed = false
        return [.log("mic CLOSED — waiting for the recognizer tail, then send")]
    }

    /// The `.spokenEnd` mute-tail logic: a completed (non-cancelled)
    /// sentence either arms the tail or clears it outright.
    /// `answerExpected` (an approval announcement with a pending ask) skips
    /// the tail — the question IS the cue to answer, and 0.4s plus up to a
    /// tick of granularity would swallow an immediate "yes". A cancelled
    /// sentence must not re-arm the tail at all: the only thing that bumps
    /// the epoch mid-playback is `interruptPlayback()`, which drops the mute
    /// deliberately, and this event lands just after it.
    public mutating func noteSpokenEnd(cancelled: Bool, answerExpected: Bool, now: Date) {
        guard !cancelled else { return }
        speechMuteUntil = answerExpected
            ? .distantPast
            : now.addingTimeInterval(Self.speechMuteTailSeconds)
    }
}

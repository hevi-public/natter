/// What a scheduler decided, for its host to carry out in order.
///
/// The schedulers are pure: they hold no player, no recorder and no clock, so a
/// test can drive forty-five seconds of ladder in no wall time and read the
/// decisions straight off the return value. The host (today `ChatEngine`)
/// applies the array front to back — that order is part of the contract,
/// because `.play` before `.log` is what makes a trace slice readable as
/// "sounded, then said so".
public enum CueAction: Sendable, Equatable {
    /// Sound this cue now, through whatever `CuePlayer` the host holds.
    case play(Earcons.Cue)
    /// Stop a working cue that may still be sounding, and trace which of the
    /// three outcomes it was. The host does the tracing, not the scheduler:
    /// only the player can see `isPlaying`, so only it can tell an audible cut
    /// from a cue that had already finished (`Earcons.WorkingCueOutcome`).
    case stopWorking
    /// Append this line to the flight recorder, verbatim.
    ///
    /// The text is the engine's legacy prose, byte for byte, because
    /// `scripts/verify-thinking.sh` greps and does awk arithmetic over exactly
    /// these bytes (`think cue 2`, `think cue late (47s quiet)`,
    /// `perm hold cue 3 (last — window closed)`). It stays a `String` until the
    /// whole cue family becomes typed `NatterEvent` kinds (plan 0.3b); the
    /// goldens in `Tests/NatterCuesTests/CueLogGoldenTests.swift` pin it
    /// meanwhile.
    case log(String)
}

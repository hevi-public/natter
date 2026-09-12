import Foundation
import NatterCues
import Synchronization

/// A `CuePlayer` that records instead of sounding, so a test can assert what
/// the engine would have played with no speaker attached — this Mac has
/// none. Thread-safe: `play`/`stopWorking` are called from the engine actor's
/// event loop and, in principle, from any executor that holds a `CuePlayer`.
public final class RecordingCuePlayer: CuePlayer {
    /// One recorded call to `play`, with the clock time it happened at so a
    /// test can assert both the cue and its ordering relative to other
    /// engine activity.
    public struct PlayedCue: Sendable {
        public let cue: Earcons.Cue
        public let at: Date
        public init(cue: Earcons.Cue, at: Date) {
            self.cue = cue
            self.at = at
        }
    }

    private struct State {
        var played: [PlayedCue] = []
        var stopWorkingCalls: [Date] = []
    }

    private let state = Mutex(State())
    private let clock: @Sendable () -> Date
    /// What `stopWorking()` reports each time it is called; a test that cares
    /// about `.cut` vs `.alreadyFinished` vs `.none` sets this before driving
    /// the engine.
    private let outcome: @Sendable () -> Earcons.WorkingCueOutcome

    /// `now` defaults to `Date()` (wall clock); pass a `ManualClock`'s `now`
    /// reader to stamp recordings against the same clock the engine uses in a
    /// replay test. `stopWorkingOutcome` defaults to `.none`, matching the
    /// state of a fresh player that has never sounded a working cue.
    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        stopWorkingOutcome: @escaping @Sendable () -> Earcons.WorkingCueOutcome = { .none }
    ) {
        self.clock = now
        self.outcome = stopWorkingOutcome
    }

    public func play(_ cue: Earcons.Cue) {
        let at = clock()
        state.withLock { $0.played.append(PlayedCue(cue: cue, at: at)) }
    }

    public func stopWorking() -> Earcons.WorkingCueOutcome {
        let at = clock()
        state.withLock { $0.stopWorkingCalls.append(at) }
        return outcome()
    }

    /// Every `play` call, in the order it happened.
    public var played: [PlayedCue] { state.withLock { $0.played } }
    /// Every `stopWorking` call's timestamp, in order.
    public var stopWorkingCalls: [Date] { state.withLock { $0.stopWorkingCalls } }
}

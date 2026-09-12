/// The engine's cue sink, so tests can assert what would have been played
/// without a speaker (this Mac has none) and so a future client can swap in
/// a different cue set without touching the call sites. `Sendable` because
/// it is held by the engine actor and called from its event loop.
public protocol CuePlayer: Sendable {
    func play(_ cue: Earcons.Cue)
    func stopWorking() -> Earcons.WorkingCueOutcome
}

/// The production `CuePlayer`: forwards to `Earcons`, which owns the actual
/// NSSound lookup and the private queue it plays on.
public struct SystemCuePlayer: CuePlayer {
    public init() {}
    public func play(_ cue: Earcons.Cue) { Earcons.play(cue) }
    public func stopWorking() -> Earcons.WorkingCueOutcome { Earcons.stopWorking() }
}

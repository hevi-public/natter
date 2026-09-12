/// Client side. The `Earcons` sound table behind `CuePlayer`
/// (`NSSoundCuePlayer`, `RecordingCuePlayer`); `ThinkingCueScheduler` and
/// `ApprovalHoldCueScheduler` as pure reducers over `(inputs, now) ->
/// [CueAction]` with `CueTimings` replacing the eleven static tunables and the
/// `SPEECHCHAT_THINK_CUE_SCALE` seam.
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterCuesModule {
    public static let version = 1
}

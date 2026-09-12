/// Client side. Pure numeric `struct VoiceGate` with `mutating` steps taking
/// `now`: noise-floor EMA, speech-sample harvesting,
/// `recalibrateVoiceThreshold`, energy barge-in detection, the two-signal
/// `EndpointArbiter` incl. `voiceTrustSeconds`, `requiredPauseSeconds` incl.
/// the disabled smart-pause table (moved as-is until the owner deletes it), and
/// `MicGatePolicy` (the single gate writer).
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterVoiceGateModule {
    public static let version = 1
}

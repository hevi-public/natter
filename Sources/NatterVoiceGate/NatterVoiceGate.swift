/// Client side. Since PR 3.3 (plan §3): pure numeric `struct VoiceGate`
/// (VoiceGate.swift) with `mutating` steps taking `now`: noise-floor EMA and
/// energy barge-in detection (`ingest(level:now:...)` returning
/// `MicLevelOutcome`, the decision left to the caller), speech-sample
/// harvesting, `recalibrateVoiceThreshold`/`currentVoiceThreshold`/
/// `thresholdMode`/`percentile`/`fmt4`, the heartbeat stats, the two-signal
/// `endpointDecision` (`EndpointDecision.hold`/`.fire`), `gatedFlushDecision`
/// (its four reasons), `requiredPauseSeconds` incl. the disabled smart-pause
/// table (moved as-is — plan §3 PR 3.4 is the owner's call on deleting it),
/// `voiceTrustSeconds`, and `resetCalibration()` for a device change.
///
/// Still to come (plan §1.1): `MicGatePolicy` (the single gate writer) —
/// PR 3.5.
public enum NatterVoiceGateModule {
    public static let version = 1
}

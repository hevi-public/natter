/// Client side. Since PR 3.3 (plan §3): pure numeric `struct VoiceGate`
/// (VoiceGate.swift) with `mutating` steps taking `now`: noise-floor EMA and
/// energy barge-in detection (`ingest(level:now:...)` returning
/// `MicLevelOutcome`, the decision left to the caller), speech-sample
/// harvesting, `recalibrateVoiceThreshold`/`currentVoiceThreshold`/
/// `thresholdMode`/`percentile`/`fmt4`, the heartbeat stats, the two-signal
/// `endpointDecision` (`EndpointDecision.hold`/`.fire`), `gatedFlushDecision`
/// (its four reasons), `requiredPauseSeconds` (its disabled smart-pause
/// table moved as-is in 3.3, then deleted outright in PR 3.4, 2026-09-13,
/// owner decision), `voiceTrustSeconds`, and `resetCalibration()` for a
/// device change.
///
/// Since PR 3.5: `MicGatePolicy` (MicGatePolicy.swift) — push-to-talk/toggle
/// arming (`micArmed`) and the barge-in-off mute tail
/// (`speechMuteUntil`/`speechMuted`/`speechMuteTailSeconds`), returning
/// `.setGate(open:)`/`.log(String)` actions. It never touches the
/// audio-thread `GateFlag` itself — that stays `ChatEngine`'s field and
/// single ground truth, written only through its `refreshMicGate()` wrapper.
public enum NatterVoiceGateModule {
    public static let version = 1
}

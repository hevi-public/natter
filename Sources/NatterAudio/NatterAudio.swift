/// Client side. `AudioGraph` (AVAudioEngine, AEC, 48 kHz mono playback), the
/// mic tap with channel-0 extraction, silence-when-gated and resampling,
/// `MicGate` (audio-thread ground truth), level metering, configuration-change
/// handling, `PlaybackController` (`convertWavToBuffer`, the 100 ms epoch-
/// polling loop); `NullAudioBackend` for headless runs.
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterAudioModule {
    public static let version = 1
}

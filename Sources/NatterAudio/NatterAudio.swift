/// Client side. `AudioGraph` (AVAudioEngine, AEC, 48 kHz mono playback), the
/// mic tap with channel-0 extraction, silence-when-gated and resampling,
/// `MicGate` (audio-thread ground truth), level metering, configuration-change
/// handling, `PlaybackController` (`convertWavToBuffer`, the 100 ms epoch-
/// polling loop); `NullAudioBackend` for headless runs.
///
/// Holds since PR 0.6: the `AudioBackend` protocol (with `MicGateReading`
/// and `AudioGraphReport`) and `NullAudioBackend`. The live `AVAudioBackend`
/// is still in SpeechChatCore and moves here in PR 1.4 as
/// `AudioGraph` + `PlaybackPort`.
public enum NatterAudioModule {
    public static let version = 1
}

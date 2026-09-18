/// Client side. `AVAudioBackend` (AVAudioEngine, AEC, 48 kHz mono playback),
/// the mic tap with channel-0 extraction, silence-when-gated and resampling,
/// `MicGate` (audio-thread ground truth), level metering, configuration-change
/// handling, `convertWavToBuffer`, the 100 ms epoch-polling playback loop;
/// `NullAudioBackend` for headless runs.
///
/// Holds since PR 0.6: the `AudioBackend` protocol (with `MicGateReading`
/// and `AudioGraphReport`) and `NullAudioBackend`. Since PR 1.4 also the live
/// `AVAudioBackend` and `convertWavToBuffer`, moved here from SpeechChatCore
/// verbatim (renaming into `AudioGraph` + `PlaybackPort`, per the target
/// architecture, is not part of this mechanical move).
public enum NatterAudioModule {
    public static let version = 1
}

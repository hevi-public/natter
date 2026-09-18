/// What one call to the audio backend's `play` actually did to one sentence.
///
/// Declared in this leaf, and not in `NatterAudio` where `AudioBackend` lives,
/// because it is the vocabulary of the *closure* `NatterSpeech.SpeechPipeline`
/// is handed: that module deliberately does not import `NatterAudio`
/// (`Sources/NatterSpeech/README.md`), and the pipeline is what has to decide
/// whether the user heard the sentence. `Epoch` is here for the same reason —
/// it is the other value both sides of that closure need.
///
/// Why it exists at all (natter#49, 2026-09-18): `play` used to return `Void`
/// after sleeping out the buffer's duration, so a buffer that an
/// `AVAudioEngineConfigurationChange` had PURGED before a single frame was
/// rendered was indistinguishable from one the user heard. The remainder of an
/// in-flight reply went silent and was still reported as spoken.
public enum PlaybackOutcome: Sendable, Equatable {
    /// The buffer rendered to completion. The only outcome that means the user
    /// heard the sentence.
    case playedThrough

    /// `isCurrent()` went false while the buffer was playing: a barge-in, a
    /// continuation repair, or teardown — the epoch moved on and the caller
    /// wanted this sentence stopped. The user did not hear it to completion,
    /// and it must NOT be retried: replaying here would audibly restart the
    /// very sentence that was just cancelled
    /// (`docs/invariants/INV-EPOCH-double-check.md`).
    case interrupted

    /// The buffer did not render and the epoch never moved — nobody asked for
    /// this sentence to stop, it simply never came out of the speaker. The
    /// route-change purge of natter#49. Unlike `.interrupted` this IS worth
    /// retrying, and it is evidence against any claim that the audio graph has
    /// recovered.
    case dropped
}

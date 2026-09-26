import Foundation
import NatterProtocol

/// What `SpeechPipeline` measured about one sentence: how long it took to
/// render and how long it played (natter#191). Reported through the
/// pipeline's `onTiming` hook; the host records it as the `tts.synth` /
/// `tts.play` trace kinds. Raw durations only — averages are the reader's job,
/// so the recorder stays a description of what happened rather than a
/// derivation from it. The sentence's text is deliberately not carried: its
/// length is what the timing data needs, and the words are the user's
/// conversation.
public enum SpeechTiming: Sendable, Equatable {
    case synthesized(Synthesis)
    case played(Playback)

    /// One `Synthesizer.generate` call, reported whether or not it produced
    /// audio anyone will hear.
    public struct Synthesis: Sendable, Equatable {
        /// The pipeline's own count of sentences it started synthesizing, from
        /// 1. The same number is on this sentence's `Playback`, which is how a
        /// reader joins the two; it restarts with each pipeline, as the trace
        /// file does.
        public var sentence: Int
        public var type: SpeechType
        /// The voice it was spoken in (`Synthesizer.resolvedVoice`): the
        /// requested id, or what the engine's default resolved to. Nil only
        /// when the synthesizer cannot name one.
        public var voice: String?
        public var characters: Int
        /// Whitespace-separated, as `NullSynthesizer` counts them.
        public var words: Int
        /// `generate`, call to return, on the pipeline's clock.
        public var seconds: TimeInterval
        public var outcome: Outcome

        public init(
            sentence: Int, type: SpeechType, voice: String?,
            characters: Int, words: Int, seconds: TimeInterval, outcome: Outcome
        ) {
            self.sentence = sentence
            self.type = type
            self.voice = voice
            self.characters = characters
            self.words = words
            self.seconds = seconds
            self.outcome = outcome
        }

        /// The length fields come from the request's own text.
        init(request: SpeechRequest, voice: String?, sentence: Int, seconds: TimeInterval, outcome: Outcome) {
            self.init(
                sentence: sentence, type: request.type, voice: voice,
                characters: request.text.count,
                words: request.text.split(whereSeparator: \.isWhitespace).count,
                seconds: seconds, outcome: outcome)
        }
    }

    public enum Outcome: String, Sendable, CaseIterable {
        /// Handed on to playback.
        case rendered
        /// `generate` threw; the sentence is skipped, as it always was.
        case failed
        /// Rendered, but a barge-in bumped the epoch while it was rendering, so
        /// the file was deleted unplayed. The time is still real generation
        /// time, which is why it is reported rather than dropped.
        case superseded
    }

    /// One `play` call. A sentence dropped between synthesis and playback (the
    /// epoch bumped, or the wav would not convert) has a `Synthesis` and no
    /// `Playback`.
    public struct Playback: Sendable, Equatable {
        public var sentence: Int
        public var type: SpeechType
        /// The buffer's own length, frames over sample rate: how long the
        /// sentence takes heard to the end, whatever happened to it here.
        public var audioSeconds: TimeInterval
        /// `play`, call to return, on the pipeline's clock. `AVAudioBackend`
        /// waits a buffer out in 100 ms steps (verified in AVAudioBackend.swift,
        /// 2026-09-26), so a sentence heard to the end reads as `audioSeconds`
        /// rounded up to that step, and a cut-off one as how far it got.
        public var playedSeconds: TimeInterval
        /// The epoch bumped while it played — the same value `onSpokenEnd` is
        /// handed.
        public var cancelled: Bool

        public init(
            sentence: Int, type: SpeechType,
            audioSeconds: TimeInterval, playedSeconds: TimeInterval, cancelled: Bool
        ) {
            self.sentence = sentence
            self.type = type
            self.audioSeconds = audioSeconds
            self.playedSeconds = playedSeconds
            self.cancelled = cancelled
        }
    }
}

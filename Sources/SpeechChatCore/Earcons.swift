import AppKit

/// Short auditory cues for pipeline state changes, so the user can follow the
/// conversation flow without watching the screen. Played via NSSound rather
/// than the engine's own audio graph deliberately: the failure cue must still
/// sound when the audio engine is exactly what broke.
enum Earcons {
    enum Cue {
        /// The pipeline came up: mic live, "I'm listening now."
        case ready
        /// Utterance captured and handed to claude — "I heard you, working."
        case sent
        /// The reply finished playing to the end — "your turn."
        case replyDone
        /// The engine failed; the red status has details.
        case failure
        /// Mic recovered after an audio device change.
        case recovered
        /// A tool is waiting on the user's approval — the conversation is
        /// parked until they answer, so this must be unmistakable.
        case approvalNeeded
    }

    /// Cue playback never runs on the caller's thread: `play` is called from
    /// the engine actor's event loop, which is on the latency-critical path
    /// for mic capture and TTS. NSSound.play() is itself asynchronous, but
    /// the named-sound lookup is not, so both hop off here.
    private static let queue = DispatchQueue(label: "SpeechChatCore.Earcons", qos: .userInitiated)

    static func play(_ cue: Cue) {
        let (name, volume): (String, Float)
        switch cue {
        case .ready: (name, volume) = ("Bottle", 0.35)
        case .sent: (name, volume) = ("Pop", 0.35)
        case .replyDone: (name, volume) = ("Tink", 0.3)
        case .failure: (name, volume) = ("Basso", 0.7)
        case .recovered: (name, volume) = ("Purr", 0.5)
        case .approvalNeeded: (name, volume) = ("Submarine", 0.5)
        }
        queue.async {
            guard let sound = NSSound(named: name) else { return }
            sound.volume = volume
            sound.play()
        }
    }
}

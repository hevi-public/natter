import AppKit

/// Short auditory cues for pipeline state changes, so the user can follow the
/// conversation flow without watching the screen. Played via NSSound rather
/// than the engine's own audio graph deliberately: the failure cue must still
/// sound when the audio engine is exactly what broke.
enum Earcons {
    enum Cue {
        /// Utterance captured and handed to claude — "I heard you, working."
        case sent
        /// The engine failed; the red status has details.
        case failure
        /// Mic recovered after an audio device change.
        case recovered
    }

    static func play(_ cue: Cue) {
        let (name, volume): (String, Float)
        switch cue {
        case .sent: (name, volume) = ("Pop", 0.35)
        case .failure: (name, volume) = ("Basso", 0.7)
        case .recovered: (name, volume) = ("Purr", 0.5)
        }
        guard let sound = NSSound(named: name) else { return }
        sound.volume = volume
        sound.play()
    }
}

import AppKit

/// Short auditory cues for pipeline state changes, so the user can follow the
/// conversation flow without watching the screen. Played via NSSound rather
/// than the engine's own audio graph deliberately: the failure cue must still
/// sound when the audio engine is exactly what broke.
enum Earcons {
    /// Two levels on purpose. The outer case says which part of the app is
    /// talking, the leaf says what happened — so a family of related cues
    /// (`.approval`) reads as one thing at every call site, and a new member
    /// lands in an obvious place instead of growing a flat list nobody can
    /// scan.
    enum Cue {
        /// The pipeline itself: coming up, breaking, recovering.
        case session(Session)
        /// One conversational exchange.
        case turn(Turn)
        /// A tool parked on the user's answer.
        case approval(Approval)

        enum Session {
            /// The pipeline came up: mic live, "I'm listening now."
            case ready
            /// The engine failed; the red status has details.
            case failure
            /// Mic recovered after an audio device change.
            case recovered
        }

        enum Turn {
            /// Utterance captured and handed to claude — "I heard you, working."
            case sent
            /// The reply finished playing to the end — "your turn."
            case replyDone
        }

        /// The approval loop, end to end: asked, still holding, resolved.
        /// Silence at any of these three points is ambiguous eyes-free — is
        /// it waiting, did the answer land, or did nothing happen at all?
        enum Approval {
            /// A tool is waiting on the user's approval — the conversation is
            /// parked until they answer, so this must be unmistakable.
            case requested
            /// Still parked. Repeats softly while the ask goes unanswered.
            case waiting
            /// Allowed (once or always).
            case granted
            /// Refused — by the user, or by an interruption that denied it.
            case denied
        }
    }

    /// Cue playback never runs on the caller's thread: `play` is called from
    /// the engine actor's event loop, which is on the latency-critical path
    /// for mic capture and TTS. NSSound.play() is itself asynchronous, but
    /// the named-sound lookup is not, so both hop off here.
    private static let queue = DispatchQueue(label: "SpeechChatCore.Earcons", qos: .userInitiated)

    static func play(_ cue: Cue) {
        // One flat table despite the nested enum — the whole cue set has to
        // stay comparable at a glance, since these sounds are only ever
        // designed relative to each other.
        let (name, volume): (String, Float)
        switch cue {
        case .session(.ready): (name, volume) = ("Bottle", 0.35)
        case .session(.failure): (name, volume) = ("Basso", 0.7)
        case .session(.recovered): (name, volume) = ("Purr", 0.5)
        case .turn(.sent): (name, volume) = ("Pop", 0.35)
        case .turn(.replyDone): (name, volume) = ("Tink", 0.3)
        case .approval(.requested): (name, volume) = ("Submarine", 0.5)
        // Quiet and sonar-like on purpose: it repeats, and it plays into a
        // live mic that AEC does not cover (NSSound bypasses the engine's
        // audio graph), so it has to stay well under a spoken answer.
        case .approval(.waiting): (name, volume) = ("Ping", 0.2)
        case .approval(.granted): (name, volume) = ("Glass", 0.4)
        // Funk, not Basso: a denial is a normal outcome the agent carries on
        // from, not the engine breaking.
        case .approval(.denied): (name, volume) = ("Funk", 0.4)
        }
        queue.async {
            guard let sound = NSSound(named: name) else { return }
            sound.volume = volume
            sound.play()
        }
    }
}

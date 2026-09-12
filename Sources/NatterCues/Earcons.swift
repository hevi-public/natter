import AppKit
import NatterSupport

/// Short auditory cues for pipeline state changes, so the user can follow the
/// conversation flow without watching the screen. Played via NSSound rather
/// than the engine's own audio graph deliberately: the failure cue must still
/// sound when the audio engine is exactly what broke.
public enum Earcons {
    /// Two levels on purpose. The outer case says which part of the app is
    /// talking, the leaf says what happened — so a family of related cues
    /// (`.approval`) reads as one thing at every call site, and a new member
    /// lands in an obvious place instead of growing a flat list nobody can
    /// scan.
    public enum Cue: Sendable, Equatable {
        /// The pipeline itself: coming up, breaking, recovering.
        case session(Session)
        /// One conversational exchange.
        case turn(Turn)
        /// A tool parked on the user's answer.
        case approval(Approval)

        public enum Session: CaseIterable, Sendable, Equatable {
            /// The pipeline came up: mic live, "I'm listening now."
            case ready
            /// The engine failed; the red status has details.
            case failure
            /// Mic recovered after an audio device change.
            case recovered
        }

        public enum Turn: CaseIterable, Sendable, Equatable {
            /// Utterance captured and handed to claude — "I heard you, working."
            case sent
            /// Thinking, with nothing to say yet — "still mine, not yours."
            /// Repeats softly for as long as the agent is working in silence.
            /// The counterpart to `.approval(.waiting)`: that one means the
            /// app is waiting on the user, this one means the user is waiting
            /// on the app, and eyes-free the two must never be mistaken for
            /// each other.
            case working
            /// Still thinking, far longer than a turn usually takes. Sounds
            /// once, so a hang stops sounding exactly like normal work.
            case workingLate
            /// The reply finished playing to the end — "your turn."
            case replyDone
        }

        /// The approval loop, end to end: asked, still holding, resolved.
        /// Silence at any of these three points is ambiguous eyes-free — is
        /// it waiting, did the answer land, or did nothing happen at all?
        public enum Approval: CaseIterable, Sendable, Equatable {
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

    /// The working cues are the only ones that can still be sounding when the
    /// thing they were covering for arrives: `Blow` runs 1.4s, and the reply it
    /// precedes can begin ~0.3s later. Nothing can predict a reply that far in
    /// advance — holding the cue back until audio is queued does not help,
    /// because at cue time the model has usually not emitted the sentence yet
    /// (measured: cue at 8.89s, first delta ~9.3s, playback 9.53s). So the cue
    /// is kept and cut instead. `stopWorking()` is called from spokenStart,
    /// which is the only way "never over speech" is honestly true.
    ///
    /// A box rather than a mutable static: NSSound is not Sendable, and this is
    /// touched from the cue queue and from the engine actor.
    private static let working = LockedBox<NSSound?>(nil)

    /// Cuts a working cue that is still sounding. Safe to call when nothing is
    /// playing, and safe to call for a cue that already finished on its own —
    /// NSSound.stop() on a finished sound is a no-op.
    /// What `stopWorking` found. Three cases, not a Bool, because a trace has
    /// to tell "there was nothing to cut" apart from "it had already ended" —
    /// from the outside those look identical, and only this call can see
    /// `isPlaying`. Collapsing them would leave a real overlap indistinguishable
    /// from a harmless one in the flight recorder.
    public enum WorkingCueOutcome: Sendable, Equatable {
        /// No working cue had sounded since the last cut.
        case none
        /// One was still audible and has been silenced.
        case cut
        /// One had sounded but finished on its own before the reply began.
        case alreadyFinished
    }

    @discardableResult
    public static func stopWorking() -> WorkingCueOutcome {
        guard let sound = working.get() else { return .none }
        working.set(nil)
        guard sound.isPlaying else { return .alreadyFinished }
        queue.async { sound.stop() }
        return .cut
    }

    /// The cue table: which named system sound and volume each `Cue` maps to.
    /// Pulled out of `play` so the table is testable (a characterization test
    /// over every case) without actually playing audio. Not `stoppable` here —
    /// that classification stays in `play`, since it is about playback
    /// lifecycle, not the sound choice.
    public static func sound(for cue: Cue) -> (name: String, volume: Float) {
        // One flat table despite the nested enum — the whole cue set has to
        // stay comparable at a glance, since these sounds are only ever
        // designed relative to each other.
        switch cue {
        case .session(.ready): return ("Bottle", 0.35)
        case .session(.failure): return ("Basso", 0.7)
        case .session(.recovered): return ("Purr", 0.5)
        case .turn(.sent): return ("Pop", 0.35)
        // Picked against the set by measurement, not by vibe. The two cues it
        // must never be confused with are Ping (waiting on YOU) and Tink (your
        // turn), and both are sharp-attack bright blips — ~2ms to peak, centroid
        // 1179Hz and 731Hz. Blow is the opposite on both axes: ~98ms attack, so
        // it has no click to grab the ear, and a 462Hz centroid, the darkest in
        // the set. That distance is the whole point; Morse, the other candidate,
        // sits at 834Hz right between the two it has to be told apart from.
        //
        // Volume compensates for level, not just taste: Blow's RMS is ~2.5x
        // Ping's, so 0.1 here lands quieter than the approval ping at 0.2 —
        // deliberately, since "I'm working" should never press like "answer me".
        case .turn(.working): return ("Blow", 0.1)
        // Brighter than Blow (887Hz vs 462Hz) so the escalation is audible as a
        // CHANGE rather than a louder repeat, but kept well clear of Basso's
        // dark 377Hz: a long think is unusual, not a failure.
        case .turn(.workingLate): return ("Sosumi", 0.3)
        case .turn(.replyDone): return ("Tink", 0.3)
        case .approval(.requested): return ("Submarine", 0.5)
        // Quiet and sonar-like on purpose: it repeats, and it plays into a
        // live mic that AEC does not cover (NSSound bypasses the engine's
        // audio graph), so it has to stay well under a spoken answer.
        case .approval(.waiting): return ("Ping", 0.2)
        case .approval(.granted): return ("Glass", 0.4)
        // Funk, not Basso: a denial is a normal outcome the agent carries on
        // from, not the engine breaking.
        case .approval(.denied): return ("Funk", 0.4)
        }
    }

    public static func play(_ cue: Cue) {
        let (name, volume) = sound(for: cue)
        // Only the working pair is retained for stopping; everything else is
        // short and lands on a boundary where nothing follows it immediately.
        let stoppable: Bool
        switch cue {
        case .turn(.working), .turn(.workingLate): stoppable = true
        default: stoppable = false
        }
        queue.async {
            guard let sound = NSSound(named: name) else { return }
            sound.volume = volume
            if stoppable { working.set(sound) }
            sound.play()
        }
    }
}

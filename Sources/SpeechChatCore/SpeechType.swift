import AVFoundation
import Foundation

/// Why the app is speaking.
///
/// The voice follows from this, so the user can tell "Claude answered" from
/// "the app needs something from me" before parsing a single word — which is
/// the whole point when you are looking at another window. Add a case here
/// when the app gains another thing to say for itself (a failure it wants
/// heard, a background task finishing); the synthesis path needs no changes.
public enum SpeechType: String, Sendable, CaseIterable, Codable {
    /// Claude's own words: the conversation voice from `ChatConfig.ttsVoice`.
    case reply
    /// The app speaking as itself — currently a tool-approval request.
    case announcement

    /// The voice id to synthesize with, or nil for "engine default".
    ///
    /// `conversationVoice` is what the user picked for replies. Announcements
    /// deliberately pick something else, and skip any candidate equal to that
    /// voice — a user who has already chosen the alternate as their reply
    /// voice must still hear a contrast, not silence the distinction.
    public func voice(engine: String, conversationVoice: String?) -> String? {
        switch self {
        case .reply:
            return conversationVoice
        case .announcement:
            guard engine != "apple" else {
                return Self.appleAnnouncementVoice(replyVoice: conversationVoice)
            }
            let replyVoice = conversationVoice ?? LocalTTS.engines[engine]?.defaultVoice
            let candidates = Self.announcementVoices[engine] ?? []
            // Falling back to the conversation voice is deliberate: an unknown
            // engine should sound the same as today rather than fail to speak.
            return candidates.first { $0 != replyVoice } ?? conversationVoice
        }
    }

    /// Alternates for the local neural engines, in preference order.
    private static let announcementVoices: [String: [String]] = [
        // "b" is British in Kokoro's naming — a clear accent change from the
        // American default (af_heart) at the same quality and speed.
        "kokoro": ["bf_emma", "bf_isabella", "af_nicole", "af_bella"],
        // Qwen's speakers differ more than Kokoro's, so any of these reads as
        // a different person rather than a different mood.
        "qwen": ["ryan", "serena", "eric", "aiden"],
    ]

    /// AVSpeechSynthesizer has no fixed voice ids to hardcode — what is
    /// installed varies per machine — so the alternate is chosen by rank at
    /// call time. A male voice is the clearest contrast with the default
    /// female reply voice; failing that, the best female voice that is not
    /// the one replies already use.
    private static func appleAnnouncementVoice(replyVoice: String?) -> String? {
        let replyID = replyVoice ?? bestVoice(gender: .female)?.identifier
        if let male = bestVoice(gender: .male), male.identifier != replyID {
            return male.identifier
        }
        if let female = bestVoice(gender: .female, excluding: replyID) {
            return female.identifier
        }
        return nil          // nothing distinct installed: sound as before
    }
}

/// One utterance queued for synthesis: what to say, why (which picks the
/// voice), and the interruption epoch that invalidates it.
struct SpeechRequest: Sendable {
    let text: String
    let type: SpeechType
    /// Already resolved on the actor (see ChatEngine.voice(for:)) — the Apple
    /// path walks the installed system voices, which is not worth repeating
    /// on the synthesis stage for every sentence of a reply.
    let voice: String?
    let epoch: Int
}

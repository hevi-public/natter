import AVFoundation
import Foundation
import NatterProtocol

// `SpeechType` (the bare enum) lives in NatterProtocol (PR 2.1, plan §3), and
// `SpeechChatCore` re-exported it until PR 8.1 deleted that
// target. `voice(engine:conversationVoice:)` moved here in
// PR 4.1 (plan §3 Phase 4) — it was a cross-module extension in SpeechChatCore
// because it imported `LocalTTS`, which NatterProtocol may not depend on;
// now `LocalTTS` lives in this same module, so the reason for the split
// stayed but the split itself did not.
extension SpeechType {
    /// The voice id to synthesize with, or nil for "engine default".
    ///
    /// `conversationVoice` is what the user picked for replies. Announcements
    /// deliberately pick something else, and skip any candidate equal to that
    /// voice — a user who has already chosen the alternate as their reply
    /// voice must still hear a contrast, not silence the distinction.
    public func voice(engine: TTSEngine, conversationVoice: String?) -> String? {
        switch self {
        case .reply:
            return conversationVoice
        case .announcement:
            guard engine != .apple else {
                return Self.appleAnnouncementVoice(replyVoice: conversationVoice)
            }
            let replyVoice = conversationVoice ?? LocalTTS.engines[engine]?.defaultVoice
            let candidates = Self.announcementVoices[engine] ?? []
            // Falling back to the conversation voice is deliberate: an unknown
            // engine should sound the same as today rather than fail to speak.
            return candidates.first { $0 != replyVoice } ?? conversationVoice
        }
    }

    /// Alternates for the local neural engines, in preference order. Keyed by
    /// `TTSEngine` since PR 4.4 (plan §3 Phase 4); `.apple` never appears
    /// here — it is handled entirely by `appleAnnouncementVoice` above.
    private static let announcementVoices: [TTSEngine: [String]] = [
        // "b" is British in Kokoro's naming — a clear accent change from the
        // American default (af_heart) at the same quality and speed.
        .kokoro: ["bf_emma", "bf_isabella", "af_nicole", "af_bella"],
        // Qwen's speakers differ more than Kokoro's, so any of these reads as
        // a different person rather than a different mood.
        .qwen: ["ryan", "serena", "eric", "aiden"],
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
/// voice), the interruption epoch that invalidates it, and its identity.
public struct SpeechRequest: Sendable {
    public let text: String
    public let type: SpeechType
    /// Already resolved on the actor (see ChatEngine.voice(for:)) — the Apple
    /// path walks the installed system voices, which is not worth repeating
    /// on the synthesis stage for every sentence of a reply.
    public let voice: String?
    public let epoch: Int
    /// Comes back on `SpeechPipeline`'s started/ended/dropped signals
    /// (natter#204). Generated when the caller does not name one.
    public let id: SpeechID

    public init(text: String, type: SpeechType, voice: String?, epoch: Int, id: SpeechID = SpeechID()) {
        self.text = text
        self.type = type
        self.voice = voice
        self.epoch = epoch
        self.id = id
    }
}

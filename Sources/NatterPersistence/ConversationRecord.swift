import Foundation
import NatterProtocol

/// The per-device audio settings as they were persisted WITH each conversation
/// before ADR 0011, as raw primitives.
///
/// Raw primitives rather than a `ClientAudioConfig`, because NatterPersistence may
/// import only the three shared leaves (plan §1.2) and `ClientAudioConfig` lives
/// in NatterClient with `TTSEngine`, which is NatterSpeech's. So this type carries
/// the KEYS and the client side owns what they mean — one fallback table, in
/// `ClientAudioConfig`, called from both the app's read of a record and
/// `ClientAudioConfig`'s own decode of `preferences.json`.
///
/// Two jobs, both required by ADR 0011 being `proposed` rather than accepted:
///
///  1. **Seed.** On the first launch after the split, `AppPreferences` has no
///     audio settings; they are taken from the newest record that has these keys,
///     so nothing changes for the user on the launch that moves them.
///  2. **Preserve.** A record that already carries them keeps carrying them, byte
///     for byte, `energyBargeIn` included. They are ignored after the seed — but a
///     veto of ADR 0011 has to be a small revert, and it is not one if this PR
///     stripped the values out of every conversation on the next save.
///
/// Every field is optional, including the four that were non-optional before 7.4b
/// (`ttsEngine`, `pauseSeconds`, `newThoughtSeconds`, `echoCancellation`): a
/// record written by a build that did not have a field must not fail to decode,
/// and a record written by one that did is strictly inside this shape.
public struct PersistedAudioKeys: Codable, Sendable, Equatable {
    public var ttsEngine: String?
    public var ttsVoice: String?
    public var localeID: String?
    public var micMode: String?
    public var pauseSeconds: Double?
    public var newThoughtSeconds: Double?
    public var echoCancellation: Bool?
    public var bargeIn: String?
    /// LEGACY, decode-and-preserve only: the pre-enum "fast VAD" switch. Nothing
    /// has written it since barge-in became a three-way mode, but a chat saved
    /// with it set to false would come back fully interruptible if it were
    /// dropped. See `ClientAudioConfig.bargeIn(fromRaw:legacyEnergyBargeIn:)`.
    public var energyBargeIn: Bool?
    public var auditoryCues: Bool?

    public init(
        ttsEngine: String? = nil, ttsVoice: String? = nil, localeID: String? = nil,
        micMode: String? = nil, pauseSeconds: Double? = nil, newThoughtSeconds: Double? = nil,
        echoCancellation: Bool? = nil, bargeIn: String? = nil, energyBargeIn: Bool? = nil,
        auditoryCues: Bool? = nil
    ) {
        self.ttsEngine = ttsEngine
        self.ttsVoice = ttsVoice
        self.localeID = localeID
        self.micMode = micMode
        self.pauseSeconds = pauseSeconds
        self.newThoughtSeconds = newThoughtSeconds
        self.echoCancellation = echoCancellation
        self.bargeIn = bargeIn
        self.energyBargeIn = energyBargeIn
        self.auditoryCues = auditoryCues
    }

    /// True when a record carried none of these keys — a record written after
    /// ADR 0011, or one written before any of them existed. Nothing to seed from
    /// and nothing to preserve, so the record omits the whole group.
    public var isEmpty: Bool {
        ttsEngine == nil && ttsVoice == nil && localeID == nil && micMode == nil
            && pauseSeconds == nil && newThoughtSeconds == nil && echoCancellation == nil
            && bargeIn == nil && energyBargeIn == nil && auditoryCues == nil
    }
}

/// A conversation's persisted config: the `ConversationConfig` that is the whole
/// of it from ADR 0011 on, plus whatever per-device audio keys the record already
/// had.
///
/// Replaces `ConversationConfigSnapshot` (SpeechChatApp/ChatStore.swift), the
/// hand-copied mirror of `ChatConfig` that silently drifted from it: fourteen
/// fields, each assigned twice, with a `Mirror` test standing guard over the
/// copying. There is nothing to copy now — `conversation` IS the wire type
/// `ConversationConfig`, so the record and the config cannot disagree.
///
/// On disk the keys stay FLAT and keep their pre-7.4b spellings, which is what
/// makes an existing `conversations.json` decode to the same effective config and
/// re-encode to the same bytes. `resumeSessionID` is still absent on purpose:
/// `Conversation.claudeSessionID` is the canonical source for that.
public struct ConversationConfigRecord: Codable, Sendable, Equatable {
    /// The per-conversation half — the whole of this record for anything written
    /// after ADR 0011.
    public var conversation: ConversationConfig
    /// The per-device half a pre-ADR-0011 record carried, preserved verbatim.
    /// `nil` once a record has none.
    public var audio: PersistedAudioKeys?

    public init(conversation: ConversationConfig, audio: PersistedAudioKeys? = nil) {
        self.conversation = conversation
        self.audio = audio.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// This record with a new conversation half and the audio keys untouched.
    ///
    /// The reason it is a method and not two assignments at the call sites: every
    /// place that used to write `configSnapshot = ConversationConfigSnapshot(cfg)`
    /// would otherwise drop the preserved keys, which is exactly the thing ADR
    /// 0011's reversibility depends on not happening.
    public func updating(conversation: ConversationConfig) -> ConversationConfigRecord {
        ConversationConfigRecord(conversation: conversation, audio: audio)
    }

    /// One flat container, read twice: `ConversationConfig` takes the keys it
    /// knows and `PersistedAudioKeys` the rest. Both are all-optional decoders, so
    /// neither minds the other's keys being there.
    public init(from decoder: any Decoder) throws {
        conversation = try ConversationConfig(from: decoder)
        let keys = try PersistedAudioKeys(from: decoder)
        audio = keys.isEmpty ? nil : keys
    }

    public func encode(to encoder: any Encoder) throws {
        try conversation.encode(to: encoder)
        try audio?.encode(to: encoder)
    }
}

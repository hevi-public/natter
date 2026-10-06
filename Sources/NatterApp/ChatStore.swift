import Foundation
import NatterPersistence
import NatterSpeech
import NatterSupport
import NatterClient
import NatterComposition
import NatterProtocol

// `Conversation`, `TitleSource`, `ConversationConfigRecord` and the single-file
// `ChatStore` itself moved into NatterPersistence in PR 7.4b (plan §1.4). They
// could not move before the config split, because the record's config half was a
// hand-copied mirror of `SpeechChatCore.ChatConfig` that parsed a
// `NatterSpeech.TTSEngine` — neither of which NatterPersistence may import.
//
// What is left in the app is this file: the names the app spells, and the mapping
// between a persisted record and a `ChatConfig`. The mapping stays here because it
// needs `ModelCatalog` (the app's own list of model tiers) and `TTSEngine`, and
// because it is where it already was.

/// Declaration: NatterPersistence/Conversation.swift.
typealias Conversation = NatterPersistence.Conversation
/// Declaration: NatterPersistence/Conversation.swift.
typealias TitleSource = NatterPersistence.TitleSource
/// Declaration: NatterPersistence/ConversationRecord.swift. The name this record
/// carried while it was a hand-copied mirror of `ChatConfig`; ~10 call sites and
/// the characterization tests spell it, and the shape on disk is the same.
typealias ConversationConfigSnapshot = NatterPersistence.ConversationConfigRecord

extension ConversationConfigRecord {
    /// The per-conversation half of a `ChatConfig`, for storing on a record.
    ///
    /// Since ADR 0011 this is the WHOLE of what a new record carries: the
    /// per-device audio half goes to `AppPreferences` instead. An existing
    /// record's audio keys are preserved rather than rewritten — see
    /// `Conversation.store(conversation:)`, which every write goes through.
    init(_ config: ChatConfig) {
        self.init(conversation: config.conversation)
    }

    /// The stored conversation config with a pre-alias exact model id folded onto
    /// its tier. This app pinned exact ids until 2026-08-28, and a value that maps
    /// to nothing must leave the picker following the default rather than with
    /// nothing selected. Applied on the way OUT, not on decode, so the stored
    /// value is preserved for a build that understands it.
    var normalizedConversation: ConversationConfig {
        var normalized = conversation
        normalized.model = ModelCatalog.normalized(conversation.model)
        return normalized
    }

    /// The per-device settings this record carried before ADR 0011, read through
    /// `ClientAudioConfig`'s fallback table — the one place the on-disk raw
    /// strings are given meaning. `nil` for a record written after the split.
    ///
    /// The ONLY caller is the first-run seed in `AppModel.init`: after that the
    /// audio settings live in `preferences.json` and these keys are preserved and
    /// ignored.
    var seedAudioConfig: ClientAudioConfig? {
        guard let audio else { return nil }
        return ClientAudioConfig(
            ttsEngine: ClientAudioConfig.engine(fromRaw: audio.ttsEngine),
            ttsVoice: audio.ttsVoice,
            localeID: audio.localeID,
            micMode: ClientAudioConfig.micMode(fromRaw: audio.micMode),
            pauseSeconds: audio.pauseSeconds ?? ClientAudioConfig().pauseSeconds,
            newThoughtSeconds: audio.newThoughtSeconds ?? ClientAudioConfig().newThoughtSeconds,
            echoCancellation: audio.echoCancellation ?? ClientAudioConfig().echoCancellation,
            bargeIn: ClientAudioConfig.bargeIn(
                fromRaw: audio.bargeIn, legacyEnergyBargeIn: audio.energyBargeIn),
            auditoryCues: audio.auditoryCues ?? ClientAudioConfig().auditoryCues)
    }

    /// Rebuilds a `ChatConfig` from this record and the device's own audio
    /// settings. `resumeSessionID` is left at its default (`nil`) — callers set it
    /// from `Conversation.claudeSessionID`.
    ///
    /// Takes the audio half as an argument rather than reading it off the record,
    /// which is the whole of ADR 0011 in one signature: the conversation says
    /// which model in which workspace, the device says in which voice.
    func makeConfig(audio: ClientAudioConfig) -> ChatConfig {
        ChatConfig(conversation: normalizedConversation, audio: audio)
    }
}

extension ChatStore {
    /// The production store: the conversations file `AppSupportLocator` names,
    /// `NATTER_CONVERSATIONS_FILE` included.
    static func atDefaultLocation() -> ChatStore {
        ChatStore(fileURL: AppSupportLocator.fromProcessEnvironment().conversationsFile)
    }
}

extension CanvasArchiveStore {
    /// The production store: the folder `AppSupportLocator` names beside the
    /// conversations file (natter#233), `NATTER_CONVERSATIONS_FILE` included.
    static func atDefaultLocation() -> CanvasArchiveStore {
        CanvasArchiveStore(directory: AppSupportLocator.fromProcessEnvironment().canvasArchiveDirectory)
    }
}

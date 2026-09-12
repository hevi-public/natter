---
status: proposed
date: 2026-09-12
deciders: Hevi, with Claude
---
# 0011. Config split: per-device `ClientAudioConfig` vs per-conversation `ConversationConfig`

> **Status note.** This is a decision the re-architecture plan took on its own (plan §5, "flag on review if you disagree") rather than one taken with the owner in the 2026-09-12 session. It is recorded as `proposed` so the owner can veto or amend it before PR 7.4 acts on it. If accepted, change the status and date the acceptance.

## Context

`ChatConfig` (verified in `ChatEngine.swift` lines 7–46, 2026-09-12) holds, in one struct, things that describe *the device* (TTS engine, voice, locale, pause and new-thought seconds, AEC, barge-in mode, mic mode, auditory cues) and things that describe *the conversation* (model, capability level, workspace, private folders, `alwaysAllowedTools`, `resumeSessionID`). Today's per-chat settings UI (SettingsSheet, QuickConfigBar) conflates them, and `ConversationConfigSnapshot` in `ChatStore.swift` is a hand-copied mirror that silently drifts from `ChatConfig`.

Once there are several clients (ADR 0001), "which voice" and "which mic mode" are properties of the device holding audio, while "which model in which workspace" is a property of the conversation every client is looking at. The vault also wants "voices consistent across devices" (`natter-wishlist.md`), which pulls in the other direction for one field.

## Decision (proposed)

- **`ConversationConfig`** (in `NatterProtocol`, on the wire, persisted with the conversation): `model`, `capability`, `workspace`, `privateFolders`, `harnessKind`, `promptOverrides`.
- **`ClientAudioConfig`** (in `NatterClient`, stored as device preferences): `ttsEngine`, `voice`, `locale`, `pauseSeconds`, `newThoughtSeconds`, `aec`, `bargeIn`, `micMode`, `auditoryCues`.
- `alwaysAllowedTools` leaves config and becomes server policy in the rule store; `resumeSessionID` leaves config and becomes a server-held record on the conversation.
- "Voices consistent across devices" becomes a later server-held `VoiceProfile` that a client may adopt, rather than a conversation field.
- SettingsSheet and QuickConfigBar split accordingly in PR 7.4; `ConversationConfigSnapshot` is replaced by a decode-compatible shim.

## Alternatives rejected (by the plan; open to the owner)

- **Keep one config struct on the wire.** Rejected because a phone subscribing to a conversation would receive and be expected to honour the Mac's AEC and mic-mode settings, which are meaningless off that device, and because audio facts are deliberately not on the wire (ADR 0001).
- **Make everything per-conversation, including voice.** Rejected: a Watch cannot run the Kokoro worker; voice and engine are constrained by the device.
- **Make voice per-device now and per-conversation later via `VoiceProfile`.** This is the proposal; the alternative of building `VoiceProfile` immediately was rejected as premature until a second device exists.

## Consequences

- Per-chat settings the owner currently changes in one sheet will live in two places; the UI split is the visible cost.
- `ConversationConfig` being `Codable` on the wire is what deletes `ConversationConfigSnapshot` and its drift.
- If vetoed, the affected items are PR 7.4 and the `ConversationConfig` shape in PR 2.1; nothing before Phase 2 depends on this.

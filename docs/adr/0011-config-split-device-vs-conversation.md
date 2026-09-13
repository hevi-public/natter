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

## Implemented reversibly on 2026-09-13 (PR 7.4b) — status still `proposed`

The status is deliberately unchanged: this decision was the plan's, not the owner's, and nobody has approved it. What PR 7.4b did instead was implement it so that a veto is a revert and not a migration.

**What landed.** `ConversationConfig` in NatterProtocol (`model`, `capability`, `workspaceDirectory`, `privateFolders`, `promptOverrides`); `ClientAudioConfig` in NatterClient (`ttsEngine`, `ttsVoice`, `localeID`, `micMode`, `pauseSeconds`, `newThoughtSeconds`, `echoCancellation`, `bargeIn`, `auditoryCues`); `ChatConfig` is the two of them plus the two seed-only fields (`resumeSessionID`, `alwaysAllowedTools`) and is `Equatable`. `ConversationConfigSnapshot` is gone — the persisted record is `NatterPersistence.ConversationConfigRecord`, built from the wire type, so there is nothing left to hand-mirror. Per-device settings are stored once, in `preferences.json`.

**What makes it reversible.** Three things, each with a test:

1. **The on-disk keys did not change.** `ConversationConfigRecord` keeps the pre-split FLAT key layout, and an existing `conversations.json` re-encodes byte for byte (`LegacyConversationsFileTests`). `ClientAudioConfig` deliberately uses the same key spellings in `preferences.json` that the per-conversation snapshot used, `energyBargeIn` included.
2. **The audio keys are preserved, not deleted.** A record that has them keeps them through every save (`ConversationConfigRecord.audio`, `Conversation.store(conversation:)`). They are ignored after the one-time seed, but they are still there for a revert to read.
3. **The seed is silent.** On the first launch with no `audio` block in `preferences.json`, the device adopts the audio settings of the most recently updated conversation, so the user sees no change on the launch that moves them.

**One deviation, in the owner's favour.** The ADR expected the visible cost to be "per-chat settings … will live in two places; the UI split". It did not happen: `SettingsSheet` still edits one `ChatConfig` draft and one Apply button, and `AppModel.apply` routes each half to its own file. The controls, their order and their footers are unchanged. What did change is **scope**, in two places the owner should confirm:

- **Mic mode** (the picker in the always-visible controls row, and the segmented control in the sheet) now applies to every conversation rather than only the selected one. It still costs an engine rebuild.
- **TTS engine, voice, locale, pause, new-thought window, echo cancellation, auditory cues** likewise — set once per machine.
- **Barge-in** is per-device too, which is what ⌘B always meant in practice ("the room just got loud" is a fact about the room). Still the one setting the engine takes live.

Unchanged as per-conversation: **model, capability, workspace folder, private folders.**

**Not implemented, and why.** `alwaysAllowedTools` was already out of the persisted record, and already re-read from `PermissionRuleStore` at every engine construction (`AppModel.engineReadyConfig`), so "leaves config and becomes server policy" needs nothing here beyond deleting the field, which waits for the façade (plan 8.1). `resumeSessionID` likewise: `Conversation.claudeSessionID` is already canonical. `harnessKind` is **absent** from `ConversationConfig` — `HarnessKind` is NatterAgent's and NatterProtocol may not import NatterAgent; it joins when there is a second harness to choose between, as a wire-safe spelling of its own. The server-held `VoiceProfile` is still future work.

---
id: INV-INTERCEPT-order
title: One recognizer result is intercepted in a fixed order — echo cooldown, our own announcement, a spoken approval answer, backchannel, gated tail, barge-in-off guard — before it reaches the length gates
status: enforced
incident: a field trace showed "Mm-hmm." (a backchannel) killing playback and then getting sent as its own turn — the ordering rule stops a later guard from firing before an earlier one that should have owned the utterance
enforced_in: NatterClient/VoiceClient.swift#transcript(text:isFinal:facts:)
verified_by: NatterReplayTests/ReplayScenarioTests/backchannelIgnored
last_verified: 2026-09-13 by test run (local)
---
## Why

`transcript(text:isFinal:facts:)` is one long chain of early returns, and the
ORDER is the behaviour, not an implementation detail: a pending approval's
short yes/no must be checked ABOVE the backchannel guard ("yes"/"ok"/"sure"
are themselves backchannels and would otherwise be swallowed) and above the
barge-in branch (whose `text.count >= 4` gate would discard "yes" outright).
Backchannels while a reply is playing or pending must be dropped before the
gated-tail and barge-in-off logic ever sees them, or a filler word during
playback reads as content. Every log line this function emits is
byte-identical across the reorder-sensitive branches specifically so a
probe reading the trace can tell which branch fired.

`ReplayScenarioTests.backchannelIgnored` drives a real `VoiceSession` through
a reply-in-progress plus a backchannel utterance and pins that it is logged
as ignored rather than sent — the end-to-end proof that the guard fires
before the send path does. `Tests/NatterUtteranceTests/DedupTests` covers
the backchannel CLASSIFIER in isolation (which words count); this card is
about where that classifier's answer is consulted relative to the other
guards, which only a scenario that exercises the whole chain can show.

---
id: INV-PRESENT-no-step-enqueued-during-approval
title: No presentation step is enqueued for speech while an approval is pending
status: enforced
incident: none — design constraint from ADR 0018 decision 7 (owner decision 2026-09-28, "an approval is an interruption, not new focus normally"), as implemented for natter#204
enforced_in: NatterDisplay/PresentationScheduler.swift#enqueueNextStep(_:)
verified_by: NatterDisplayTests/PresentationSchedulerTests/noStepEnqueuedWhileApprovalPending
last_verified: 2026-10-03 by test run (local), natter#211 (PresentationScheduler.swift touched for `PresentationResult.reached`; the enforcing code unchanged; both tests pass unchanged)
---
## Why

A `present` call speaks a list of steps (ADR 0018 decision 6). An approval
announcement is a question the voice-answer parser listens for an answer to.
ADR 0018 decision 7: the voice outranks the display, and "no narrated step
can play while an approval is pending, so presentation speech can never sit
next to a question the voice-answer parser is listening for". Hevi decided
on 2026-09-28 that an approval PAUSES a presentation rather than stopping it,
and that it resumes whatever the answer.

How the pause works is the part natter#204 decided (2026-09-28), and the
reason it is a rule about *enqueueing*: the TTS pipeline has exactly one
cancel mechanism, the speech epoch, and bumping it drops everything queued in
the turn, reply text included. There is no way to pull one step back out of
the pipeline, or to cut a step mid-sentence, without muting the rest of the
turn. So the rule is: **no step is enqueued while an approval is pending.** A
step already enqueued plays to its end, and the announcement queues behind
it, exactly as it queues behind reply audio. Once nothing is pending, the
next step is enqueued. The first draft's "the interrupted step restarts from
its beginning" is replaced by this (see ADR 0018's as-implemented note).

Because step k+1 is enqueued at step k's own audio START (so its synthesis
overlaps playback), at most one step can be queued and not yet playing at any
moment — and that is the only step that can still play after an ask lands.

## What is enforced, and how

`PresentationScheduler` (NatterDisplay) is a pure value type. The host
(`VoiceSession`) hands it `PresentationFacts` fresh for every input, including
`approvalsPending` — `!server.pendingApprovals.isEmpty`, the same queue the
announcement comes from, reduced to one Bool so NatterDisplay never sees
NatterApprovals (`INV-DISPLAY-no-approval-reach`). `enqueueNextStep` is the
only place a step's `.enqueue` effect is produced, and it returns `.paused`
instead whenever `approvalsPending` is true. The host re-checks after every
event it handles (`handle`'s `defer`, beside the H8 flush), so whichever event
settles the last ask releases the held step.

Two tests, both `.security`-tagged:

- `NatterDisplayTests/PresentationSchedulerTests/noStepEnqueuedWhileApprovalPending`
  (this card's `verified_by`): step 1 playing, step 2 already queued, the ask
  lands; step 2 still starts, step 3 is held through every recheck and step
  end while pending, and goes out once, when nothing is. A sibling,
  `pendingAtStartHoldsStepOne`, holds step 1 when the ask was already parked
  at the start.
- `NatterCompositionTests/VoiceSessionPresentationTests/approvalHoldsTheNextStep`,
  the same scenario through a real `VoiceSession`, the real TTS pipeline and
  the real approval queue: step 3's text never reaches synthesis until the
  decision.

Mutation-checked for natter#204: forcing the scheduler's check off fails both
scheduler tests; forcing the host's `approvalsPending` fact to false fails
the VoiceSession test.

*Added 2026-10-03 (natter#205):* a step may now drive a canvas panel
(`panel`, `focus`) instead of the Workspace diff. Only the display action a
step carries changed (`PresentationScript.displayCommand(forStep:)`); every
step, panel or not, is still enqueued only through `enqueueNextStep`, so
this card covers panel steps unchanged.

## Where this does not hold

- **The step already queued plays.** By design (above): at most one step
  plays after the ask landed, and it plays BEFORE the announcement, never
  after it.
- **Only asks natter can see.** Tools the CLI never asks about (the display
  tools themselves, `.fullAgent`'s pre-allowed tools, standing "always allow"
  rules) never make an ask pending, so they pause nothing.
- **Reply text is not governed here.** While `present` runs the agent's turn
  is blocked on the call, so no reply text streams; an ask can arrive during
  one only from a background subagent, or from a tool call in the same
  assistant message — and the CLI runs those only after the display call
  returns, because neither display tool carries `readOnlyHint` (verified
  against CLI 2.1.274, 2026-09-28; pinned by
  `DisplayMCPServerTests.noReadOnlyHint`).

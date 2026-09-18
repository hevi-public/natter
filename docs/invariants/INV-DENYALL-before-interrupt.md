---
id: INV-DENYALL-before-interrupt
title: A barge-in or continuation denies every parked approval BEFORE it interrupts the agent, never after
status: enforced
incident: none on record as a field incident — a design rule stated as "never proceed on timeout, only deny" (plan §5, ADR 0010 §2); the ordering bug it prevents is a parked ask holding the turn open through an interrupt that alone cannot end it
enforced_in: NatterConversation/ConversationReducer.swift#bargeIn(_:cause:speaking:now:)
verified_by: NatterConversationTests/ConversationTransitionTests/denyAllPrecedesTheInterrupt
last_verified: 2026-09-13 by test run (local)
---
## Why

A parked tool-permission ask holds the current turn open; interrupting the
harness alone does not close it, because the harness is not what is
blocking — the pending ask is. So `bargeIn` (and the parallel `continuation`
path) must call `denyAll` before `.harnessInterrupt`, or the turn is left in
a state where the agent has been told to stop but the conversation still
thinks it is waiting on an answer nobody will ever give (the same
"answer nobody gave" shape `INV-S81-no-decision-without-input` guards from
the approvals side — deny-all is itself a `ApprovalAuthority.refusedAll`,
never a `.user` decision).

`denyAllPrecedesTheInterrupt` asserts the ORDER directly: it locates
`.harnessInterrupt` in the returned effect list and requires every `.respond`
effect from the deny-all to appear at a lower index. This is checked as a
property of the effect LIST rather than by reading the source, so a future
reordering fails the test rather than merely reading wrong.

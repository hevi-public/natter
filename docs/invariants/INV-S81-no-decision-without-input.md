---
id: INV-S81-no-decision-without-input
title: No approval decision exists without a human input naming who gave it and how
status: enforced
incident: natter#81 — an approval accepted that nobody gave; "time alone answers an ask" was the shape of the gap
enforced_in: NatterApprovals/ApprovalQueue.swift#ApprovalResponse.allow
verified_by: NatterApprovalsTests/ApprovalQueueTests/timeAloneNeverAnswers
last_verified: 2026-09-26 by test run (local), natter#140
---
## Why

`ApprovalResponse.allow` is derived, never stored, from an `ApprovalAuthority`
— `.user(DecisionSource, PermissionDecision)`, `.standingRule`, or
`.refusedAll(reason:message:)` — and there is no initialiser that takes a
bare `Bool`, so `allow: true` cannot be written without naming what allowed
it. `ApprovalResponse.init` is `fileprivate`, so the only three values that
can ever appear in a `.respond` effect are the ones `ApprovalQueue` builds:
from a `DecisionInput` a person supplied, from a standing rule an earlier
person left, or from a deny-all everyone parked gets together. That is the
compiler's half of the property.

The half a compiler cannot check is that nothing time-dependent or
text-dependent EVER produces a `.respond` on its own: a timer, a default, an
expiring echo window, or a narration landing late. It is enforced in two
places, because the two halves sit on opposite sides of the client/server
seam:

- **Time.** `ApprovalQueue` takes no clock at all — since PR #132 not one of
  its operations even takes a `now` — so nothing inside it can elapse into an
  answer. `timeAloneNeverAnswers` drives every operation it has, hundreds of
  rounds, and asserts not one `.respond` effect ever comes out.
  `DecisionInput`/`ApprovalAuthority`'s cases `.policy`/`.interrupt`/
  `.teardown`/`.timeout` from the plan's `DecisionVia` are deliberately NOT
  representable, because a standing rule and a deny-all are not answers given
  by a person, and giving them a `DecisionSource` would make `DecisionInput`
  constructible for exactly the case natter#81 is.
- **Text.** Whether an utterance is an answer at all is decided where it is
  heard: `NatterClient/VoiceClient.swift#approvalAnswer` refuses a fragment of
  the announcement THIS client just spoke (`announcementEcho.contains`, the
  window opened in `VoiceClient.speak` for a `.announcement`) and only then
  lets a FINAL heard while not speaking become an `.approvalAnswer` the host
  sends on. That guard is the ONLY producer of a voice-sourced `DecisionInput`
  on the live path; the server then decides whether the answer is *allowed*
  (audio-lease holder, not `capturedWhileSpeaking` — ADR 0010 §3). It is
  verified by `NatterCompositionTests/AnnouncementEchoNeverAnswersTests/`
  `everyAnnouncementWindowIsRefusedOnTheLivePath`, which sweeps every window
  of consecutive words in the real announcement at four instants inside
  `AnnouncementEcho.window` and then answers for real once it has passed.

`enforced_in` names one symbol because the checker parses one
`Module/File.swift#symbol`; the client guard above is the second enforcement
site and is named here deliberately. It had no test at all until PR #132:
the sweep existed, but against `ApprovalQueue.voiceAnswer`, which has had no
production caller since PR 6.3 moved classification to the client — mutating
the live guard to `if !isFinal, announcementEcho.contains(…)` left all 592
tests green. The callerless copy is gone, so the property cannot be tested
against the wrong one again.

## The server's door (natter#140, 2026-09-26)

Until natter#140 the type-level half stopped one step early, in two places.
`SessionServer.handle` took any `ConversationEvent`, including `.decision`,
so a caller could build a `DecisionInput` and skip ADR 0010 §3's check,
which lives in `receive`. `SessionServer.harnessRespond` took `allow: Bool`,
so the agent's "allow" could be written without an `ApprovalResponse`. No
in-tree caller did either. Both are closed:

- `handle` takes a `SessionServer.HostEvent`, which has no `.decision`. The
  one place a `DecisionInput` is built is `SessionServer.approvalDecision`,
  after the lease and `capturedWhileSpeaking` checks.
- `harnessRespond(_:)` takes the `ApprovalResponse`, so the agent is answered
  only with a value `ApprovalQueue` made and whose authority it names.
- `scripts/check-architecture.py` rule 8 fails the build if production source
  builds a `DecisionInput`, or calls `AgentHarness.respond(permission:)`,
  anywhere but `SessionServer.swift`.

`ApprovalResponse` names an authority, not a particular queue. Code that built
its own `ApprovalQueue` and decided on it could still mint one. Rule 8 is what
stops that in production, by pinning where a `DecisionInput` may be built.

## Where this holds, and where it does not (recorded 2026-09-26)

- **Only for asks the CLI forwards.** At `.fullAgent` the CLI is launched with
  `--allowedTools Bash,Read,Edit,Write,Glob,Grep --permission-mode acceptEdits`
  (`ClaudeCLIHarness.swift`, `restrictionArguments`), so those calls never
  reach the gate. This is deliberate and sandboxed, but "no approval decision
  without a human input" holds only for the asks the CLI sends.
- **`via` and `capturedWhileSpeaking` are asserted by the client**
  (`VoiceSession.answerApproval`). In process that is the same code. Before a
  socket transport exists, the server needs its own evidence for both.
- **`.touch` and `.typed` are accepted from any client without a lease**
  (`SessionServerRoutingTests.touchNeedsNoLease` pins this as intended, per design §D.3). Correct with one
  in-process client; revisit with the second device.


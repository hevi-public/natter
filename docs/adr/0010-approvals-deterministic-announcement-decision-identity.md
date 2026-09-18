---
status: accepted
date: 2026-09-12
deciders: Hevi, with Claude
---
# 0010. Approvals: the deterministic announcement is produced server-side only; no decision without a `DecisionInput` carrying `ClientID` and `via`; spoken answers only from the audio-lease holder

## Context

Two incidents define the approval path's security model.

**natter#46** — a narrated paraphrase disarmed a deterministic risk clause: a substring match had `cd /tmp && terraform apply` announcing itself as "deleting files" in one direction, and in the other a dedup/brevity rule keyed on the phrase (`covered`) suppressed a clause the phrase happened to mention. The resulting rule, recorded in the code's comments and in `scripts/verify-narration.sh`: *nothing the phrase's author controls may switch off anything deterministic.* The anchor (program + operand / basename / host) and the risk clauses are spoken regardless of what the model says.

**natter#81** (2026-08-31, `natter-bugs.md`) — an approval was accepted without Hevi answering it. The prompt appeared, was approved with no spoken yes, and the tool wrote to the vault. It arrived while the agent was still speaking, with a television audible. The most serious bug recorded: every other failure loses work; this one *allows* work nobody sanctioned and leaves no trace. Candidates were ambient audio decoded as an affirmative, the agent's own TTS returning through the mic, or the ask resolving with no input at all. Today `resolve(...)` has no client identity and `via` is a free `String` (verified in `ChatEngine.swift` around line 2727, 2026-09-12).

The multi-device design (`natter-architecture.md`, 2026-08-31) adds the third rule: approvals are displayed everywhere and answerable by touch anywhere, but only the audio-holding client may accept a *spoken* answer — if every client listened for "yes", the #81 risk multiplies by every microphone in the flat.

## Decision

1. **The announcement is composed server-side, once, by `ApprovalPhrasing.announcement(for:paraphrase:)` in `NatterApprovals`, and carried on the wire in `ApprovalRequest.spokenAnnouncement` to be spoken verbatim.** Clients cannot compose announcements. The `deterministic:` dedup rule derives from `paraphrase == nil`, never from phrase content. A client that has started speaking an announcement ignores a later `approvalPhrased` upgrade for that id.
2. **`DecisionInput { requestID, decision, via: DecisionVia(ClientID) }` is the only input `resolve` accepts.** There is then no code path — timer, default, error handler, reconnection replay — that can produce a decision without identity and channel; the compiler checks #81's property and a runtime test ("time alone never answers an ask") guards the reducer. `ApprovalPolicy.timeout` stays nil; a timeout, disconnect or shutdown can only deny, never approve.
3. **Spoken answers only from the lease holder, and never while speaking.** The server rejects `approvalDecision(via: .voice)` from a client that does not hold the audio lease or whose answer was `capturedWhileSpeaking`; the client's own-announcement echo window remains as defence in depth.
4. `allowAlways` is persisted through the rule store for every `via` (today it is in-memory only when answered by voice — the red test written first in Phase 0).

## Alternatives rejected

- **Let the client compose the spoken line** (it has the TTS). Rejected: two producers of the announcement means two places #46 can recur, and a client-side producer would have to trust a phrase it received over the wire.
- **`via` as a string plus reviewer vigilance.** Rejected: #81 shows the failure is silent; a convention does not fail the build, a type does.
- **Every client may answer by voice, with the server deduplicating.** Rejected per the vault's correction of 2026-08-31: one listening device is not just simpler, it is strictly safer.
- **Approve on timeout to keep the agent moving.** Rejected outright: "never proceed on timeout, only deny" (plan §5).

## Consequences

- `NatterApprovals` is its own module so these properties are testable with no harness and no actor, and so the shape outlives Claude's control protocol.
- Security tests tagged `.security` encode each rule as a property over a corpus; deleting or weakening one needs a stated reason (`CONVENTIONS.md` §6).
- PRs touching the approval path answer the 13-question checklist in `docs/SECURITY-REVIEW-CHECKLIST.md`.
- `verify-narration.sh` stays byte-for-byte green through the migration; its template rows become a parameterised test.

## Amendment 2026-09-13 (PR 6.3): the classifier is shared, the authority is not

`ApprovalVoiceAnswer.parse` — the ≤4-word exact-match classifier of spoken yes/no/always — and the own-announcement echo window (`AnnouncementEcho`) move from `NatterApprovals` to `NatterSupport`, beside `SpokenText`, as pure functions over strings with no policy; `NatterApprovals` keeps the name as a `public typealias` and the mapping onto `PermissionDecision` lives in `NatterProtocol`. The reason is the seam, not tidiness: the **client owns the utterance**, and a spoken "yes" has to be recognised as an answer *where it is heard*, in the same event, before it can become a barge-in or an ordinary utterance — a remote client that had to ask the server what a word means would either hold the microphone's decisions behind a round trip or let the answer escape into the conversation first. Plan §1.2 lets a client module and a server module share only NatterSupport, NatterProtocol and NatterTrace, so the alternative was two copies of the word lists and two copies of the echo window, drifting; a normaliser the #81 guard depends on is the last thing that should exist twice (the same argument `SpokenText` was moved for in PR 5.2). Nothing in decisions 1–4 above changes: the **server** still decides whether a spoken answer is *allowed* — `via: .voice` is accepted only from the audio-lease holder and never when `capturedWhileSpeaking`, a refusal is logged as `perm voice rejected …` and acked, and `DecisionInput` is still the only thing `ApprovalQueue.decide` accepts. Classification is shared; authority is server-side. `ApprovalQueue.voiceAnswer`/`typedAnswer` keep the rule on the server side of the seam with their `.security` tests, and their live caller is now the client's copy of the same two steps.

## Amendment 2026-09-17 (PR #132): the queue's copy of the echo rule is deleted

The 6.3 amendment's closing sentence — "`ApprovalQueue.voiceAnswer`/`typedAnswer` keep the rule on the server side of the seam with their `.security` tests, and their live caller is now the client's copy of the same two steps" — was wrong in the way that matters: after 6.3 those two functions had NO caller, production or otherwise, and the `.security` tests that swept every window of an announcement swept the copy nobody ran. Mutating the live guard (`NatterClient/VoiceClient.swift#approvalAnswer`, `announcementEcho.contains`) to `if !isFinal, …` left the whole suite green. Two implementations of the same rule did not give defence in depth here; they gave one enforced rule and one tested rule, and they were not the same rule.

So: `voiceAnswer`, `typedAnswer`, `VoiceAnswerOutcome` and the queue's `AnnouncementEcho` are gone, and with them the last `now:` parameter `ApprovalQueue` had — the queue is now clock-free, which makes "time alone never answers an ask" structural rather than asserted. Nothing about the seam changes: classification is still shared (`NatterSupport.ApprovalVoiceAnswer`/`AnnouncementEcho`), the CLIENT still classifies where the utterance is heard, and the SERVER still decides whether a spoken answer is allowed (audio-lease holder, never `capturedWhileSpeaking`, `DecisionInput` the only thing `decide` accepts). What changes is where the announcement-echo property is proved: `Tests/NatterCompositionTests/AnnouncementEchoNeverAnswersTests`, against the live path, with the mutation check recorded in the PR message. `INV-S81-no-decision-without-input` names both enforcement sites.

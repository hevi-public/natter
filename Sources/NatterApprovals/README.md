# NatterApprovals

> Verified against source: 2026-09-24, commit a3944ba, by Claude (natter#167); per-agent rules, the `rm` refusal and no Full agent for Copilot added and restamped 2026-12-02 over 524d0fc by Claude (ADR 0023 decisions 5 and 8, owner decisions of that day);
> "Which host an approval names" and `HostSpellingTests` added 2026-10-10

## Purpose

The tool-permission approval path end to end: announcement phrasing
(`ApprovalNarrator`, `ApprovalNarrationPreview` — the deterministic template
and the on-device paraphrase, both `natter narrate` prints; `StructuredOperand`,
which names what an MCP call acts on from its argument object), the pending-ask
state machine (`ApprovalQueue`, extracted from `ChatEngine` in PR 5.2 as a
value type with no clock/actor/harness/audio — since PR #132 no operation
takes a `now` either; each returns an ordered `[ApprovalEffect]` from its
arguments and the parked list alone), and the persisted rule store
(`PermissionRuleStore`/`PermissionRuleFile`, on `NatterPersistence` since PR
7.4). Two security properties this module exists to make checkable rather
than merely true by inspection: **natter#46** — nothing the gated agent
controls may switch off anything deterministic in an announcement — and
**natter#81** — no approval decision exists without a human input naming who
gave it and how (`DecisionInput`/`DecisionSource`).

Both halves of "never let silence imply safety" live in `ApprovalPhrasing`
since 2026-09-19 (natter#154): every raised risk clause is spoken, whoever
wrote the object (`INV-S46-clause-undisarmable`), and a rendering that dropped
a clause, a flag or a word past the cap says *", and more of the command"*
(`INV-S46-partial-spoken`) — so that the quiet announcement means "I read all
of this and it raised nothing" and nothing else. The marker is a comprehension
bit computed from the tokeniser's own bookkeeping; it is not a warning, cannot
be steered by argument content, and gates no clause.

Classifying an utterance is NOT here. `ApprovalVoiceAnswer.parse` and the
own-announcement echo window are `NatterSupport`'s (PR 6.3) and the guard that
uses them is `NatterClient.VoiceClient.approvalAnswer`, because the client owns
the microphone and must consume a spoken "yes" before it becomes a barge-in.
`ApprovalQueue.voiceAnswer`/`typedAnswer` and `VoiceAnswerOutcome` were this
module's copy of that rule, callerless since 6.3 and deleted in PR #132 — their
`.security` tests went on passing with the live guard removed, which is why the
property is now asserted against the live path in
`NatterCompositionTests/AnnouncementEchoNeverAnswersTests`.

*As implemented 2026-12-02 (ADR 0023 decision 8, owner decision):*
`PermissionRuleStore` keeps "always allow" rules per agent.
`alwaysAllowed(for:)` replaces the `alwaysAllowed` property, and
`alwaysAllowedByAgent` is what the settings list binds to. `record(_:decision:harness:)`
and `revoke(_:harness:)` take the agent with no default, so a caller cannot
file Copilot's rule under Claude by leaving it out. The file keeps
`alwaysAllowed` as Claude Code's rules (an existing file reads as before, and
a Claude-only file is written as before) and adds `alwaysAllowedByAgent` for
the rest, keyed by `HarnessKind.rawValue`; a `claudeCLI` entry under that key
is ignored and an unknown agent's entry is dropped. A rule still keys on the
tool name only, never on an argument. `ApprovalQueue` is unchanged: a session
has one agent and is seeded with that agent's rules. Tests:
`PermissionRuleStoreTests.rulesArePerAgent`, `revokeIsPerAgent`,
`oldFileIsClaudes`, `perAgentKeyIsNotASecondDoorForClaude`.

## Public surface

`ApprovalQueue`, `ApprovalEffect`, `ApprovalAuthority`, `ApprovalResponse`,
`DecisionInput`, `DecisionSource`, `ApprovalCue`, `FirstAnswer`/`NarrationRace`,
`ApprovalNarrator`, `ApprovalNarrationPreview`, `ApprovalResolved`,
`ToolDecisionRecord`, `PermissionRuleStore`, `PermissionRuleFile`.

## What it must never depend on

The three shared leaves plus `NatterPersistence`
(`architecture/modules.json`). It must not depend on `NatterAgent` in
production code — the narration fixtures in its test target build a
`PermissionAsk`/`ClaudePermissionRequest` the same way `natter narrate` does,
but that reach-across is a `testExtra` exception for the test target only,
not an edge this module's own source may use.

## Events it emits

No typed `EventKind` yet; the `perm ASK`/`perm decide`/`perm allowOnce`/
`perm narrate`/`perm hold cue`/`perm deny-all` prose family is built here as
`.log(String)` (`ApprovalQueue.swift`, 6 literal call sites) and written by
the host as `.raw` (`NatterComposition/VoiceSession.swift`).

## Tests that cover it

`Tests/NatterApprovalsTests`: `ApprovalQueueTests` (18 tests, 9 `.security`
— the #81 properties, the deny-all rules, always-allow persistence across all
three channels), `NarrationTests` (all 26 `template` rows of
`scripts/verify-narration.sh`'s table — the script has 35 rows in all:
those 26 plus 9 `invariant` rows, 2 of which need the on-device narrator — plus the #46 risk-clause and anchor
security tests and the partial-marker ones added with it), `StructuredOperandTests` (the MCP operand of natter#136: no
free-form value is spoken, a field name can never drop a raised clause, a
genuine MCP command still raises one, the twelve-word cap, and nothing
unspeakable or answer-shaped escapes — five of them `.security`),
`ToolLineDescriptionTests` (natter#167: the transcript's tool line is the
spoken template's own words for every narration row, and a call with no ask is
described exactly as its ask would be — three of them `.security`),
`HostSpellingTests` (2026-10-10: a host is named as the URL wrote it, in
visible ASCII, whole and never dropped — four of its six `.security`),
`PermissionRuleStoreTests`.

## What an MCP announcement may say

`StructuredOperand` (added 2026-09-19, natter#136) is why an MCP approval
names its operand: *"use GitHub to issue write: update issue 136, owner
hevi-public, repo natter, with labels"* rather than *"use GitHub to issue
write"*, which was true of every call that tool ever made. The rule it rests
on is not who wrote the text — the Bash anchor is agent-written too — but
whether what is spoken is what will execute. Typed values are spoken; a
free-form value gives its field NAME and nothing else; field names are
bounded, additive and can never remove anything, because `riskSuffix` has no
dedup left to reach: since natter#154 (2026-09-19) every raised clause is
appended whoever wrote the spoken object, so the MCP-specific refusal that
preceded it has nothing left to refuse. Both INV-S46 cards carry the full
argument and the two residual risks.

Natter is not an MCP client and cannot become one cheaply: a real
`can_use_tool` request carries only the tool name, a title-cased
`display_name`, the input object and the permission suggestions — no
`readOnlyHint`, no `destructiveHint`, no server title (captured from the
installed CLI, 2026-09-19). The argument object is all there is to name.

## The same words on screen (natter#167)

Since 2026-09-24 the transcript's tool line is this module's description of the
call, not the bare tool name. `description(object:)` is the one composer:
`spokenAnnouncement(object:)` wraps it for the ear, and `writtenDescription`
(no phrase, ever) is the line. The static
`writtenDescription(toolName:rawArgument:rawArgumentIsStructured:)` serves
`NatterConversation`'s reducer, which has the call's argument but no ask. So
what the transcript says a call did is word for word what the deterministic
announcement said, risk clauses and partial marker included, and the two
cannot drift. `ToolLineDescriptionTests` pins that for every narration fixture
row (`.security`). The move was checked byte-identical over all 26 rows with
`natter narrate`.

## Which host an approval names

`PermissionAsk.host` (a fetch's object and anchor, an MCP field holding a URL)
and `remoteHost(in:)` (the "from <host>" clause) name a host only when it is a
name or an address: ASCII letters, digits, `.`, `-`, `_`, or an IPv6 address.
Anything else is named as the URL wrote it, every character outside printable
ASCII as `%XX`. `URL.host` undoes a host's percent-escapes and does not put
the result into `xn--` form (macOS 27.0.1 / Swift 6.4, verified 2026-10-09 in
natter#188 and 2026-10-10 here), so before this `fetch https://%D0%B0pple.com/`
was announced as "fetch аpple.com" with a Cyrillic а — read and spoken exactly
like apple.com — and `%0A`, `%2F` and `%E2%80%AE` put a line break, a slash or
a right-to-left override into the line. A literal override or look-alike
letter in the text is escaped the same way. A fetch's host is read from the
whole authority, so a URL that `URL` cannot parse (`https://apple.com\nevil.com/`)
is not cut at the line break and named `apple.com`. The host is never dropped instead:
an empty host would take a fetch's anchor and a command's reach clause with
it. The rule is `ReplyLink.isHostname`'s (natter#188), repeated here because
this module may not depend on NatterApp. What it allows: an escape that
decodes to a plain name names that name (`%61pple.com` is apple.com, which is
what is fetched). What it does not reach: a command's own words
(`speakableCommand`) still carry a literal look-alike letter as written —
though the reach clause now names that host escaped beside it. Nor does it
reach the reach clause's own reading of a host, which ends it at a space or a
shell separator because it scans a command line: an MCP `url` field holding
`https://apple.com;evil.com/` still ends in "from apple.com" (as before this
change), and an IPv6 host there still ends in "from [".

## Open hazards

Carded in `docs/invariants/`: `INV-S46-ANCHOR-UNCONDITIONAL`
(`ApprovalNarrator`), `INV-S46-CLAUSE-UNDISARMABLE` (`ApprovalNarrator`),
`INV-S81-NO-DECISION-WITHOUT-INPUT` (`ApprovalQueue`/`ApprovalAuthority`, plus
the client guard the card's body names),
`INV-DENY-ALL-BEFORE-INTERRUPT` (`ApprovalQueue.denyAll`, which the reducer
must call before an interrupt is acknowledged). See
`docs/invariants/INDEX.md`.

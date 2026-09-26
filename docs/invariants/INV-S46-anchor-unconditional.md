---
id: INV-S46-anchor-unconditional
title: The deterministic anchor (what will execute) is spoken ahead of any narrator phrase, unconditionally
status: enforced
incident: natter#46 — a steered narrator phrase disarmed the risk clause for a destructive command by sounding like it already covered it
enforced_in: NatterApprovals/ApprovalPhrasing.swift#description(object:)
verified_by: NatterApprovalsTests/NarrationTests/phraseCannotDisarmClause
last_verified: 2026-09-24 by test run (local), natter#167 (composer extracted)
---
## Why

**Speak what will execute, never a description of it.**

The program name alone cannot separate `rm -rf ~/Projects` from
`rm -rf /tmp/cache` — "run rm" is true of both, and a steered phrase gets to
pick which one the listener imagines. `spokenAnchor` names the operand too,
and `spokenAnnouncement(object:)` speaks it ahead of any narrator-supplied
phrase, unconditionally — the narrator's words are attacker-steerable text
(the agent chooses what to say about its own tool call), and #46 is what
trusting them for anything deterministic costs.

`NarrationTests.phraseCannotDisarmClause` drives every raised-risk command
against a set of phrases designed to look like they already say the
dangerous thing, and asserts the anchor is present in the rendered line
regardless.

## What the anchor is, per tool

For a command, the program and its first words; for a file tool, the
basename; for a fetch, the host; for an MCP call, the values its argument
object carries (`StructuredOperand`, natter#136, 2026-09-19).

`spokenAnchor` returns nil where the argument holds nothing that will
execute: a search query, an unstructured argument object, and a subagent
prompt — prose *about* an action rather than the action itself.

The anchor does not carry the partial marker `INV-S46-partial-spoken` added on
2026-09-19, even though both read the same renderer: `spokenAnchor` takes
`speakableCommand(_:words: 8)`'s text only, and the marker belongs to the
object. The anchor is what will execute, and it stays exactly the program and
its operand — pinned verbatim by `NarrationTests.anchorShape`.

## The rule is not authorship

Until 2026-09-19 this card said the anchor is nil for "an MCP call, a
structured argument, a subagent prompt — prose the gated agent wrote". That
lumped three different things together and read the test as *who wrote the
text*, which was never the right one: the Bash anchor is agent-written too.
The test is whether **what is spoken is what will execute**. `issue_number:
136` is acted on — the agent cannot say 136 and have 127 updated, because the
number the listener hears is the number the server receives. A subagent
prompt is prose about an action and anchors nothing. So an MCP call is
anchored on its typed values, and the five-in-a-row "use GitHub to issue
write" that natter#136 records stops being unanswerable.

## Field names are bounded, additive and never subtractive

The other half of an MCP argument is the field NAMES, and those *are*
steerable: Natter is not an MCP client, never sees the server's
`inputSchema`, and cannot tell a key the server acts on from one it ignores.
An agent can add `{"only_a_harmless_label_change": true}` purely to put words
in the sentence. That channel is bounded rather than refused, because naming
a field is how the operand stays honest about what it did not say:

- at most three valued fields and three named ones, twelve words in total,
  the rest counted as "and N more" — never silently dropped;
- names only (`^[a-z][a-z0-9_]{0,30}$`), humanized, at most four words each;
- no free-form value is ever spoken — prose, arrays, objects and booleans
  contribute a field name and nothing else;
- a field whose spoken form would be heard as an answer (`allow_it`, a repo
  named `yes`) is dropped and counted, so the gated agent is not handed the
  affirmative table;
- and, above all, a field name can never *remove* anything: `riskSuffix` has
  had no dedup to reach since natter#154 (2026-09-19), so `remove_stale`
  cannot drop "deleting files" (see `INV-S46-clause-undisarmable`, which
  records what replaced the MCP-specific refusal that preceded it).

`StructuredOperandTests` asserts each of these; five of its tests are tagged
`.security`.

## Residual risks, recorded rather than pretended away

- **A phonetic look-alike passes every shape test.** `hevi-publlc/natter` is
  a valid slug and will be spoken as one; a listener answering eyes-free
  cannot hear the difference. The operand raises the cost of a wrong "yes",
  it does not make one impossible.
- **An agent-chosen field name is spoken aloud.** Bounded to a few tokens and
  unable to suppress anything, but it is still the gated agent putting words
  into a sentence the human answers.

## One composer, two renderings (natter#167, 2026-09-24)

`enforced_in` moved from `spokenAnnouncement(object:)` to
`description(object:)`, with no change to what is composed. The body the
announcement always built (lead-in, anchor ahead of any phrase, object,
partial marker, clauses) is now the function `description(object:)`, and
`spokenAnnouncement(object:)` only wraps it in "The agent wants to … Allow
it?". The transcript's tool line is `writtenDescription`, which is
`description(object: nil)`, so the line on screen and the template spoken for
an approval cannot drift apart. It is never a narrator phrase, because nothing
the model writes may shape it. All 26 narration fixture rows spoke
byte-identically before and after the move (`natter narrate`, 2026-09-24), and
`ToolLineDescriptionTests.writtenIsTheSpokenTemplate` (`.security`) pins the
agreement for every row.

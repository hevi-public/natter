# The dev loop

> Verified against source: 2026-09-18, commit 6d62112, by Claude (issue #127).

`scripts/dev-loop.sh` does one unit of work, unattended, and exits: it
reviews a PR the loop opened earlier if one is waiting, and otherwise takes
one issue from the `ready` queue to an open PR. Run it by hand, or keep
`scripts/dev-loop-watch.sh` running in a terminal you can see. There is no
launchd timer yet.

It is deliberately the smallest useful slice of the design in the vault note
`natter-dev-loop` — the point is to find out whether a headless agent can land
a decent PR *before* building machinery around it. v1 stopped at "PR opened";
stage 2 added the review pass, because that is where the bottleneck moved —
the loop was opening PRs faster than anyone was looking at them.

## Setup

Two things, once.

**1. The token.** The loop acts as `hevi-claudebot`, not as you, so its work is
distinguishable from yours in the history. It needs that account's token in
`GITHUB_CLAUDEBOT_TOKEN` — a fine-grained PAT with **contents**, **issues** and
**pull requests** write on `hevi-public/natter`.

Exporting it from `~/.zshrc` is enough to run by hand. The script also reads

```sh
~/.config/natter-dev-loop/env
```

if it exists — `chmod 600` it. That file is what will matter when the launchd
timer arrives, because launchd does not source your shell profile.

**2. Nothing else.** The five labels are created on first run if they are
missing, so a fresh clone or a new machine needs no remembered setup step.

## Running it

```sh
scripts/dev-loop.sh --dry-run
```

Reports the issue it would pick and the branch it would cut, and writes
nothing — unconditionally. Even the retry of a stuck label swap, which a
real run would make, is only reported: dry-run is what you reach for when
investigating a stuck loop, and an investigation must not change the thing
being investigated (#89). Then, for real:

```sh
scripts/dev-loop.sh
```

Useful variations:

```sh
scripts/dev-loop.sh --issue 37          # skip the queue AND the review drain, take a specific issue
scripts/dev-loop.sh --pr 52             # review a specific PR, whatever its labels or past pings
scripts/dev-loop.sh --resume-pr 91      # bring back the session that implemented PR 91 (see below)
scripts/dev-loop.sh --leash 600         # ten minutes instead of an hour
scripts/dev-loop.sh --resume-pr 91 --leash 600  # ...and it sets the resume leash here
DEV_LOOP_REVIEW_LEASH=900 scripts/dev-loop.sh   # a shorter leash for reviews (default 1800)
DEV_LOOP_MAX_OPEN_PRS=8 scripts/dev-loop.sh
DEV_LOOP_MODEL=sonnet scripts/dev-loop.sh       # every agent the loop runs, one knob (default opus)
DEV_LOOP_SUBAGENT_MODEL=opus scripts/dev-loop.sh # the subagents those agents spawn (default sonnet)
```

To keep it running without typing the command each time:

```sh
scripts/dev-loop-watch.sh                          # a tick every 5 minutes
scripts/dev-loop-watch.sh --interval 60            # quicker pickup
scripts/dev-loop-watch.sh --max-runs 3             # do three issues, then stop
```

The watcher runs the loop in a terminal you can see, prints a timestamped
line per tick — including "nothing ready", so a quiet terminal is
distinguishable from a wedged one — and **dies when the window closes**.
That is a feature: the launchd timer is the step that removes the human from
the room, and it is gated on isolation (#65) and on the failure paths having
fired at least once while someone was watching. Ctrl-C stops it immediately,
in the sleep or mid-run. If the lock is already held it skips the tick
rather than piling up, and if `dev-loop.sh` itself errors three ticks in a
row (exit 2 — the script failing, not the agent) it stops instead of looping
on a broken state. A draft PR is a normal outcome and does not count.

Exit status is the verdict, matching the `verify-*.sh` scripts:

| status | meaning |
|---|---|
| `0` | a PR was opened or a review posted, or there was nothing to do — the queue is empty, the PR cap is hit, or another run holds the lock |
| `1` | stopped early and flagged for Hevi — a **draft** PR (leash fired, or the gate stayed red), a run that produced no commits, or a review, a label swap or a push that could not be delivered |
| `2` | the script itself failed — bad arguments, preflight, or a step it depends on, like creating the worktree; never the agent's work |

## What a run does

1. Takes a global lock. One lock for the machine, not one per issue — the audio
   hardware these runs will eventually need is exclusive, so runs are serial
   anyway. A lock older than the leash is treated as abandoned and stolen,
   because otherwise one crash wedges the loop forever.
2. **Drains the review stage first.** If an open, non-draft PR carries the
   `in-review` label, the run reviews that PR and exits — see below. Work in
   flight finishes before new work starts, which is what stops the queue
   fanning out. This check deliberately comes before the open-PR cap:
   reviewing is how the queue drains, so it keeps running exactly when the
   cap is refusing new pickups.
3. Stops if there are already `DEV_LOOP_MAX_OPEN_PRS` (5) open PRs.
4. Takes the **oldest** open issue labelled `ready`, so the order you bless
   issues in is the order they get done. Immediately swaps `ready` for
   `in-progress` — that claim is what stops a second run taking the same issue.
5. Cuts `claude/issue-<N>-<slug>-<hex>` from `origin/main` into a worktree
   under `.claude/worktrees/`.
6. Runs Claude Code headless in that worktree, on the prompt in
   `scripts/dev-loop-prompt.md`, under a wall-clock leash. The model is
   always pinned (`DEV_LOOP_MODEL`, default `opus`) and logged next to the
   session id — never inherited from whatever the machine has configured
   (#92). The reviewer and the resume paths run on the same knob; if the
   reviewer ever deserves a different model, that is a decision to make
   loudly, not a configuration to drift into.

   That knob is the *top-level* agent, which keeps every judgement: what to
   change, the diff, the PR body, and the whole review verdict. The prompts
   also tell that agent to hand bulk mechanical work — wide searches, log
   trawls, reading many files for one narrow fact — to subagents on
   `DEV_LOOP_SUBAGENT_MODEL` (default `sonnet`), named rather than inherited
   for the same reason as above (#99). The line is drawn by cost: the CLI
   preamble is ~22k tokens per subagent, so delegating anything answerable in
   a couple of tool calls loses money. Delegate what would otherwise pull a
   lot of material into the main context — the point is as much keeping that
   context clean as saving tokens. The reviewer is told the same, minus the
   diff: it may not delegate reading, summarising or judging the change under
   review, because a reviewer of summaries is not a reviewer.
7. Gates on `scripts/check-architecture.py`, `scripts/check-invariant-refs.sh`
   (since PR 8.4, once the first invariant card existed), `swift build`,
   `swift test`, and `scripts/verify-narration.sh` — in that order, fastest
   checks first (`scripts/dev-loop.sh`'s `gate()`).
8. If the gate is red and leash remains, **resumes the same session** with the
   failure output. The agent that wrote the code holds the context for why it
   looks that way, so findings go back to it rather than to a fresh fixer.
9. Pushes, opens the PR, and moves the issue's label to `in-review`. A
   non-draft PR gets the `in-review` label itself too — that is the review
   stage's input queue. The run's session id and git anchors are saved,
   keyed to the PR — see the session record below.

## The review pass (stage 2)

When a run finds a PR to review, it checks the PR's branch out into a
detached worktree and runs Claude Code headless on
`scripts/dev-loop-review-prompt.md`, under its own leash
(`DEV_LOOP_REVIEW_LEASH`, default 1800s). The agent writes one review comment
to a file; the script posts it — the reviewer never touches GitHub, for the
same reason the implementing agent never opens the PR. Then `in-review` comes
off the PR, which is what stops the same PR being reviewed twice, and the
label that replaces it is **the reviewer's verdict** (see below). The swap
goes through the REST labels API (to which a PR is
just an issue — `gh pr edit` failed this swap silently on every PR it ever
touched, #79) and is verified by reading the labels back; if it does not
take, the run says so in a comment on the PR and exits 1. That ping is
posted **once**: it opens with a hidden marker, and later runs that find a
bot-authored comment *beginning* with the marker skip the PR instead of
re-reviewing it — the review and the ping are already there, so another run
would only burn a review and grow the thread while the ready queue starves
behind it (#84). A comment that merely quotes the marker mid-body does not
count, because this repo's PRs are routinely about this script and its
reviewers quote code (#86). Before skipping, each run retries the swap
itself — three API calls, no review burned — so a transient failure heals
on the next tick and the PR dequeues itself, while a persistent one stays
skipped (#86). A retry that dequeues the PR leaves a comment saying so.
That matters beyond tidiness: re-adding `in-review` by hand to a pinged PR
does **not** get you a fresh review — the retry swaps it straight back off,
and the comment is what stops that reversal being silent (#80, #89). The
supported route to a fresh review was and remains `--pr N`. Under
`--dry-run` the retry is reported, never made.

That comment @-mentions you only when the retry **half**-took — `in-review`
came off but the target label did not, so the hand-fix in the ping is still
wanted. A retry that heals cleanly still comments, because the ping above
asked for a fix and the thread should record that it is no longer needed,
but it tags nobody: a notification that never requires action trains you to
ignore notifications, and the blip already cost you one ping (#96). Same
rule as the ping marker itself — visible is necessary, bounded is the rest
of it (#84).

The ping shows the exact REST hand-fix, not `gh pr edit`, because the
escape hatch must not depend on the mechanism that fails silently; fixing
the labels by hand takes the PR out of the queue, and `--pr N` forces a
review past the marker. A swap that removed `in-review` but could not add
the verdict's label is reported as exactly that — the PR has left the queue
and only the marker label is missing, so nothing spins. Nothing is approved, fixed
or merged; branch protection and Hevi still decide.

The one non-negotiable is that **the reviewer is a fresh session** — a new
session id, never a `--resume`. The red-gate retry above deliberately goes
back to the session that wrote the code, because it holds the context for why
the code looks that way; a review has to come from a session holding none of
that context, or it is the author marking its own homework. The prompt tells
it so: verify the PR's claims rather than accept them (build, re-run what can
be re-run without audio, compare against the base), separate "does it work"
from "is this the right amount of change", surface side-effect changes, and
end with the specific question that needs a human.

If the reviewer produces nothing — killed by its leash, or it simply failed —
the script posts a short comment saying so and swaps the PR's label to
`needs-input` instead, so a PR that reliably breaks its reviewer cannot wedge
the drain (the review stage runs before the ready queue, so an endlessly
retried review would block all new work). If that swap fails too and the PR
is still queued, it gets the same one-time ping-and-skip as above — without
it, a PR that broke its reviewer *and* its label swap would burn a reviewer
every tick forever. Draft PRs are never picked up: a
draft is already flagged for Hevi, and reviewing a run that stopped early is
reviewing half a thing.

PRs opened before stage 2 existed carry no `in-review` label on the PR; give
them one by hand (or use `--pr N`) if you want the loop to review them.

### The verdict

`reviewed` used to record that a review was **posted**, not what it
concluded, so a review that found a defect and one that found nothing wore
the same label and you had to open the PR to tell them apart. The reviewer
now writes one word to `$DEV_LOOP_VERDICT` — a file in its run directory,
`verdict.txt` — and the script turns that into the label:

| verdict | means | label |
|---|---|---|
| `BLOCKING` | a defect an agent could fix without asking anyone | `needs-input` |
| `QUESTION` | finished work, blocked on a preference only you can supply | `needs-decision` |
| `ADVISORY` | worth knowing, and it would merge as it stands | `reviewed` |

A review that found nothing writes `ADVISORY` too. Giving "clean" a state of
its own would rebuild the ambiguity being removed — advisory means it does
not block, and so does clean; the label carries the verdict, the comment
carries the detail. `BLOCKING` lands in `needs-input` rather than a `fixing`
state because the fix stage (#90) does not exist yet, and a label nothing
reads is a state the loop never leaves. `QUESTION` is the common case:
nearly every review so far has ended on "do you want X or Y?", which is a
judgement call and not a defect list.

It is a **file the reviewer writes, not a marker parsed out of its comment**.
That is deliberate: this repo's PRs are routinely about this script and its
reviewers quote code at each other, so a marker matched anywhere in any body
is exactly the ambiguity that poisoned the ping-skip (#86). Same shape as
`DEV_LOOP_QUESTION` on the implementing side — agent writes a file, script
reads it and acts — so it costs almost nothing new.

A verdict that is **missing, empty or unrecognised is read as `QUESTION`**,
and `run.log` says so. Fail toward you, never toward "clean, merge me": a
reviewer killed by its leash, or one that simply forgot, must not produce a
PR labelled as though it had been cleared — that is silent false reassurance
(#80). Case and surrounding whitespace are forgiven, because a trailing
newline is not a mistake; anything longer than the single word is not, and
goes to `needs-decision`. The verdict is echoed in the posted comment's
footer as well as in `run.log`, so a mismatch between what the review argued
and what it wrote to the file is visible in the thread.

Nothing here merges anything. `reviewed` means *mergeable as far as the loop
is concerned*; branch protection and you still decide.

## The session record (the fix stage's prerequisite)

The red-gate retry resumes the implementing session because it holds the
context for why the code looks the way it does — but only within one run.
Answering a review comment happens hours or days later, in a different
process, with nothing left to resume (#67). So when a run opens a PR it now
writes a record keyed to the PR number, under

```
~/Library/Application Support/natter-dev-loop/sessions/pr-<N>.json
```

— the session id, the worktree, the transcript path, two models, and two
git anchors: the branch head and the fork point from `origin/main` at the
time. It names **two** sessions, not one: whichever session last did work on
the PR, and the session that authored it, each with its own transcript path
and its own anchors (#94). A warm resume runs on today's `DEV_LOOP_MODEL`;
if that differs from what the record holds, the run logs the switch rather
than making it silently (#92). Then

```sh
scripts/dev-loop.sh --resume-pr 91              # bearings check, text only
scripts/dev-loop.sh --resume-pr 91 < task.md    # a real task, e.g. a review comment
```

brings that session back in its kept worktree, under its own leash
(`DEV_LOOP_FIX_LEASH`, default 1800s — or `--leash SECONDS`, which under
`--resume-pr` sets that leash rather than the implementing one it would
otherwise land on unread). Three decisions live here on purpose, decided
now rather than discovered on the first stale session:

- **A resumed agent's memory is a snapshot.** `main` may have moved, other
  PRs may have merged — but re-reading the whole tree to be safe would burn
  the very context it was resumed for. The cheap alternative (the vault's
  stale-context pattern) is an anchor check: the briefing diffs the recorded
  shas against today and lists exactly the files that changed since. Those
  it must re-read before editing; the rest it may trust. Given no task on
  stdin it runs a bearings check instead — describe the PR, re-read what
  moved, say whether the PR still holds — so `--resume-pr N` alone is a
  safe end-to-end probe of a record.
- **A truncated list is never presented as a complete one.** Both lists in
  the briefing are capped — 20 unseen commits, 100 changed files — and the
  files one used to end "files not listed are as you remember them". Past
  the cap that inverts a truncation into a false guarantee, and *"resume
  days later"* is exactly the regime where `main` has moved a lot. So the
  cap now announces itself: the full count, how many are hidden, and, when
  it bites, the opposite instruction — your picture of `main` is broadly
  stale, re-read before trusting anything outside this branch. The complete
  file list is written to `moved-since-fork.txt` in the run directory and
  the briefing points at it (#94).
- **Sessions do not live forever, so the resume is a fallback chain.** The
  latest session first, then the author's, then cold. Re-anchoring to the
  latest session alone would be wrong in one direction — a single startup
  blip permanently retires the author, and every later resume reaches the
  stand-in instead of the agent holding the *why*. Keeping only the author
  would be wrong in the other — a stand-in that then did real work holds
  context the author lacks. Keeping both makes a transient failure a retry,
  the same instinct as the swap retry in #86. A missing record, a removed
  worktree, a lost transcript, empty anchors in the record, or a resume that
  dies at startup (and only at startup — a task that failed mid-flight is
  never rerun by a stranger) take the chain to its next link, and running
  out of links degrades to a **cold start**: a fresh session in the (recut,
  if need be) worktree, grounded in the issue, the PR body and the diff, and
  told to say plainly in anything that reaches the PR that it started cold.
  Worse than the author answering, but not broken, and never silent. The run
  writes `resume-mode.txt` — first word `warm` or `cold`, then which session
  answered and why — for the fix stage to relay into its PR comment.

**Two models, because there are two questions.** `model` is whatever last
ran the session, rewritten on every resume; `written_on` is the model that
first wrote the code, set when the record is created and never overwritten.
Without the second, a PR implemented on Opus and warm-resumed on Sonnet
records itself as Sonnet, and the Opus origin survives only in one run's
log line (#96). Keeping both means `pr-<N>.json` alone answers "what wrote
this?" and "what last touched it?" days later. A resume logs each of them,
but only where they say different things: until a *second* resume the two
fields hold the same model, and the line naming the last one to run has
already named it, so the origin line is held back rather than repeating it. The general rule these files
follow: **re-anchoring adds, it does not replace** — the same answer #94
reaches for session ids. They are a few hundred bytes; the cost of keeping
the original is nil and the cost of having discarded it is a question you
can no longer ask. Records written before `written_on` existed take their
`model` as the origin on the next save, which is right for one never resumed
and the best guess left for one already resumed.

**The record is replaced, never truncated in place.** Every carried-forward
field above — `written_on`, and the author's id and anchors — is read back
out of the record on the next save, so a save that dies halfway does not
just lose a record, it launders a guess into an answer: an empty file reads
as "no origin", and the next save writes today's model and today's session
as if they were the originals, with nothing saying otherwise. That is worse
than the fields being absent, and it is precisely the failure they exist to
prevent — a lost record costs a warm resume, which is recoverable; a
confidently wrong one is not. So the save renders to `pr-<N>.json.tmp` and
`mv`s it over, which is atomic within a filesystem: either the new record
lands whole or the previous one is still there, and the warning says which.

After the run, the record is re-anchored to whichever session just ran —
warm or cold — since that one now holds the freshest context, and the next
`--resume-pr` reaches it warm. The author it displaces is kept beside it as
the fallback, never overwritten. Each attempt that failed leaves its own
`stream-attempt-N.jsonl`, `agent-stderr-attempt-N.log` and
`prompt-attempt-N.md` in the run directory, so a chain that walked two links
is readable afterwards rather than interleaved. This mode writes nothing to
GitHub; when the real fix stage arrives it will call this machinery and own
the comment/push/label half itself.

## Labels are the state machine

There is no project board in v1, so the labels stand in for its columns:

| label | means |
|---|---|
| `ready` | you have blessed it; this is the loop's input queue and its only gate |
| `in-progress` | claimed by a run |
| `in-review` | on an issue: a PR is open. On a PR: the review stage has not looked yet |
| `reviewed` | on a PR: reviewed, nothing blocking — over to Hevi |
| `needs-decision` | on a PR: reviewed and finished, but it turns on a call only Hevi can make |
| `needs-input` | the run stopped early, the agent has a question, a review failed, or a review found a defect |

The loop never picks up anything you have not labelled `ready` yourself.

## When it stops early

The leash is **an hour of wall clock, or two failed gate attempts**. Hitting it
does not throw the work away: the branch is pushed, a **draft** PR is opened
saying what was tried and where it stuck, and the issue goes to `needs-input`.
Uncommitted changes are committed as WIP first, so a run killed mid-edit still
shows where it got to.

If the agent is blocked on something only you can decide, it writes the
question instead of guessing, and it lands in the draft PR body.

## What it leaves behind

Everything from a run is under `~/Library/Logs/natter-dev-loop/` —
`<stamp>-issue-<N>/` for an implementing run, `<stamp>-review-pr-<N>/` for a
review: the full `stream.jsonl`, a human-readable `run.log`, the build and
gate output, and whatever the agent wrote (PR title and body, or the review
comment and its one-word `verdict.txt`).

`run.log` ends every agent stage with `subagents spawned: N`, counted out of
the stream rather than taken on trust (#99, #71). It is the check on whether
the delegation guidance in the prompts is describing what actually happens:
a persistent `0` means the agents are ignoring it, a reviewer with a high
count is worth reading closely, and a jump in run times alongside a jump in
that number means the split is drawn wrong.

An implementing run's worktree is **kept**, not deleted — the fix cycle will
want it, and you may want to look. Removing it demotes a later `--resume-pr`
to a cold start (the transcript is keyed to the worktree's path), which is
survivable but worse — so once a PR is merged, remove away:

```sh
git worktree remove .claude/worktrees/loop-<N>-<stamp>
```

A review run's worktree is removed when the run ends — it was detached, the
reviewer is forbidden to commit, and there is nothing in it to keep.

## Three things that surprise people

- **It never touches your checkout.** The worktree is cut from `origin/main`,
  so the loop runs happily while your working copy is dirty or on another
  branch. That is also why the script itself runs from the main checkout: bash
  reads a script lazily by byte offset, so an agent editing `dev-loop.sh`
  mid-run would corrupt the shell executing it. In a worktree it edits a
  different file.
- **The script opens the PR, never the agent.** The success path and the
  leash-fired path push and open through the same code, which is exactly where
  a "push the branch and open a draft" fallback otherwise rots unnoticed. The
  agent is told not to touch a remote at all.
- **The gate excludes the `claude`-spawning verify scripts on purpose.**
  `verify-typed.sh`, `verify-session.sh` and `verify-permission.sh` each
  spawn a real `claude` subprocess, which needs an authenticated account on
  the machine — not something to hand an unattended CI runner or dev-loop
  worktree. (Before PR 8.5 there was a second reason too: they judged a run
  by byte-slicing a flight recorder a running `Natter.app` also wrote to, so
  unattended they could fail confidently and wrongly; `scripts/lib/trace.sh`
  gives every run its own private trace now, so that reason is gone —
  the `claude`-authentication one is why they stay hand-run.)
  `verify-narration.sh` needs no microphone, no subprocess and no app, which
  is why it is the one that gates. Two of its invariant rows also need a live
  on-device narrator (Apple Intelligence); a capability probe at the script's
  top detects when one is not available and reports those two SKIPPED rather
  than failing the gate for an environmental reason — see the script's own
  header comment, and `NarrationTests.phraseCannotDisarmClause` in
  `Tests/NatterApprovalsTests`, which pins the same invariant deterministically
  and always runs.
- **`verify-layout-loop.sh` does not gate either, and this was established
  rather than assumed** (#113). It reproduces #31's runaway layout loop, so it
  needs a real AppKit window doing real layout: it opens windows on whatever
  display it finds and cannot run headless. It is also deliberately not a
  pass/fail — it reports re-entry counts, because the unfixed code's measured
  range spans 7 to 424 in a single pass and a boolean cut through that would
  fail the gate at random. Hand-run, alongside `verify-typed.sh`.

The agent is also told never to run `./make-app.sh` or `scripts/update-app.sh`
— the first force-quits whatever Natter is running, and the second can too,
after asking a human at a terminal to confirm first, which a headless run has
no terminal to answer. On this machine that running process is a live
dogfooding session, not a stale one, so the loop runs neither (CONVENTIONS.md
§4, natter#127). This does not fix #87 — the loop's own stale-checkout
problem is a separate issue and stays open.

## Not here yet

The fix half of the review/fix cycle — its resume plumbing landed with #67
(the session record above), but the stage that feeds a review comment to the
resumed session and pushes the result does not exist yet. Also the project
board, a dedicated macOS user account (#65), live mic-and-speaker
verification, and the launchd timer. All of them are described in the vault
note; none of them are here yet, on purpose.

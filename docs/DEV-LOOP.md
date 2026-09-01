# The dev loop

`scripts/dev-loop.sh` does one unit of work, unattended, and exits: it runs a
fix round on a PR whose review found something blocking, or reviews a PR the
loop opened earlier, or takes one issue from the `ready` queue to an open PR —
whichever of those is furthest along. Run it by hand, or keep
`scripts/dev-loop-watch.sh` running in a terminal you can see. There is no
launchd timer yet.

It is deliberately the smallest useful slice of the design in the vault note
`natter-dev-loop` — the point is to find out whether a headless agent can land
a decent PR *before* building machinery around it. v1 stopped at "PR opened";
stage 2 added the review pass, because that is where the bottleneck moved —
the loop was opening PRs faster than anyone was looking at them. Stage 3
closed the cycle: a review that finds something blocking now goes back to the
agent that wrote the code, twice at most.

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

**2. Nothing else.** The seven labels are created on first run if they are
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
DEV_LOOP_MAX_FIX_ROUNDS=1 scripts/dev-loop.sh   # fix rounds before it gives up (default 2)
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
| `0` | a PR was opened, a review posted, or a fix round handed back for review — or there was nothing to do — the queue is empty, the PR cap is hit, or another run holds the lock |
| `1` | stopped early and flagged for Hevi — a **draft** PR (leash fired, or the gate stayed red), a run that produced no commits, or a review, a label swap or a push that could not be delivered |
| `2` | the script itself failed — bad arguments, preflight, or a step it depends on, like creating the worktree; never the agent's work |

## What a run does

1. Takes a global lock. One lock for the machine, not one per issue — the audio
   hardware these runs will eventually need is exclusive, so runs are serial
   anyway. A lock older than the leash is treated as abandoned and stolen,
   because otherwise one crash wedges the loop forever.
2. **Drains the fix stage first.** If an open, non-draft PR carries the
   `fixing` label — a review found something blocking — the run resumes the
   session that wrote the code, hands it the review, commits, pushes, and
   puts the PR back on `in-review`. See below.
3. **Then the review stage.** If an open, non-draft PR carries the
   `in-review` label, the run reviews that PR and exits — see below. Work in
   flight finishes before new work starts, which is what stops the queue
   fanning out. Both these checks deliberately come before the open-PR cap:
   reviewing is how the queue drains, so it keeps running exactly when the
   cap is refusing new pickups.

   A PR on `fixing` is drained ahead of one on `in-review` for the same
   reason: it has a review already spent on it and waits on nothing else,
   while a PR on `in-review` waits on work not yet begun. Nothing starves — a
   fix round consumes its own `fixing` label, so the queue it drains is one it
   cannot refill.
4. Stops if there are already `DEV_LOOP_MAX_OPEN_PRS` (5) open PRs.
5. Takes the **oldest** open issue labelled `ready`, so the order you bless
   issues in is the order they get done. Immediately swaps `ready` for
   `in-progress` — that claim is what stops a second run taking the same issue.
6. Cuts `claude/issue-<N>-<slug>-<hex>` from `origin/main` into a worktree
   under `.claude/worktrees/`.
7. Runs Claude Code headless in that worktree, on the prompt in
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
8. Gates on `swift build` and `scripts/verify-narration.sh`.
9. If the gate is red and leash remains, **resumes the same session** with the
   failure output. The agent that wrote the code holds the context for why it
   looks that way, so findings go back to it rather than to a fresh fixer.
10. Pushes, opens the PR, and moves the issue's label to `in-review`. A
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
| `BLOCKING` | a defect an agent could fix without asking anyone | `fixing` (or `needs-input` at the cap) |
| `QUESTION` | finished work, blocked on a preference only you can supply | `needs-decision` |
| `ADVISORY` | worth knowing, and it would merge as it stands | `reviewed` |

A review that found nothing writes `ADVISORY` too. Giving "clean" a state of
its own would rebuild the ambiguity being removed — advisory means it does
not block, and so does clean; the label carries the verdict, the comment
carries the detail. `BLOCKING` lands in `fixing`, which is the fix stage's input queue — unless
the round cap has been reached, in which case it lands in `needs-input` and
the cycle stops (#90). `QUESTION` is the common case: nearly every review so
far has ended on "do you want X or Y?", which is a judgement call and not a
defect list — and it is the verdict that must never enter the fix cycle,
because no amount of agent effort resolves a preference. A fix round on a
`QUESTION` would spend a round restating it and then hit the cap anyway.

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

## The fix pass (stage 3)

A `BLOCKING` verdict does not stop at a comment. The PR goes onto `fixing`,
and the next run takes it off that queue, **resumes the session that wrote the
code**, hands it the review, commits what it produces, pushes, and puts the PR
back on `in-review` for another look.

```
in-progress → in-review → fixing → in-review → fixing → … → needs-input (capped)
                                                         ↘ reviewed (clean)
```

Resuming rather than starting fresh is the exact inverse of the reviewer rule
one stage down, and both directions matter. A reviewer that remembers writing
the code defends it. A fixer that does *not* remember writing it re-derives
from scratch the reasoning that produced the shape being criticised — and
usually rediscovers why it is that shape only after changing it. So: the
reviewer must not remember, the fixer must. When no session can be woken the
round still runs, cold, and **the comment says so in as many words** — a
stranger's answer is never dressed up as the author's (#67).

The fixer is told two things the implementing prompt does not say. It may
disagree: the reviewer is a stranger to this code and can be wrong, and
changing something you believe is right in order to close a finding is worse
than saying so once. And it must **not** try to answer the review's question
for Hevi — that is a judgement call, not a defect, and settling it is not the
fixer's to do.

### The cap

**Two fix rounds. Three reviews. Then it stops**, labels the PR `needs-input`,
and says the cycle was exhausted. There is no third attempt.

Bounded rather than run-to-convergence, for three reasons:

- Two agents can disagree indefinitely, and neither gets tired. Three reviews
  of one PR here have already produced three verdicts, one contradicting the
  other two.
- Each round costs a full agent run **plus** a full review run. Unbounded
  means unbounded spend.
- A change that is not right after two attempts is usually a change whose
  *issue* was wrong — a human problem, not a fixing problem.

Same principle as #80 and #84: visible is not enough, it must also be bounded.

**Where the count lives:** on GitHub, derived, not stored. Every review the
loop posts opens with an HTML-comment marker, and the number of marked
comments the bot has posted on a PR *is* the round number. So there is no
counter file to fall out of step with GitHub, and no extra label whose own
swap could fail in exactly the way the label machinery exists to handle — the
same reasoning as #88's marker, applied to a count instead of a flag. It also
survives a restart, a stolen lock and a hand-edited label, because what is
counted is work already done rather than a claim about it.

A count that cannot be established reads as **exhausted**, never as zero. Zero
is the answer that grants another round, and an unbounded cycle is the thing
being prevented, so the failure lands on Hevi (#80).

Each review comment says which round it is, so the run that eventually gives
up is not the first mention that a budget was being spent.

### Four ways a round ends somewhere other than back in review

All four land on `needs-input`, and each is a case where sending the PR onward
would spend a whole review discovering something visible here for nothing:

- **No loop review on the PR to answer.** The `fixing` label was added by
  hand; there is nothing to act on, and the round is not run blind.
- **Commits the loop did not push.** If you push to the branch, the loop
  leaves it alone rather than committing on top of your work. The check is
  against the session record's `head_sha` — the tip the loop itself last
  pushed — because the *commit author* cannot answer it: the loop's own
  commits carry the ambient git identity, so "authored by Hevi" is true of
  every commit on the branch. With no record there is no answer, and the
  comment says the check could not be made rather than implying it passed.
- **No commits produced.** A legitimate outcome — the fixer may have concluded
  the review was wrong — but not one the cycle can advance from.
- **A red gate.** `swift build` and `verify-narration.sh` run after the round,
  exactly as they do after an implementing run.

The commits are pushed **even when the gate is red**. They are where the round
got to, and stranding them in a worktree on this machine is how an hour of
work disappears; the label carries the verdict, the branch carries the work.

There is **no auto-merge, ever.** Branch protection stands, and a clean review
means `reviewed`, not merged.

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
GitHub; the fix stage calls the same machinery and owns the
comment/push/label half itself.

## Labels are the state machine

There is no project board in v1, so the labels stand in for its columns:

| label | means |
|---|---|
| `ready` | you have blessed it; this is the loop's input queue and its only gate |
| `in-progress` | claimed by a run |
| `in-review` | on an issue: a PR is open. On a PR: the review stage has not looked yet |
| `fixing` | on a PR: a review found something blocking, and the fix stage has not run yet |
| `reviewed` | on a PR: reviewed, nothing blocking — over to Hevi |
| `needs-decision` | on a PR: reviewed and finished, but it turns on a call only Hevi can make |
| `needs-input` | the run stopped early, the agent has a question, a review failed, or the fix cycle was exhausted |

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
- **The gate excludes two verify scripts on purpose.** `verify-typed.sh` and
  `verify-session.sh` judge a run by byte-slicing a flight recorder that a
  running `SpeechChat.app` also writes to, so unattended they fail confidently
  and wrongly. `verify-narration.sh` needs no microphone, no subprocess and no
  app, which is why it is the one that gates.
- **`verify-layout-loop.sh` does not gate either, and this was established
  rather than assumed** (#113). It reproduces #31's runaway layout loop, so it
  needs a real AppKit window doing real layout: it opens windows on whatever
  display it finds and cannot run headless. It is also deliberately not a
  pass/fail — it reports re-entry counts, because the unfixed code's measured
  range spans 7 to 424 in a single pass and a boolean cut through that would
  fail the gate at random. Hand-run, alongside `verify-typed.sh`.

The agent is also told never to run `./make-app.sh` — it force-quits any
running SpeechChat, which on this machine is a live dogfooding session.

## Not here yet

The project board, a dedicated macOS user account (#65), live mic-and-speaker
verification, and the launchd timer. All of them are described in the vault
note; none of them are here yet, on purpose.

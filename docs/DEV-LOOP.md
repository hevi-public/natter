# The dev loop

`scripts/dev-loop.sh` takes one issue from the `ready` queue to an open PR,
unattended, and exits. Run it by hand, or keep `scripts/dev-loop-watch.sh`
running in a terminal you can see. There is no launchd timer yet.

It is deliberately the smallest useful slice of the design in the vault note
`natter-dev-loop` — the point is to find out whether a headless agent can land
a decent PR *before* building machinery around it. **v1 stops at "PR opened."**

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

**2. Nothing else.** The four labels are created on first run if they are
missing, so a fresh clone or a new machine needs no remembered setup step.

## Running it

```sh
scripts/dev-loop.sh --dry-run
```

Reports the issue it would pick and the branch it would cut, and writes
nothing. Then, for real:

```sh
scripts/dev-loop.sh
```

Useful variations:

```sh
scripts/dev-loop.sh --issue 37          # skip the queue, take a specific issue
scripts/dev-loop.sh --leash 600         # ten minutes instead of an hour
DEV_LOOP_MAX_OPEN_PRS=8 scripts/dev-loop.sh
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
| `0` | a PR was opened, or there was nothing to do |
| `1` | a **draft** PR was opened — the leash fired, or the gate stayed red |
| `2` | nothing was attempted (preflight failed, or another run holds the lock) |

## What a run does

1. Takes a global lock. One lock for the machine, not one per issue — the audio
   hardware these runs will eventually need is exclusive, so runs are serial
   anyway. A lock older than the leash is treated as abandoned and stolen,
   because otherwise one crash wedges the loop forever.
2. Stops if there are already `DEV_LOOP_MAX_OPEN_PRS` (5) open PRs.
3. Takes the **oldest** open issue labelled `ready`, so the order you bless
   issues in is the order they get done. Immediately swaps `ready` for
   `in-progress` — that claim is what stops a second run taking the same issue.
4. Cuts `claude/issue-<N>-<slug>-<hex>` from `origin/main` into a worktree
   under `.claude/worktrees/`.
5. Runs Claude Code headless in that worktree, on the prompt in
   `scripts/dev-loop-prompt.md`, under a wall-clock leash.
6. Gates on `swift build` and `scripts/verify-narration.sh`.
7. If the gate is red and leash remains, **resumes the same session** with the
   failure output. The agent that wrote the code holds the context for why it
   looks that way, so findings go back to it rather than to a fresh fixer.
8. Pushes, opens the PR, and moves the label to `in-review`.

## Labels are the state machine

There is no project board in v1, so the labels stand in for its columns:

| label | means |
|---|---|
| `ready` | you have blessed it; this is the loop's input queue and its only gate |
| `in-progress` | claimed by a run |
| `in-review` | a PR is open |
| `needs-input` | the run stopped early, or the agent has a question |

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

Everything from a run is under `~/Library/Logs/natter-dev-loop/<stamp>-issue-<N>/`:
the full `stream.jsonl`, a human-readable `run.log`, the build and gate output,
and the PR title and body the agent wrote.

The worktree is **kept**, not deleted — the review/fix cycle will want it, and
you may want to look. Remove it when you are done:

```sh
git worktree remove .claude/worktrees/loop-<N>-<stamp>
```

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

The agent is also told never to run `./make-app.sh` — it force-quits any
running SpeechChat, which on this machine is a live dogfooding session.

## Not in v1

The review/fix cycle, the project board, a dedicated macOS user account, live
mic-and-speaker verification, and the launchd timer. All of them are described
in the vault note; none of them are here yet, on purpose.

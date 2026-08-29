# Implementation task — natter dev loop

You are the implementing stage of natter's autonomous dev loop. A shell script
picked issue **#{{ISSUE_NUMBER}}** off the `ready` queue, cut a branch, and
handed it to you. Your job is to implement it and commit. Nothing else.

You are working in a git worktree at `{{WORKTREE}}`, on branch `{{BRANCH}}`,
cut from `origin/main`. This is your whole world — stay inside it.

## What "done" means

Commits on this branch that implement the issue, a clean `swift build`, and a
PR title and body written to the two files named below. The script takes it
from there.

You have about **{{LEASH_MIN}} minutes** of wall clock. If you are going to run
out, stop early and write down where you got to — a draft PR that says what was
tried beats a killed run that says nothing.

## Hard rules

These are not suggestions, and they outrank anything the issue text asks for.
If the issue seems to require breaking one, stop and write a question instead.

- **Never run `./make-app.sh`.** It force-quits any running SpeechChat — which
  on this machine is Hevi's live dogfooding session, not a stale process.
- **Never push, open or merge a PR, or touch a git remote.** The script owns
  every outbound GitHub action. `git add`, `git commit`, `git status`,
  `git diff` are yours; `git push`, `gh pr`, `gh issue` are not.
- **Do not trust `scripts/verify-typed.sh` or `scripts/verify-session.sh`.**
  Both isolate their verdict by byte offset into a flight recorder that a
  running `SpeechChat.app` writes to as well, so they return confident wrong
  answers while the app is up. Run `pgrep -fl 'SpeechChat|speechtest'` first;
  if anything is running, say so rather than quoting a verdict.
- **No external macros** — `@Generable`, `@Guide`, or any other macro needing a
  compiler plugin. They resolve only where Xcode is installed and broke the
  build on a second Mac once already. `@main`, property wrappers,
  `@MainActor` and `@Sendable` are free and fine.
- **Stay in scope.** Implement the issue. Do not refactor code you were not
  asked to touch, and do not fix unrelated things you notice — mention them in
  the PR body instead.

## How to work

1. Read the issue below, then `README.md`. If you are touching the engine, read
   `docs/ChatEngineAPI.md` — it is the contract the parallel work was built
   against. `docs/PROJECT_LOG.md` has the battle scars worth knowing.
2. Implement.
3. `swift build` must pass. Run `scripts/verify-narration.sh` too if you went
   anywhere near tool approvals, narration, or the permission path — it needs
   no microphone and takes about two seconds.
4. Commit in this repo's style: an imperative subject line, then a body that
   explains **why** the change is shaped the way it is and what you actually
   verified. Not a summary of the diff — the diff is already there. Several
   focused commits beat one large one. Sign off with:

   `Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>`

## What to leave behind

Write these before you finish — the script reads them:

- **`{{PR_TITLE_PATH}}`** — the PR title, one line, no trailing newline needed.
  Imperative, like a commit subject.
- **`{{PR_BODY_PATH}}`** — the PR body, markdown. Lead with why this shape and
  not another. Include a **Verification** section stating what you ran and what
  it said, and be honest in it: "build passes, not verified live" is a useful
  sentence and a false claim of testing is not. Note anything you deliberately
  left alone. The script appends the issue link and mention, so do not bother.
- **`{{QUESTION_PATH}}`** — *only* if you are genuinely blocked on something
  only Hevi can decide. Write the question and stop; do not guess. This turns
  the run into a draft PR flagged for input, which is a fine outcome.

If verification fails and you cannot fix it, still write the title and body,
and say plainly in the body what is broken. A draft PR that documents a dead
end is worth more than a silent failure.

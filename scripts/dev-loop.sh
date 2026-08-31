#!/bin/bash
# Autonomous dev loop, v1 — one ready issue, start to finish, then exit.
#
# Picks the oldest open issue labelled `ready`, runs Claude Code headless to
# implement it on a branch off origin/main, gates the result on a build, and
# opens a PR. Run by hand; there is no timer yet. See docs/DEV-LOOP.md.
#
# Usage: dev-loop.sh [--dry-run] [--issue N] [--leash SECONDS]
#
# Exit status is the verdict:
#   0  a PR was opened, or there was nothing to do
#   1  a DRAFT PR was opened — the leash fired, or the gate stayed red
#   2  nothing was attempted (preflight failed, or another run holds the lock)
#
# Three structural choices worth knowing before you change anything here:
#
#   The script runs from the main checkout; the agent runs in a worktree.
#   Bash reads a script lazily, by byte offset, so an agent that edited
#   scripts/dev-loop.sh mid-run would corrupt the shell executing it. Working
#   in a worktree means it edits a different file. It also means this loop
#   never touches your checkout — run it while yours is dirty, or on any
#   branch, and nothing of yours moves.
#
#   The script opens the PR, never the agent. The success path and the
#   leash-fired path then push and open through the same code, which is
#   exactly where a "push the branch and open a draft" fallback otherwise
#   rots unnoticed.
#
#   The labels are the state machine. There is no project board in v1, so
#   `ready` -> `in-progress` -> `in-review`/`needs-input` stands in for the
#   columns. Swapping the label at pickup is also what stops a second run
#   grabbing the same issue.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# ---------------------------------------------------------------- configuration

# launchd will not source ~/.zshrc when the timer arrives, so the token is read
# from a config file as well as the environment. Environment wins.
CONFIG="$HOME/.config/natter-dev-loop/env"
if [ -f "$CONFIG" ]; then
    # shellcheck disable=SC1090
    . "$CONFIG"
fi

REPO=${DEV_LOOP_REPO:-hevi-public/natter}
LEASH=${DEV_LOOP_LEASH:-3600}          # wall clock for the agent, both attempts
GATE_LEASH=${DEV_LOOP_GATE_LEASH:-900} # separate budget: a hung build must not wedge the loop
MAX_OPEN_PRS=${DEV_LOOP_MAX_OPEN_PRS:-5}
MENTION=${DEV_LOOP_MENTION:-hevi-public}
BASE_BRANCH=${DEV_LOOP_BASE:-main}

STATE_DIR="$HOME/Library/Application Support/natter-dev-loop"
LOCK="$STATE_DIR/loop.lock"
LOG_ROOT="$HOME/Library/Logs/natter-dev-loop"

DRY_RUN=0
FORCE_ISSUE=""

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)  DRY_RUN=1 ;;
        --issue)    FORCE_ISSUE=${2:-}; shift ;;
        --leash)    LEASH=${2:-}; shift ;;
        -h|--help)  sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)          echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
    esac
    shift
done

# ---------------------------------------------------------------------- logging

RUN_LOG=""
log() {
    local line
    line=$(printf '%s  %s' "$(date -u '+%H:%M:%S')" "$*")
    echo "$line"
    [ -n "$RUN_LOG" ] && echo "$line" >> "$RUN_LOG"
    return 0
}
fail() { log "ABORT: $*"; exit 2; }

# Every GitHub write goes out as hevi-claudebot, so the loop's work is
# distinguishable from Hevi's own in the history. gh reads GH_TOKEN.
gh_() { GH_TOKEN="$GITHUB_CLAUDEBOT_TOKEN" command gh "$@"; }

# --------------------------------------------------------------------- preflight

for tool in gh claude swift git jq; do
    command -v "$tool" >/dev/null 2>&1 || fail "$tool is not on PATH"
done

if [ -z "${GITHUB_CLAUDEBOT_TOKEN:-}" ]; then
    fail "GITHUB_CLAUDEBOT_TOKEN is unset.
       The loop acts as hevi-claudebot, so it needs that account's token.
       Export it from your shell profile, or write it to $CONFIG"
fi

gh_ auth status >/dev/null 2>&1 || fail "the token in GITHUB_CLAUDEBOT_TOKEN was rejected by GitHub"

mkdir -p "$STATE_DIR" "$LOG_ROOT" || fail "could not create $STATE_DIR"

# The worktrees belong to the MAIN checkout, not to whichever checkout this
# script was invoked from — running it from inside a worktree would otherwise
# nest worktrees inside worktrees. The prompt still comes from $ROOT, so a
# branch can test its own copy.
MAIN=$(dirname "$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)")
[ -d "$MAIN" ] || fail "could not locate the main checkout from $ROOT"
[ "$MAIN" = "$ROOT" ] || log "invoked from a worktree; worktrees and git operations use $MAIN"

git -C "$MAIN" fetch --quiet origin || fail "git fetch origin failed"

# .claude/worktrees/ is ignored through .git/info/exclude, which is local and
# uncommitted — a fresh clone (the dedicated user account, soon) would commit
# every worktree as untracked junk. Cheap to guarantee rather than document.
EXCLUDE=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)/info/exclude
if ! grep -qx '.claude/worktrees/' "$EXCLUDE" 2>/dev/null; then
    echo '.claude/worktrees/' >> "$EXCLUDE"
    log "added .claude/worktrees/ to $EXCLUDE"
fi

# The label set is created on demand rather than by hand, so a new machine or a
# fresh clone needs no setup step it can forget.
ensure_label() {
    gh_ label list --repo "$REPO" --search "$1" --json name \
        --jq '.[].name' 2>/dev/null | grep -qx "$1" && return 0
    # --dry-run promises to write nothing, and creating a label is a write.
    [ "$DRY_RUN" = "1" ] && { log "would create label: $1"; return 0; }
    gh_ label create "$1" --repo "$REPO" --description "$2" --color "$3" >/dev/null 2>&1 \
        && log "created label: $1"
}

# ------------------------------------------------------------------------- lock

# One global lock, not one per issue: the audio hardware these runs eventually
# need is exclusive, so runs are serial anyway. mkdir is the atomic primitive —
# macOS has no flock(1).
take_lock() {
    if mkdir "$LOCK" 2>/dev/null; then
        date +%s > "$LOCK/started-at"
        echo $$ > "$LOCK/pid"
        return 0
    fi
    # Anything other than "the directory is already there" is a real error,
    # not a lock to be stolen.
    [ -d "$LOCK" ] || { log "cannot create $LOCK"; return 1; }
    # A run SIGKILLed between mkdir and the timestamp leaves no started-at.
    # The directory's own mtime answers both cases correctly: old means
    # abandoned, and a lock being created right now is left alone.
    local started age
    started=$(cat "$LOCK/started-at" 2>/dev/null)
    [ -z "$started" ] && started=$(stat -f %m "$LOCK" 2>/dev/null || echo 0)
    age=$(( $(date +%s) - started ))
    # A crash mid-run leaves the lock behind; without this the loop wedges
    # forever on the first failure.
    if [ "$age" -gt "$LEASH" ]; then
        log "stealing a lock abandoned ${age}s ago (older than the ${LEASH}s leash)"
        date +%s > "$LOCK/started-at"
        echo $$ > "$LOCK/pid"
        return 0
    fi
    log "another run has held the lock for ${age}s — nothing to do"
    return 1
}

release_lock() { [ -n "${LOCK_HELD:-}" ] && rm -rf "$LOCK"; }
trap release_lock EXIT

# ------------------------------------------------------------------------ leash

# macOS ships neither timeout(1) nor gtimeout, so the watchdog is hand-rolled.
# `set -m` puts the child in its own process group, so the kill reaches the
# whole tree — a bare kill would leave an orphaned `swift build` running.
LEASH_FIRED=0
run_leashed() {
    local secs=$1 marker=$2; shift 2
    LEASH_FIRED=0
    rm -f "$marker"
    set -m
    "$@" &
    local cpid=$!
    set +m
    ( sleep "$secs"
      : > "$marker"
      kill -TERM "-$cpid" 2>/dev/null
      sleep 10
      kill -KILL "-$cpid" 2>/dev/null ) &
    local wpid=$!
    wait "$cpid"; local rc=$?
    kill "$wpid" 2>/dev/null
    wait "$wpid" 2>/dev/null
    [ -f "$marker" ] && LEASH_FIRED=1
    return $rc
}

# ------------------------------------------------------------------- pick a job

take_lock || exit 0
LOCK_HELD=1

ensure_label ready       "Blessed for the dev loop — its input queue"   "0e8a16"
ensure_label in-progress "Claimed by the dev loop"                      "fbca04"
ensure_label in-review   "Dev loop opened a PR"                         "1d76db"
ensure_label needs-input "Dev loop is blocked and needs Hevi"           "d93f0b"

OPEN_PRS=$(gh_ pr list --repo "$REPO" --state open --json number --jq 'length' 2>/dev/null || echo 0)
if [ "$OPEN_PRS" -ge "$MAX_OPEN_PRS" ]; then
    log "$OPEN_PRS open PRs, cap is $MAX_OPEN_PRS — not picking up new work"
    exit 0
fi

# Oldest first, so the order Hevi blesses issues in is the order they are done.
if [ -n "$FORCE_ISSUE" ]; then
    ISSUE_JSON=$(gh_ issue view "$FORCE_ISSUE" --repo "$REPO" --json number,title,body 2>/dev/null)
else
    ISSUE_JSON=$(gh_ issue list --repo "$REPO" --state open --limit 1 \
        --search "label:ready sort:created-asc" --json number,title,body \
        --jq '.[0]' 2>/dev/null)
fi

if [ -z "$ISSUE_JSON" ] || [ "$ISSUE_JSON" = "null" ]; then
    log "nothing labelled ready — nothing to do"
    exit 0
fi

NUM=$(printf '%s' "$ISSUE_JSON"   | jq -r '.number')
TITLE=$(printf '%s' "$ISSUE_JSON" | jq -r '.title')

SLUG=$(printf '%s' "$TITLE" | tr '[:upper:]' '[:lower:]' \
        | sed -e 's/[^a-z0-9]\{1,\}/-/g' -e 's/^-//' -e 's/-$//')
# Truncate on a word boundary — branch names get read by people.
[ ${#SLUG} -gt 40 ] && SLUG=$(printf '%s' "$SLUG" | cut -c1-40 | sed 's/-[^-]*$//')
BRANCH="claude/issue-${NUM}-${SLUG}-$(openssl rand -hex 3)"
WT="$MAIN/.claude/worktrees/loop-${NUM}-$(date -u +%H%M%S)"

if [ "$DRY_RUN" = "1" ]; then
    log "DRY RUN — would take #$NUM: $TITLE"
    log "  branch   $BRANCH"
    log "  worktree $WT"
    log "  open PRs $OPEN_PRS of $MAX_OPEN_PRS   leash ${LEASH}s"
    exit 0
fi

RUN_DIR="$LOG_ROOT/$(date -u +%Y%m%dT%H%M%SZ)-issue-$NUM"
mkdir -p "$RUN_DIR"
RUN_LOG="$RUN_DIR/run.log"
log "picked #$NUM: $TITLE"
log "logs: $RUN_DIR"

printf '%s' "$ISSUE_JSON" | jq -r '.body' > "$RUN_DIR/issue-body.md"

# Claim it before doing any work: this is the v1 stand-in for moving the card
# to In progress, and it is what makes a second run pick something else.
gh_ issue edit "$NUM" --repo "$REPO" --remove-label ready --add-label in-progress >/dev/null 2>&1 \
    && log "claimed #$NUM (ready -> in-progress)"

# --------------------------------------------------------------------- worktree

git -C "$MAIN" worktree add --quiet -b "$BRANCH" "$WT" "origin/$BASE_BRANCH" \
    || fail "could not create worktree $WT"
log "worktree $WT on $BRANCH"

# ------------------------------------------------------------------- the agent

export DEV_LOOP_PR_TITLE="$RUN_DIR/pr-title.txt"
export DEV_LOOP_PR_BODY="$RUN_DIR/pr-body.md"
export DEV_LOOP_QUESTION="$RUN_DIR/question.md"
export DEV_LOOP_ISSUE="$NUM"

LEASH_MIN=$(( LEASH / 60 ))
{
    sed -e "s|{{ISSUE_NUMBER}}|$NUM|g" \
        -e "s|{{BRANCH}}|$BRANCH|g" \
        -e "s|{{WORKTREE}}|$WT|g" \
        -e "s|{{PR_TITLE_PATH}}|$DEV_LOOP_PR_TITLE|g" \
        -e "s|{{PR_BODY_PATH}}|$DEV_LOOP_PR_BODY|g" \
        -e "s|{{QUESTION_PATH}}|$DEV_LOOP_QUESTION|g" \
        -e "s|{{LEASH_MIN}}|$LEASH_MIN|g" \
        "$ROOT/scripts/dev-loop-prompt.md"
    # The issue text is concatenated, never interpolated into a command — an
    # issue body is arbitrary text and must not be able to reach the shell.
    printf '\n\n---\n\n# Issue #%s — %s\n\n' "$NUM" "$TITLE"
    cat "$RUN_DIR/issue-body.md"
} > "$RUN_DIR/prompt.md"

SESSION_ID=$(uuidgen | tr '[:upper:]' '[:lower:]')

agent_run() {
    ( cd "$WT" && claude -p \
        --session-id "$SESSION_ID" \
        --permission-mode bypassPermissions \
        --output-format stream-json --verbose \
        < "$RUN_DIR/prompt.md" \
        >> "$RUN_DIR/stream.jsonl" 2>> "$RUN_DIR/agent-stderr.log" )
}

agent_resume() {
    ( cd "$WT" && claude -p \
        --resume "$SESSION_ID" \
        --permission-mode bypassPermissions \
        --output-format stream-json --verbose \
        < "$RUN_DIR/retry.md" \
        >> "$RUN_DIR/stream.jsonl" 2>> "$RUN_DIR/agent-stderr.log" )
}

STARTED=$(date +%s)
log "running the agent (leash ${LEASH}s, session $SESSION_ID)"
run_leashed "$LEASH" "$RUN_DIR/leash-fired" agent_run
AGENT_RC=$?
AGENT_LEASH_FIRED=$LEASH_FIRED
[ "$AGENT_LEASH_FIRED" = "1" ] && log "LEASH FIRED after ${LEASH}s — the agent was killed"
log "agent exited $AGENT_RC after $(( $(date +%s) - STARTED ))s"

# ------------------------------------------------------------------------- gate

# swift build is the hard gate. verify-narration.sh is the one probe safe to
# run unattended here: no microphone, no subprocess, ~2s. verify-typed.sh and
# verify-session.sh are deliberately absent — a running SpeechChat.app corrupts
# the log slice they judge by, so they fail confidently and wrongly.
GATE_NOTE=""
# run_leashed backgrounds what it is given, so gate() runs in a subshell and
# anything it assigns dies there. The reason travels back by file instead —
# without this every draft PR explained itself as "the gate failed: ".
gate() {
    ( cd "$WT" && swift build ) > "$RUN_DIR/gate-build.log" 2>&1 || {
        echo "swift build failed" > "$RUN_DIR/gate-note.txt"; return 1; }
    if [ -x "$WT/scripts/verify-narration.sh" ]; then
        ( cd "$WT" && ./scripts/verify-narration.sh ) > "$RUN_DIR/gate-narration.log" 2>&1 || {
            echo "scripts/verify-narration.sh failed" > "$RUN_DIR/gate-note.txt"; return 1; }
    fi
    return 0
}

run_gate() {
    rm -f "$RUN_DIR/gate-note.txt"
    run_leashed "$GATE_LEASH" "$RUN_DIR/gate-leash-fired" gate
    local rc=$?
    GATE_NOTE=$(cat "$RUN_DIR/gate-note.txt" 2>/dev/null)
    # A gate that ran out of time is not the agent hitting its leash; keep the
    # two apart so the draft PR says which one actually happened.
    if [ -f "$RUN_DIR/gate-leash-fired" ]; then
        GATE_NOTE="the build ran past ${GATE_LEASH}s and was killed"
        rc=1
    fi
    return $rc
}

log "gate: swift build + verify-narration.sh"
run_gate
GATE_RC=$?

# Second attempt, on the same session rather than a fresh one: the agent that
# wrote the code holds the context for why it looks that way. This is the
# "two failed verification attempts" half of the leash.
REMAINING=$(( LEASH - ( $(date +%s) - STARTED ) ))
if [ "$GATE_RC" -ne 0 ] && [ "$AGENT_LEASH_FIRED" = "0" ] && [ "$REMAINING" -gt 300 ]; then
    log "gate red ($GATE_NOTE) — one more attempt, ${REMAINING}s of leash left"
    {
        printf 'The verification gate failed: %s\n\n' "$GATE_NOTE"
        printf 'Fix it and commit. Output follows (last 100 lines).\n\n```\n'
        tail -n 100 "$RUN_DIR/gate-build.log" "$RUN_DIR/gate-narration.log" 2>/dev/null
        printf '\n```\n'
    } > "$RUN_DIR/retry.md"
    run_leashed "$REMAINING" "$RUN_DIR/leash-fired" agent_resume
    AGENT_LEASH_FIRED=$LEASH_FIRED
    log "retry exited $? — re-running the gate"
    run_gate
    GATE_RC=$?
elif [ "$GATE_RC" -ne 0 ]; then
    log "gate red ($GATE_NOTE) — no leash left for a second attempt"
fi

[ "$GATE_RC" -eq 0 ] && log "gate GREEN" || log "gate RED: $GATE_NOTE"

# ---------------------------------------------------------------- capture work

# An agent killed mid-edit leaves work uncommitted. Committing it is what makes
# the difference between a draft PR that shows where it got to and an hour
# thrown away.
if [ -n "$(git -C "$WT" status --porcelain)" ]; then
    log "uncommitted changes left behind — committing them as work in progress"
    git -C "$WT" add -A
    git -C "$WT" commit --quiet -m "WIP: dev loop stopped before this was committed

The run hit its leash or its gate with these changes unstaged. Kept so the
draft PR shows where it got to rather than discarding the work.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>" || true
fi

COMMITS=$(git -C "$WT" rev-list --count "origin/$BASE_BRANCH..HEAD")
log "$COMMITS commit(s) on $BRANCH"

if [ "$COMMITS" -eq 0 ]; then
    log "no commits — not opening a PR"
    {
        printf '@%s the dev loop picked this up and produced no commits.\n\n' "$MENTION"
        printf 'Agent exit %s, gate %s.\n\n' "$AGENT_RC" "${GATE_NOTE:-not reached}"
        [ -f "$DEV_LOOP_QUESTION" ] && { printf -- '---\n\n'; cat "$DEV_LOOP_QUESTION"; }
        printf '\nRun log: `%s`\n' "$RUN_DIR"
    } > "$RUN_DIR/issue-comment.md"
    gh_ issue comment "$NUM" --repo "$REPO" --body-file "$RUN_DIR/issue-comment.md" >/dev/null 2>&1
    gh_ issue edit "$NUM" --repo "$REPO" --remove-label in-progress --add-label needs-input >/dev/null 2>&1
    # worktree add created the branch; with no commits on it there is nothing
    # to keep, and a run a week from now should not wade through the litter.
    git -C "$MAIN" worktree remove --force "$WT" 2>/dev/null
    git -C "$MAIN" branch -D "$BRANCH" >/dev/null 2>&1
    exit 1
fi

# --------------------------------------------------------------------- push, PR

# Push as the bot too, so the branch and the PR carry one identity. The token
# reaches git through the askpass helper's environment — never through argv,
# where ps would show it, nor a remote URL, where the reflog would keep it.
# The empty credential.helper clears the list, or the keychain would answer
# first as hevi-public.
ASKPASS=$(mktemp -t dev-loop-askpass)
printf '#!/bin/sh\ncase "$1" in Username*) echo x-access-token ;; *) printf %%s "$GITHUB_CLAUDEBOT_TOKEN" ;; esac\n' > "$ASKPASS"
chmod 700 "$ASKPASS"

if GIT_ASKPASS="$ASKPASS" GIT_TERMINAL_PROMPT=0 GITHUB_CLAUDEBOT_TOKEN="$GITHUB_CLAUDEBOT_TOKEN" \
    git -C "$WT" -c credential.helper= push --quiet -u origin "$BRANCH" 2>>"$RUN_LOG"; then
    log "pushed $BRANCH as hevi-claudebot"
else
    # Never let an hour of work die on a credentials detail: fall back to
    # whatever git is already configured with and say so.
    log "bot push failed — retrying with the ambient git credentials"
    git -C "$WT" push --quiet -u origin "$BRANCH" 2>>"$RUN_LOG" \
        || { log "push failed entirely; branch is local only at $WT"; rm -f "$ASKPASS"; exit 1; }
fi
rm -f "$ASKPASS"

DRAFT=""
REASON=""
if [ "$AGENT_LEASH_FIRED" = "1" ]; then DRAFT="--draft"; REASON="the run hit its ${LEASH}s leash"; fi
if [ "$GATE_RC" -ne 0 ];      then DRAFT="--draft"; REASON="${REASON:+$REASON, and }the gate is red: $GATE_NOTE"; fi
if [ -f "$DEV_LOOP_QUESTION" ]; then DRAFT="--draft"; REASON="${REASON:+$REASON, and }the agent has a question"; fi

if [ -s "$DEV_LOOP_PR_TITLE" ]; then
    PR_TITLE=$(head -n 1 "$DEV_LOOP_PR_TITLE")
else
    PR_TITLE="$TITLE"
    log "the agent wrote no PR title — using the issue title"
fi
[ -n "$DRAFT" ] && PR_TITLE="WIP: $PR_TITLE"

PR_BODY="$RUN_DIR/pr-body-final.md"
{
    if [ -s "$DEV_LOOP_PR_BODY" ]; then
        cat "$DEV_LOOP_PR_BODY"
    else
        printf 'Implements #%s.\n\n## Commits\n\n' "$NUM"
        git -C "$WT" log --reverse --format='- %s' "origin/$BASE_BRANCH..HEAD"
    fi
    if [ -n "$DRAFT" ]; then
        printf '\n\n---\n\n## Why this is a draft\n\nThe dev loop stopped early: %s.\n' "$REASON"
        [ -f "$DEV_LOOP_QUESTION" ] && { printf '\n### The agent asks\n\n'; cat "$DEV_LOOP_QUESTION"; }
        printf '\nGate output: `%s`\n' "$RUN_DIR"
    fi
    printf '\n\n---\n\nOpened by natter'"'"'s dev loop (`scripts/dev-loop.sh`) from #%s. ' "$NUM"
    printf 'Nothing merges without @%s.\n\nCloses #%s\n' "$MENTION" "$NUM"
    printf '\n🤖 Generated with [Claude Code](https://claude.com/claude-code)\n'
} > "$PR_BODY"

PR_URL=$(gh_ pr create --repo "$REPO" --base "$BASE_BRANCH" --head "$BRANCH" \
    --title "$PR_TITLE" --body-file "$PR_BODY" $DRAFT 2>>"$RUN_LOG")

if [ -z "$PR_URL" ]; then
    log "gh pr create produced no URL — see $RUN_LOG"
    gh_ issue edit "$NUM" --repo "$REPO" --remove-label in-progress --add-label needs-input >/dev/null 2>&1
    exit 1
fi

log "PR opened: $PR_URL${DRAFT:+ (draft)}"

if [ -n "$DRAFT" ]; then
    gh_ issue edit "$NUM" --repo "$REPO" --remove-label in-progress --add-label needs-input >/dev/null 2>&1
else
    gh_ issue edit "$NUM" --repo "$REPO" --remove-label in-progress --add-label in-review >/dev/null 2>&1
fi

gh_ issue comment "$NUM" --repo "$REPO" \
    --body "The dev loop opened $PR_URL for this.${REASON:+ It is a draft — $REASON.}" >/dev/null 2>&1

echo
log "worktree kept at $WT"
log "  remove with: git -C \"$MAIN\" worktree remove $WT"
[ -n "$DRAFT" ] && exit 1
exit 0

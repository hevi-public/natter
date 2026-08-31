#!/bin/bash
# Autonomous dev loop — one unit of work per run, then exit.
#
# A run drains the later stage first: if a PR the loop opened is waiting for
# review, it reviews that — fresh session, one comment — and exits. Otherwise
# it picks the oldest open issue labelled `ready`, runs Claude Code headless
# to implement it on a branch off origin/main, gates the result on a build,
# and opens a PR. Run by hand; there is no timer yet. See docs/DEV-LOOP.md.
#
# Usage: dev-loop.sh [--dry-run] [--issue N] [--pr N] [--leash SECONDS]
#
#   --issue N   implement issue N, skipping the queue and the review drain
#   --pr N      review PR N regardless of its labels, and exit
#
# Exit status is the verdict:
#   0  a PR was opened or a review posted, or there was nothing to do — the
#      queue is empty, the PR cap is hit, or another run holds the lock
#   1  stopped early and flagged for Hevi — a DRAFT PR (leash fired, or the
#      gate stayed red), a run that produced no commits, or a review, a label
#      swap or a push that could not be delivered
#   2  the script itself failed — bad arguments, preflight, or a step it
#      depends on, like creating the worktree; never the agent's work
#
# Four structural choices worth knowing before you change anything here:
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
#   grabbing the same issue. The PR the loop opens now carries `in-review`
#   itself — that label is the review stage's input queue, and swapping it
#   to `reviewed` when the comment lands is what stops the same PR being
#   reviewed twice. A PR whose swap failed is pinged once and then skipped:
#   the skip keys on the ping comment already sitting on the PR — not on
#   local state, and not on another label whose own swap could fail — so one
#   stuck PR cannot pin the review stage while the ready queue starves (#84).
#   Each later run retries the swap itself before skipping — three API calls,
#   no review burned — so a transient failure heals on the next tick (#86).
#   A retry that dequeues the PR says so in a comment, because it may be
#   reverting a hand relabel (#80, #89); under --dry-run it is only reported,
#   never made — dry-run reports, it never heals (#89).
#
#   The reviewer is always a fresh session; the fixer is always the same one.
#   A red gate resumes the session that wrote the code, because it holds the
#   context for why the code looks that way. A review has to come from a
#   session holding none of that context, or it is the author marking its
#   own homework. Same rule, pointed in opposite directions.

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
REVIEW_LEASH=${DEV_LOOP_REVIEW_LEASH:-1800} # a review is read-and-comment; half the implementing leash
MAX_OPEN_PRS=${DEV_LOOP_MAX_OPEN_PRS:-5}
MENTION=${DEV_LOOP_MENTION:-hevi-public}
BASE_BRANCH=${DEV_LOOP_BASE:-main}
# The account gh_ writes as. The ping-skip trusts only comments this account
# authored — change it if GITHUB_CLAUDEBOT_TOKEN ever belongs to someone else.
BOT_LOGIN=${DEV_LOOP_BOT_LOGIN:-hevi-claudebot}

STATE_DIR="$HOME/Library/Application Support/natter-dev-loop"
LOCK="$STATE_DIR/loop.lock"
LOG_ROOT="$HOME/Library/Logs/natter-dev-loop"

DRY_RUN=0
FORCE_ISSUE=""
FORCE_PR=""

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)  DRY_RUN=1 ;;
        --issue)    FORCE_ISSUE=${2:-}; shift ;;
        --pr)       FORCE_PR=${2:-}; shift ;;
        --leash)    LEASH=${2:-}; shift ;;
        -h|--help)  sed -n '2,50p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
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
    if gh_ label create "$1" --repo "$REPO" --description "$2" --color "$3" >/dev/null 2>&1; then
        log "created label: $1"
    else
        log "WARNING: label '$1' is missing and could not be created — swaps that need it will fail"
    fi
}

# The review stage's label swap is its dequeue: a PR still carrying in-review
# is re-reviewed every tick, and because reviews run before pickups, the ready
# queue starves behind it (#79). The original two `gh pr edit` calls sent
# their errors to /dev/null and never landed a single label event — gh pr
# edit pre-fetches PR metadata and has a history of failing on label edits
# that plain issue edits survive (cli/cli#4631). So: the REST labels API,
# under which a PR is just an issue — same calls that demonstrably work for
# the issue swaps — with errors kept, and the outcome judged by reading the
# labels back. The read-back is the verdict; the writes are only attempts.
#
# The two failure modes are kept apart because they mean different things and
# the ping must not claim one when the other happened (#84): 1 means $remove
# is still on (or the read-back failed and nothing is provable) — the PR is
# still queued and would be re-reviewed; 2 means $remove came off but $add
# never landed — the PR has LEFT the queue and only the marker is missing.
swap_pr_labels() {
    # The selection loop's retry calls this before any RUN_DIR exists; under
    # set -u a bare $RUN_DIR would kill the whole script right there.
    local pr=$1 add=$2 remove=$3 swap_log="${RUN_DIR:-$LOG_ROOT}/label-swap.log" labels
    gh_ api --method POST "repos/$REPO/issues/$pr/labels" -f "labels[]=$add" \
        >>"$swap_log" 2>&1 || log "adding label '$add' to PR #$pr failed — see label-swap.log"
    # A 404 here only means the label was not on the PR — a --pr-forced review
    # of a PR that never carried in-review. The read-back below is the arbiter,
    # so the status is logged but not judged.
    gh_ api --method DELETE "repos/$REPO/issues/$pr/labels/$remove" >>"$swap_log" 2>&1
    if ! labels=$(gh_ api "repos/$REPO/issues/$pr/labels" --jq '[.[].name] | join(", ")' 2>>"$swap_log"); then
        log "LABEL SWAP UNVERIFIED on PR #$pr: the labels could not be read back — treating it as still queued"
        return 1
    fi
    case ", $labels," in
        *", $remove,"*)
            log "LABEL SWAP FAILED on PR #$pr: '$remove' is still on it (labels: $labels)"
            return 1 ;;
        *", $add,"*)
            return 0 ;;
    esac
    log "LABEL SWAP FAILED on PR #$pr: '$remove' came off but '$add' did not stick (labels: ${labels:-none})"
    return 2
}

# One ping, then silence. When a swap leaves a PR stuck in the review queue,
# later runs must not burn a full review run and two comments on it every
# tick — visible is necessary but not sufficient, it also has to be bounded
# (#84). The "already pinged" fact is derived from GitHub, not stored: the
# marker below opens the ping comment, and the skip looks for it there. No
# local state (labels-plus-comments stay the whole state machine, and it
# survives a restart), and no dedicated label, whose own swap could fail in
# exactly the way being handled here.
SWAP_PING_MARKER='<!-- natter-dev-loop: label-swap-failed -->'

# A read that fails errs toward reviewing — that is the status quo, and a
# skip must never be the product of a network blip. Two hazards shape the
# rest (#86). Under pipefail, a reader that quits on the first match (`grep
# -q`) can SIGPIPE a writer with more than a pipe buffer left and turn a
# FOUND marker into exit 141 — self-amplifying, because every spin tick then
# grows the thread that triggers it. So nothing here stops reading early:
# jq always drains its input. And a substring match anywhere in any comment
# would let a comment that merely QUOTES the marker poison the queue —
# likely here, where PRs are routinely about this script and the reviewers
# are agents that quote code. So a ping counts only when $BOT_LOGIN wrote
# it and the marker is the very first thing in the body, which is exactly
# how ping_stuck_pr writes it.
#
# On a match, SWAP_PING_ADD is the label the failed swap meant to add,
# read back out of the ping's own hand-fix command — so the selection loop
# can retry the swap without knowing which call site pinged.
SWAP_PING_ADD=""
pr_swap_already_pinged() {
    local comments body
    SWAP_PING_ADD=""
    comments=$(gh_ api --paginate "repos/$REPO/issues/$1/comments" 2>/dev/null) || return 1
    # --paginate emits one JSON array per page; jq runs the filter once per
    # array, so a marker on any page comes through.
    body=$(printf '%s' "$comments" | jq -r \
        --arg marker "$SWAP_PING_MARKER" --arg bot "$BOT_LOGIN" \
        '[.[] | select((.user.login == $bot) and (.body | startswith($marker)))][0].body // empty' \
        2>/dev/null) || return 1
    [ -n "$body" ] || return 1
    case "$body" in
        *"labels[]=reviewed"*)    SWAP_PING_ADD="reviewed" ;;
        *"labels[]=needs-input"*) SWAP_PING_ADD="needs-input" ;;
    esac
    return 0
}

# The stuck-PR ping: what broke, the hand-fix, and the marker the skip keys
# on. The hand-fix is the REST call the swap itself trusts — NOT `gh pr
# edit`, which is the mechanism that no-ops silently on PR labels (#82); an
# escape hatch must not depend on the thing that broke. $3 is the sentence
# of context that differs by call site.
ping_stuck_pr() {
    local pr=$1 add=$2 lead=$3
    {
        printf '%s\n' "$SWAP_PING_MARKER"
        printf '@%s %s\n\n' "$MENTION" "$lead"
        printf 'This is the only ping: from the next run on, the loop skips this PR instead of reviewing it again, and gets on with other work (#84). Fix the labels by hand over REST — `gh pr edit` is the call that no-ops silently on PR labels (#82):\n\n'
        printf '    gh api --method POST repos/%s/issues/%s/labels -f '"'"'labels[]=%s'"'"'\n' "$REPO" "$pr" "$add"
        printf '    gh api --method DELETE repos/%s/issues/%s/labels/in-review\n\n' "$REPO" "$pr"
        printf 'Then read them back — the failure mode here is a write that reports success and changes nothing:\n\n'
        printf '    gh api repos/%s/issues/%s/labels --jq '"'"'.[].name'"'"'\n\n' "$REPO" "$pr"
        printf 'To force a review despite this ping: `scripts/dev-loop.sh --pr %s`. Swap log: `%s/label-swap.log`\n' "$pr" "$RUN_DIR"
    } > "$RUN_DIR/swap-failed.md"
    if gh_ pr comment "$pr" --repo "$REPO" --body-file "$RUN_DIR/swap-failed.md" >/dev/null 2>&1; then
        log "pinged PR #$pr — later runs will skip it until the labels are fixed"
    else
        # No marker landed, so the next run will re-review and re-try the
        # ping — unbounded again, but only for as long as comments fail too.
        log "pinging PR #$pr failed as well — it stays queued and will be retried"
    fi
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

# ---------------------------------------------------------------- lock, labels

take_lock || exit 0
LOCK_HELD=1

ensure_label ready       "Blessed for the dev loop — its input queue"   "0e8a16"
ensure_label in-progress "Claimed by the dev loop"                      "fbca04"
ensure_label in-review   "Dev loop opened a PR"                         "1d76db"
ensure_label needs-input "Dev loop is blocked and needs Hevi"           "d93f0b"
ensure_label reviewed    "Dev loop posted its review — over to Hevi"    "5319e7"

# ---------------------------------------------------------------- review stage

# Later stages drain before earlier ones start: a PR waiting for review is
# looked for BEFORE the ready queue, so work in flight finishes before new
# work begins and the queue cannot fan out. It also sits before the open-PR
# cap on purpose — reviewing is how the queue drains, so it must keep running
# exactly when the cap is refusing new pickups.
#
# The queue is the `in-review` label on the PR itself, put there by the PR
# path below. Draft PRs are excluded: a draft is flagged for Hevi already,
# and reviewing a run that stopped early is reviewing half a thing.

if [ -n "$FORCE_PR" ]; then
    REVIEW_JSON=$(gh_ pr view "$FORCE_PR" --repo "$REPO" \
        --json number,title,body,headRefName 2>/dev/null)
    [ -z "$REVIEW_JSON" ] && fail "could not read PR #$FORCE_PR"
elif [ -n "$FORCE_ISSUE" ]; then
    REVIEW_JSON=""   # --issue asks for that issue; do not hijack the run for a review
else
    # Oldest queued PR that has NOT already been pinged for a stuck label
    # swap. A pinged PR gets its swap retried cheaply, then skipped, never
    # re-reviewed: its review and its ping are both on the PR already, so
    # another run adds nothing but a burned review and a longer thread, and
    # skipping lets the loop fall through to the ready queue and keep doing
    # useful work (#84, #86). --pr N overrides.
    REVIEW_JSON=""
    CANDIDATES=$(gh_ pr list --repo "$REPO" --state open --limit 20 \
        --search "label:in-review draft:false sort:created-asc" \
        --json number,title,body,headRefName 2>/dev/null) || CANDIDATES="[]"
    N_CANDIDATES=$(printf '%s' "$CANDIDATES" | jq 'length' 2>/dev/null)
    [ -z "$N_CANDIDATES" ] && N_CANDIDATES=0
    i=0
    while [ "$i" -lt "$N_CANDIDATES" ]; do
        CAND_NUM=$(printf '%s' "$CANDIDATES" | jq -r ".[$i].number")
        if pr_swap_already_pinged "$CAND_NUM"; then
            # One cheap retry of the swap itself before skipping — three API
            # calls, no review burned. The ping fires on the FIRST bad tick,
            # so without this a single blip would cost a mandatory hand-fix;
            # with it a transient failure self-heals and the PR dequeues
            # itself, while a persistent one stays skipped exactly as before
            # (#86). rc=2 also dequeues — only the target label is missing,
            # and the ping already carries that hand-fix.
            #
            # Under --dry-run the retry is reported, never made. The promise
            # to write nothing is only useful if it is unconditional — "except
            # when the write is the fix the ping asked for" is not a contract
            # anyone investigating a stuck loop can rely on (#89).
            if [ "$DRY_RUN" = "1" ]; then
                if [ -n "$SWAP_PING_ADD" ]; then
                    log "DRY RUN — would retry the stuck swap on PR #$CAND_NUM (in-review -> $SWAP_PING_ADD), then skip it"
                else
                    log "DRY RUN — would skip PR #$CAND_NUM (pinged, and its ping names no label to retry)"
                fi
                i=$(( i + 1 ))
                continue
            fi
            RETRY_RC=1
            if [ -n "$SWAP_PING_ADD" ]; then
                swap_pr_labels "$CAND_NUM" "$SWAP_PING_ADD" in-review
                RETRY_RC=$?
            fi
            if [ "$RETRY_RC" -eq 0 ] || [ "$RETRY_RC" -eq 2 ]; then
                if [ "$RETRY_RC" -eq 0 ]; then
                    log "the stuck swap on PR #$CAND_NUM took on retry (in-review -> $SWAP_PING_ADD) — it has dequeued itself"
                    RETRY_OUTCOME="took: \`in-review\` came off and \`$SWAP_PING_ADD\` is on, so the hand-fix in the ping above is no longer needed"
                else
                    log "the retry took 'in-review' off PR #$CAND_NUM though '$SWAP_PING_ADD' did not stick — it has left the queue"
                    RETRY_OUTCOME="half-took: \`in-review\` came off, so this PR has left the review queue, but \`$SWAP_PING_ADD\` did not stick — the ping above still shows the hand-fix for adding it"
                fi
                # The dequeue is a state change, and if `in-review` was put
                # back by hand it was a human edit the retry just reverted —
                # either way it gets a signal, not a silent swap (#80, #89).
                # Bounded: a dequeued PR is never retried again. A failed
                # comment changes nothing — the labels are already right.
                gh_ pr comment "$CAND_NUM" --repo "$REPO" --body "@$MENTION the dev loop retried the label swap flagged in the ping above, and it $RETRY_OUTCOME.

If you had re-added \`in-review\` by hand to ask for a fresh review, this retry is what undid it — on a pinged PR the loop always retries the swap instead of reviewing, so a relabel gets swapped straight back (#89). \`scripts/dev-loop.sh --pr $CAND_NUM\` is the way to force a fresh review." \
                    >/dev/null 2>&1 \
                    || log "could not comment the retry outcome on PR #$CAND_NUM — the labels changed anyway"
            else
                log "skipping PR #$CAND_NUM — its label swap failed and was pinged already (--pr $CAND_NUM forces a review)"
            fi
            i=$(( i + 1 ))
            continue
        fi
        REVIEW_JSON=$(printf '%s' "$CANDIDATES" | jq -c ".[$i]")
        break
    done
fi

if [ -n "$REVIEW_JSON" ] && [ "$REVIEW_JSON" != "null" ]; then
    PR_NUM=$(printf '%s' "$REVIEW_JSON"  | jq -r '.number')
    PR_TITLE=$(printf '%s' "$REVIEW_JSON" | jq -r '.title')
    HEAD_REF=$(printf '%s' "$REVIEW_JSON" | jq -r '.headRefName')
    WT="$MAIN/.claude/worktrees/review-${PR_NUM}-$(date -u +%H%M%S)"

    if [ "$DRY_RUN" = "1" ]; then
        log "DRY RUN — would review PR #$PR_NUM: $PR_TITLE"
        log "  branch   $HEAD_REF"
        log "  worktree $WT   leash ${REVIEW_LEASH}s"
        exit 0
    fi

    RUN_DIR="$LOG_ROOT/$(date -u +%Y%m%dT%H%M%SZ)-review-pr-$PR_NUM"
    mkdir -p "$RUN_DIR"
    RUN_LOG="$RUN_DIR/run.log"
    log "reviewing PR #$PR_NUM: $PR_TITLE"
    log "logs: $RUN_DIR"

    printf '%s' "$REVIEW_JSON" | jq -r '.body' > "$RUN_DIR/pr-body.md"

    # The issue the PR implements, recovered from the loop's own branch naming.
    # A miss is survivable — the reviewer is told to work from the PR body.
    ISSUE_NUM=$(printf '%s' "$HEAD_REF" | sed -n 's|^claude/issue-\([0-9]\{1,\}\)-.*|\1|p')
    if [ -n "$ISSUE_NUM" ]; then
        gh_ issue view "$ISSUE_NUM" --repo "$REPO" --json body --jq '.body' \
            > "$RUN_DIR/issue-body.md" 2>/dev/null || ISSUE_NUM=""
    fi

    # Detached on purpose, twice over: the branch is still checked out in the
    # implementing run's worktree (which is kept), so a second checkout of it
    # would be refused — and a reviewer has no business committing anyway.
    git -C "$MAIN" worktree add --quiet --detach "$WT" "origin/$HEAD_REF" \
        || fail "could not create worktree $WT at origin/$HEAD_REF"
    log "worktree $WT detached at origin/$HEAD_REF"

    REVIEW_FILE="$RUN_DIR/review-comment.md"
    {
        sed -e "s|{{PR_NUMBER}}|$PR_NUM|g" \
            -e "s|{{ISSUE_NUMBER}}|${ISSUE_NUM:-unknown}|g" \
            -e "s|{{HEAD_BRANCH}}|$HEAD_REF|g" \
            -e "s|{{BASE_BRANCH}}|$BASE_BRANCH|g" \
            -e "s|{{WORKTREE}}|$WT|g" \
            -e "s|{{REVIEW_PATH}}|$REVIEW_FILE|g" \
            -e "s|{{LEASH_MIN}}|$(( REVIEW_LEASH / 60 ))|g" \
            "$ROOT/scripts/dev-loop-review-prompt.md"
        # PR and issue text are concatenated, never interpolated — both are
        # arbitrary text and must not be able to reach the shell.
        printf '\n\n---\n\n# The PR under review — #%s: %s\n\n' "$PR_NUM" "$PR_TITLE"
        printf '## What its body claims\n\n'
        cat "$RUN_DIR/pr-body.md"
        if [ -n "$ISSUE_NUM" ]; then
            printf '\n\n---\n\n# The issue it implements — #%s\n\n' "$ISSUE_NUM"
            cat "$RUN_DIR/issue-body.md"
        else
            printf '\n\n---\n\nThe source issue could not be identified from the branch name; review against the PR body alone.\n'
        fi
    } > "$RUN_DIR/prompt.md"

    # A fresh session id, and no --resume anywhere near it: this is the whole
    # point of the stage. The implementing session would defend its own code.
    SESSION_ID=$(uuidgen | tr '[:upper:]' '[:lower:]')
    review_run() {
        ( cd "$WT" && claude -p \
            --session-id "$SESSION_ID" \
            --permission-mode bypassPermissions \
            --output-format stream-json --verbose \
            < "$RUN_DIR/prompt.md" \
            >> "$RUN_DIR/stream.jsonl" 2>> "$RUN_DIR/agent-stderr.log" )
    }

    STARTED=$(date +%s)
    log "running the reviewer (leash ${REVIEW_LEASH}s, fresh session $SESSION_ID)"
    run_leashed "$REVIEW_LEASH" "$RUN_DIR/leash-fired" review_run
    REVIEW_RC=$?
    [ "$LEASH_FIRED" = "1" ] && log "LEASH FIRED after ${REVIEW_LEASH}s — the reviewer was killed"
    log "reviewer exited $REVIEW_RC after $(( $(date +%s) - STARTED ))s"

    # A reviewer killed mid-thought may still have written the file — post
    # what exists. The script posts, never the agent, for the same reason the
    # script opens PRs: every GitHub write on one identity, one code path.
    if [ -s "$REVIEW_FILE" ]; then
        {
            cat "$REVIEW_FILE"
            printf '\n\n---\n\nReview by natter'"'"'s dev loop (`scripts/dev-loop.sh`), '
            printf 'in a fresh session that did not write this code. '
            printf 'It comments only — nothing merges without @%s.\n' "$MENTION"
        } > "$RUN_DIR/review-final.md"
        if gh_ pr comment "$PR_NUM" --repo "$REPO" --body-file "$RUN_DIR/review-final.md" >/dev/null 2>&1; then
            log "review posted on PR #$PR_NUM"
            swap_pr_labels "$PR_NUM" reviewed in-review
            SWAP_RC=$?
            if [ "$SWAP_RC" -eq 0 ]; then
                log "PR #$PR_NUM dequeued (in-review -> reviewed)"
                git -C "$MAIN" worktree remove --force "$WT" 2>/dev/null
                exit 0
            fi
            if [ "$SWAP_RC" -eq 2 ]; then
                # in-review came off, so the loop moves on by itself and
                # nothing spins — only the `reviewed` marker is missing. The
                # ping must say exactly that and no more: claiming "every run
                # re-reviews this" here would be a stated fact about
                # behaviour that is not true (#71).
                {
                    printf '@%s the review above was posted and this PR has left the review queue — but adding the `reviewed` label failed, so only that marker is missing.\n\n' "$MENTION"
                    printf 'Nothing re-reviews this PR. Add the label by hand over REST (`gh pr edit` no-ops silently on PR labels, #82), then read it back:\n\n'
                    printf '    gh api --method POST repos/%s/issues/%s/labels -f '"'"'labels[]=reviewed'"'"'\n' "$REPO" "$PR_NUM"
                    printf '    gh api repos/%s/issues/%s/labels --jq '"'"'.[].name'"'"'\n\n' "$REPO" "$PR_NUM"
                    printf 'Swap log: `%s/label-swap.log`\n' "$RUN_DIR"
                } > "$RUN_DIR/swap-failed.md"
                gh_ pr comment "$PR_NUM" --repo "$REPO" --body-file "$RUN_DIR/swap-failed.md" >/dev/null 2>&1
            else
                # The review was delivered but the PR is still queued. Say so
                # where Hevi looks — comments demonstrably deliver even when
                # label writes do not — exactly once: the marker in the ping
                # makes every later run skip this PR instead of burning a
                # review on it, and the ready queue keeps moving (#84).
                ping_stuck_pr "$PR_NUM" reviewed \
                    "the review above was posted, but swapping this PR's labels failed — \`in-review\` is still on it, and without this ping every run would re-review it while the ready queue starves (#79)."
            fi
            git -C "$MAIN" worktree remove --force "$WT" 2>/dev/null
            exit 1
        fi
        # Leave `in-review` in place: a failed POST is likely transient, and
        # the label is what makes the next run try again. If GitHub is truly
        # down, the next run's preflight will say so louder.
        log "posting the review failed — leaving the PR queued; see $RUN_DIR"
        git -C "$MAIN" worktree remove --force "$WT" 2>/dev/null
        exit 1
    fi

    # No review came back. Flag the PR rather than retrying forever — the
    # review stage runs before the ready queue, so a PR that reliably breaks
    # its reviewer would otherwise wedge the whole loop.
    log "the reviewer produced no comment — flagging PR #$PR_NUM for Hevi"
    {
        printf '@%s the dev loop'"'"'s review stage ran on this PR and produced no review.\n\n' "$MENTION"
        printf 'Reviewer exit %s%s.\n\nRun log: `%s`\n' "$REVIEW_RC" \
            "$([ "$LEASH_FIRED" = "1" ] && printf ', killed by the %ss leash' "$REVIEW_LEASH")" \
            "$RUN_DIR"
    } > "$RUN_DIR/review-failed.md"
    gh_ pr comment "$PR_NUM" --repo "$REPO" --body-file "$RUN_DIR/review-failed.md" >/dev/null 2>&1
    swap_pr_labels "$PR_NUM" needs-input in-review
    SWAP_RC=$?
    if [ "$SWAP_RC" -eq 1 ]; then
        # Still queued, so without a bound the next run would burn another
        # reviewer on it AND retry this swap, forever. Same rule as the
        # posted-review path: ping once, then skip (#84).
        ping_stuck_pr "$PR_NUM" needs-input \
            "on top of the failed review above, swapping this PR's labels failed too — \`in-review\` is still on it."
    elif [ "$SWAP_RC" -eq 2 ]; then
        log "PR #$PR_NUM left the review queue, but 'needs-input' did not stick — the comment above is the only flag"
    fi
    git -C "$MAIN" worktree remove --force "$WT" 2>/dev/null
    exit 1
fi

# ------------------------------------------------------------------- pick a job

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

# A non-draft PR is labelled `in-review` on the PR itself — that label is the
# review stage's input queue. Drafts are not: they are flagged for Hevi via
# needs-input on the issue, and the reviewer skips half-finished work.
PR_LABEL=""
[ -z "$DRAFT" ] && PR_LABEL="--label in-review"
PR_URL=$(gh_ pr create --repo "$REPO" --base "$BASE_BRANCH" --head "$BRANCH" \
    --title "$PR_TITLE" --body-file "$PR_BODY" $DRAFT $PR_LABEL 2>>"$RUN_LOG")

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

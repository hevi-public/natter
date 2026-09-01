#!/bin/bash
# Autonomous dev loop — one unit of work per run, then exit.
#
# A run drains the latest stage first. If a PR is waiting on a fix — a review
# found something blocking — it resumes the session that wrote the code, gives
# it the review, commits and pushes, and sends the PR back for another look.
# Otherwise, if a PR is waiting for review, it reviews that — fresh session,
# one comment — and exits. Otherwise it picks the oldest open issue labelled
# `ready`, runs Claude Code headless to implement it on a branch off
# origin/main, gates the result on a build, and opens a PR. Run by hand; there
# is no timer yet. See docs/DEV-LOOP.md.
#
# Usage: dev-loop.sh [--dry-run] [--issue N] [--pr N] [--resume-pr N] [--leash SECONDS]
#
#   --issue N      implement issue N, skipping the queue and the review drain
#   --pr N         review PR N regardless of its labels, and exit
#   --resume-pr N  bring back the session that implemented PR N and give it
#                  the task on stdin (default: a bearings check); falls back
#                  to the session that authored the PR, then to a fresh
#                  session, and says which it got
#   --leash SECONDS the agent's wall clock; under --resume-pr it sets the
#                  resume leash (DEV_LOOP_FIX_LEASH) instead
#
# Exit status is the verdict:
#   0  a PR was opened, a review posted, a fix round handed back for review,
#      or a resumed session finished clean,
#      or there was nothing to do — the queue is empty, the PR cap is hit,
#      or another run holds the lock
#   1  stopped early and flagged for Hevi — a DRAFT PR (leash fired, or the
#      gate stayed red), a run that produced no commits, or a review, a label
#      swap or a push that could not be delivered
#   2  the script itself failed — bad arguments, preflight, or a step it
#      depends on, like creating the worktree; never the agent's work
#
# Five structural choices worth knowing before you change anything here:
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
#   `ready` -> `in-progress` -> `in-review` <-> `fixing` -> `reviewed` /
#   `needs-decision` / `needs-input` stands in for the columns. Swapping the label at pickup is also what stops a second run
#   grabbing the same issue. The PR the loop opens now carries `in-review`
#   itself — that label is the review stage's input queue, and swapping it
#   off when the comment lands is what stops the same PR being reviewed
#   twice. Which label it swaps to is the reviewer's verdict: a one-word
#   file the reviewer writes and the script reads, so `reviewed` means
#   "nothing blocks" rather than merely "a review happened". A judgement
#   call goes to `needs-decision`, a defect to `fixing` — the fix stage's own
#   queue, one stage up — and a verdict that is missing, empty or
#   unrecognised is read as the judgement call — never as clean, because
#   the failure has to land on a human and not on "merge me" (#80, #104).
#   A PR whose swap failed is pinged once and then skipped:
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
#   A red gate resumes the session that wrote the code, and so does a fix
#   round days later, because it holds the context for why the code looks that
#   way. A review has to come from a session holding none of that context, or
#   it is the author marking its own homework. Same rule, pointed in opposite
#   directions.
#
#   The review/fix cycle is capped, not run to convergence. Two fix rounds —
#   three reviews — and then the loop stops, labels the PR `needs-input` and
#   says the cycle was exhausted. Two agents can disagree indefinitely and
#   neither gets tired; three reviews of one PR have already produced three
#   verdicts here, one contradicting the other two. Each round costs an agent
#   run AND a review run, so unbounded means unbounded spend, and a change
#   that is not right after two attempts is usually a change whose ISSUE was
#   wrong — a human problem, not a fixing one. The count is derived from
#   GitHub rather than stored: the loop's own review comments on a PR ARE the
#   round number, so there is no counter to fall out of step and no extra
#   label whose swap could fail, and it survives a restart (#88, #90). A
#   `QUESTION` verdict never enters the cycle at all — no amount of agent
#   effort resolves a preference.
#
#   The implementing session outlives its run. When the PR opens, its session
#   id, worktree and two git anchors are written to a per-PR record, because
#   the fix half of the cycle happens days later in another process and must
#   go back to the session that wrote the code (#67). The anchors are the
#   freshness check: a resumed agent's memory is a snapshot, so the briefing
#   diffs then-vs-now and has it re-read exactly what moved, nothing more. A
#   record that cannot be resumed degrades to a documented cold start — a
#   fresh session given the diff, the issue and the PR body — never an error.
#   The record names two sessions, not one: whichever ran last, and the one
#   that authored the PR. A resume walks that chain. Re-anchoring to the
#   latest alone would let a single startup blip retire the author for good,
#   and every later resume would reach the stand-in instead (#94).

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
FIX_LEASH=${DEV_LOOP_FIX_LEASH:-1800}  # a resumed session answers a comment, it does not redo the hour
MAX_OPEN_PRS=${DEV_LOOP_MAX_OPEN_PRS:-5}
# How many fix rounds a PR gets before the loop stops and asks for Hevi. Two
# rounds means three reviews, and the third is the one that gives up: two
# agents can disagree indefinitely and neither gets tired, so the cycle is
# bounded by construction rather than by hoping it converges (#90).
MAX_FIX_ROUNDS=${DEV_LOOP_MAX_FIX_ROUNDS:-2}
MENTION=${DEV_LOOP_MENTION:-hevi-public}
BASE_BRANCH=${DEV_LOOP_BASE:-main}
# The account gh_ writes as. The ping-skip trusts only comments this account
# authored — change it if GITHUB_CLAUDEBOT_TOKEN ever belongs to someone else.
BOT_LOGIN=${DEV_LOOP_BOT_LOGIN:-hevi-claudebot}
# Every claude -p below names this model. Headless claude otherwise inherits
# whatever default the machine happens to have configured — invisible in the
# logs, changeable without touching this repo (#92). Override deliberately,
# never rely on it being absent.
MODEL=${DEV_LOOP_MODEL:-opus}
# The model the prompts tell the agent to give its subagents. Stated, not
# inherited, for exactly the reason above one level down (#92, #99): a subagent
# spawned without a model named picks up an ambient default that no log
# records. Sonnet by default because delegated work is bulk and factual —
# wide searches, log trawls, reading many files for one narrow answer — while
# every judgement stays on $MODEL with the top-level agent.
SUBAGENT_MODEL=${DEV_LOOP_SUBAGENT_MODEL:-sonnet}

STATE_DIR="$HOME/Library/Application Support/natter-dev-loop"
LOCK="$STATE_DIR/loop.lock"
SESSION_DIR="$STATE_DIR/sessions"  # one record per PR — see save_pr_session
LOG_ROOT="$HOME/Library/Logs/natter-dev-loop"

DRY_RUN=0
FORCE_ISSUE=""
FORCE_PR=""
RESUME_PR=""
LEASH_SET=0     # --leash was typed, as opposed to LEASH holding its default

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)  DRY_RUN=1 ;;
        --issue)    FORCE_ISSUE=${2:-}; shift ;;
        --pr)       FORCE_PR=${2:-}; shift ;;
        --resume-pr) RESUME_PR=${2:-}; shift ;;
        --leash)    LEASH=${2:-}; LEASH_SET=1; shift ;;
        -h|--help)  sed -n '2,104p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)          echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
    esac
    shift
done

if [ -n "$RESUME_PR" ]; then
    case "$RESUME_PR" in
        *[!0-9]*|'') echo "--resume-pr needs a PR number, got '$RESUME_PR'" >&2; exit 2 ;;
    esac
    if [ -n "$FORCE_ISSUE$FORCE_PR" ]; then
        echo "--resume-pr cannot be combined with --issue or --pr" >&2; exit 2
    fi
    # A resume never reaches the implementing leash, so --leash would land on
    # a variable this path never reads and be silently discarded — the usage
    # line offers both flags together, so honour it: the flag someone typed
    # governs the agent that actually runs (#94). The log line below says so.
    if [ "$LEASH_SET" = "1" ]; then FIX_LEASH=$LEASH; fi
fi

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

mkdir -p "$STATE_DIR" "$SESSION_DIR" "$LOG_ROOT" || fail "could not create $STATE_DIR"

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
# On a match, SWAP_PING_ADD and SWAP_PING_REMOVE are the two halves of the
# swap that failed, read back out of the ping's own hand-fix command — so the
# selection loop can retry the swap without knowing which call site pinged.
# Both are read from the ping rather than assumed, because there are now two
# queues to get stuck in: `in-review` for the reviewer and `fixing` for the
# fixer (#90). Assuming `in-review` would make a stuck fix queue retry the
# wrong DELETE, report success on a swap it never made, and leave the PR
# spinning — which is the failure this whole mechanism exists to bound.
SWAP_PING_ADD=""
SWAP_PING_REMOVE=""
pr_swap_already_pinged() {
    local comments body
    SWAP_PING_ADD=""
    SWAP_PING_REMOVE=""
    comments=$(gh_ api --paginate "repos/$REPO/issues/$1/comments" 2>/dev/null) || return 1
    # --paginate emits one JSON array per page; jq runs the filter once per
    # array, so a marker on any page comes through.
    body=$(printf '%s' "$comments" | jq -r \
        --arg marker "$SWAP_PING_MARKER" --arg bot "$BOT_LOGIN" \
        '[.[] | select((.user.login == $bot) and (.body | startswith($marker)))][0].body // empty' \
        2>/dev/null) || return 1
    [ -n "$body" ] || return 1
    case "$body" in
        *"labels[]=reviewed"*)       SWAP_PING_ADD="reviewed" ;;
        *"labels[]=needs-input"*)    SWAP_PING_ADD="needs-input" ;;
        *"labels[]=needs-decision"*) SWAP_PING_ADD="needs-decision" ;;
        *"labels[]=in-review"*)      SWAP_PING_ADD="in-review" ;;
        *"labels[]=fixing"*)         SWAP_PING_ADD="fixing" ;;
    esac
    # The DELETE line names the label the swap meant to remove. `/labels/` with
    # a trailing slash appears only there — the POST and the read-back both
    # end at `/labels`, followed by a space. tail rather than head: a reader
    # that quits early can SIGPIPE the writer, which is the trap above.
    SWAP_PING_REMOVE=$(printf '%s' "$body" \
        | sed -n 's|.*/labels/\([A-Za-z0-9_-]\{1,\}\).*|\1|p' | tail -n 1)
    # Pings written before there were two queues carry a DELETE this pattern
    # still matches, so this is a floor and not a guess — but an unparseable
    # ping must not retry a swap against a label nobody named.
    [ -z "$SWAP_PING_REMOVE" ] && SWAP_PING_REMOVE="in-review"
    return 0
}

# The stuck-PR ping: what broke, the hand-fix, and the marker the skip keys
# on. The hand-fix is the REST call the swap itself trusts — NOT `gh pr
# edit`, which is the mechanism that no-ops silently on PR labels (#82); an
# escape hatch must not depend on the thing that broke. $3 is the sentence
# of context that differs by call site.
ping_stuck_pr() {
    local pr=$1 add=$2 lead=$3 remove=${4:-in-review}
    {
        printf '%s\n' "$SWAP_PING_MARKER"
        printf '@%s %s\n\n' "$MENTION" "$lead"
        printf 'This is the only ping: from the next run on, the loop skips this PR instead of working on it again, and gets on with other work (#84). Fix the labels by hand over REST — `gh pr edit` is the call that no-ops silently on PR labels (#82):\n\n'
        printf '    gh api --method POST repos/%s/issues/%s/labels -f '"'"'labels[]=%s'"'"'\n' "$REPO" "$pr" "$add"
        printf '    gh api --method DELETE repos/%s/issues/%s/labels/%s\n\n' "$REPO" "$pr" "$remove"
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

# ------------------------------------------------------------------ fix rounds

# Every review the loop posts opens with this. It is what makes a review
# comment countable, and the count IS the round number (#90) — so the cap on
# the review/fix cycle needs no new state of its own: no counter file to fall
# out of step with GitHub, and no label whose own swap could fail in the way
# swap_pr_labels exists to handle. It also survives a restart, a stolen lock
# and a hand-edited label, because the thing being counted is the work
# already done rather than a claim about it.
REVIEW_MARKER='<!-- natter-dev-loop: review -->'

# How many reviews the loop has already posted on a PR. Prints the count and
# returns 0, or returns 1 having printed nothing when GitHub would not say.
#
# The same two hazards as pr_swap_already_pinged, and the same answers (#86):
# a comment that merely QUOTES the marker must not be counted — PRs here are
# routinely about this script, and its reviewers quote code — so a review
# counts only when $BOT_LOGIN wrote it and the marker is the very first thing
# in the body, which is how the review comment is written below. And nothing
# stops reading early: --paginate emits one array per page, jq runs once per
# array and drains it, and awk sums the per-page counts without quitting on
# the writer.
count_reviews() {
    local comments n
    comments=$(gh_ api --paginate "repos/$REPO/issues/$1/comments" 2>/dev/null) || return 1
    n=$(printf '%s' "$comments" | jq -r \
        --arg marker "$REVIEW_MARKER" --arg bot "$BOT_LOGIN" \
        '[.[] | select((.user.login == $bot) and (.body | startswith($marker)))] | length' \
        2>/dev/null | awk '{t += $1} END {print t + 0}') || return 1
    # awk prints 0 whether jq counted nothing or jq died, and those mean
    # opposite things — 0 is the answer that grants another round. `set -o
    # pipefail` at the top is what keeps them apart: jq's failure becomes the
    # pipeline's, so the `|| return 1` above catches it and the caller falls
    # back to the safe reading rather than to "no reviews yet".
    [ -n "$n" ] || return 1
    printf '%s' "$n"
}

# The newest review the loop posted on a PR, marker line stripped. This is the
# fix stage's input: the findings the fixer has to answer, in the reviewer's
# own words rather than a summary of them. Same authorship-and-first-line test
# as the count, for the same reason — a comment quoting a review must not be
# able to become one (#86). Prints nothing and returns 1 if there is none.
latest_review_body() {
    local comments body
    comments=$(gh_ api --paginate "repos/$REPO/issues/$1/comments" 2>/dev/null) || return 1
    # last, not first: a PR in its second round has two reviews on it, and the
    # one being answered is the one that just landed. --paginate emits one
    # array per page and the API orders comments oldest-first, so -s folds the
    # pages into one list before `last` picks from it — a per-page `last`
    # would emit one candidate per page and the newest would not be the one
    # that survived.
    body=$(printf '%s' "$comments" | jq -rs \
        --arg marker "$REVIEW_MARKER" --arg bot "$BOT_LOGIN" \
        '(add // []) | [.[] | select((.user.login == $bot) and (.body | startswith($marker)))]
         | last | .body // empty' \
        2>/dev/null) || return 1
    [ -n "$body" ] || return 1
    printf '%s' "$body" | grep -v -F -x "$REVIEW_MARKER"
    return 0
}

# --------------------------------------------------------------- session record

# One JSON file per PR, under Application Support: which session implemented
# it, in which worktree, and where the world stood at the time. This is the
# half of the reviewer/fixer rule that has to survive the process (#67): the
# fixer must be the session that wrote the code, and answering a review
# comment happens days later, in a different process, where v1's in-run
# --resume has nothing to resume. head_sha and base_sha are the freshness
# anchors — a resume diffs them against today and re-reads only what moved,
# instead of paying for the whole tree (the vault's stale-context pattern).
# Losing a record is never fatal: --resume-pr degrades to a spoken-for cold
# start, so this file is a shortcut back to context, not load-bearing state.
save_pr_session() {
    local pr=$1 issue=$2 record="$SESSION_DIR/pr-$1.json"
    local head_sha base_sha session_file written_on
    local author_id author_file author_head author_base author_at
    head_sha=$(git -C "$WT" rev-parse HEAD 2>/dev/null)
    base_sha=$(git -C "$WT" merge-base HEAD "origin/$BASE_BRANCH" 2>/dev/null)
    # claude keys its transcript store by the session's cwd, munged. Record
    # where this one landed and check it now, so a layout change in claude
    # shows up today as a loud warning, not days later as a silent cold start.
    session_file="$HOME/.claude/projects/$(printf '%s' "$WT" | sed 's/[^A-Za-z0-9]/-/g')/$SESSION_ID.jsonl"
    [ -f "$session_file" ] || log "WARNING: no transcript at $session_file — claude's session layout may have changed; --resume-pr $pr will start cold"
    # The author is whoever the record already names — never whoever happens
    # to be writing now. Re-anchoring to the latest session is right (it holds
    # the freshest context) but must not be the only pointer: one startup blip
    # promotes a cold stand-in and the session that knows WHY the code looks
    # this way is never reached again (#94). Its anchors are kept beside it,
    # because a fallback is only useful if it can be briefed correctly, and
    # the author's snapshot is older than the latest session's.
    # The same rule holds for the model (#96): `model` tracks the session that
    # last ran and is rewritten every resume, `written_on` is the model that
    # first wrote the code and survives every rewrite, so the record answers
    # both "what wrote this?" and "what last touched it?" instead of only the
    # second. Both facts are carried forward from the file rather than keyed on
    # the call site, which keeps them set-once no matter who calls this or how
    # often.
    author_id=""; author_file=""; author_head=""; author_base=""; author_at=""
    written_on=""
    if [ -s "$record" ]; then
        # `// .session_id` migrates records written before this field existed:
        # their single session is the best author candidate available.
        author_id=$(jq -r '.author_session_id // .session_id // empty' "$record" 2>/dev/null)
        author_file=$(jq -r '.author_session_file // .session_file // empty' "$record" 2>/dev/null)
        author_head=$(jq -r '.author_head_sha // .head_sha // empty' "$record" 2>/dev/null)
        author_base=$(jq -r '.author_base_sha // .base_sha // empty' "$record" 2>/dev/null)
        author_at=$(jq -r '.author_saved_at // .saved_at // empty' "$record" 2>/dev/null)
        # `// .model` migrates the same way: for a record never resumed that IS
        # the writing model, and for one already resumed it is the closest
        # thing left — the original was discarded before anything kept it.
        written_on=$(jq -r '.written_on // .model // empty' "$record" 2>/dev/null)
    fi
    # No record, or one too damaged to read: today's model is the only honest
    # answer, and it is the true one on the save that creates the record.
    [ -z "$written_on" ] && written_on="$MODEL"
    # No author yet (the first save, at PR open), or the author is the session
    # writing now — either way its anchors are today's, not the record's.
    if [ -z "$author_id" ] || [ "$author_id" = "$SESSION_ID" ]; then
        author_id=$SESSION_ID; author_file=$session_file
        author_head=$head_sha; author_base=$base_sha; author_at=""
    fi
    # Write through a temp file, never straight over the record. `> "$record"`
    # truncates before jq runs, so a jq failure — or a kill in that window —
    # leaves nothing behind, and every carried-forward fact above is read back
    # out of that nothing on the next save: the author silently becomes
    # whoever saves next (#94), and `written_on` silently becomes today's
    # model (#96). Both then read as answers rather than guesses, which is
    # worse than the fields being absent — a lost record costs a warm resume
    # and is recoverable, a confidently wrong one is not. mv is atomic within
    # a filesystem, so a failed save leaves the previous record whole.
    if jq -n \
        --arg pr "$pr" --arg issue "$issue" --arg session_id "$SESSION_ID" \
        --arg worktree "$WT" --arg branch "$BRANCH" --arg run_dir "$RUN_DIR" \
        --arg head_sha "$head_sha" --arg base_sha "$base_sha" \
        --arg session_file "$session_file" --arg model "$MODEL" \
        --arg written_on "$written_on" \
        --arg author_id "$author_id" --arg author_file "$author_file" \
        --arg author_head "$author_head" --arg author_base "$author_base" \
        --arg author_at "$author_at" \
        --arg saved_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{pr: ($pr | tonumber),
          issue: (if $issue == "" then null else ($issue | tonumber) end),
          session_id: $session_id, worktree: $worktree, branch: $branch,
          run_dir: $run_dir, head_sha: $head_sha, base_sha: $base_sha,
          session_file: $session_file, model: $model, written_on: $written_on,
          saved_at: $saved_at,
          author_session_id: $author_id, author_session_file: $author_file,
          author_head_sha: $author_head, author_base_sha: $author_base,
          author_saved_at: (if $author_at == "" then $saved_at else $author_at end)}' \
        > "$record.tmp" 2>>"${RUN_LOG:-/dev/null}" && mv "$record.tmp" "$record"; then
        if [ "$author_id" = "$SESSION_ID" ]; then
            log "session record: $record (bring the session back with --resume-pr $pr)"
        else
            log "session record: $record — now points at $SESSION_ID, keeping author $author_id as the fallback"
        fi
    else
        # The half-written temp file is the only casualty; the record on disk
        # is whatever the last good save left, so the warning is about this
        # save being lost, not about the record being gone.
        rm -f "$record.tmp"
        [ -s "$record" ] \
            && log "WARNING: could not update $record — it still holds the previous save, so --resume-pr $pr reaches an older session" \
            || log "WARNING: could not write $record — --resume-pr $pr will start cold"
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

# How many subagents a run actually spawned (#99). The prompts now tell the
# agents when to delegate; a claim like that is worth nothing unless the run
# log says whether it happened, which is the #71 trap. So this counts the
# stream rather than trusting the prompt, and reports 0 out loud — a run that
# delegated nothing is a finding, not an absence of one.
#
# Counted per tool_use block, not by grepping for the name: the stream's init
# event also lists tool and MCP server names, and a bare grep would score
# those. Both `Agent` (current CLI) and `Task` (what it used to be called) are
# counted, so a rename downgrades to a stale name in this comment rather than
# to a permanent silent zero. Missing files and the half-written last line of
# a stream whose agent was killed mid-write are both fine — jq's complaint
# goes to /dev/null and every whole line before it still counts.
count_subagents() {
    local total=0 f n
    for f in "$@"; do
        [ -s "$f" ] || continue
        n=$(jq -r 'select(.type == "assistant")
                   | .message.content[]?
                   | select(.type == "tool_use")
                   | .name' "$f" 2>/dev/null \
            | grep -cE '^(Agent|Task)$')
        total=$(( total + n ))
    done
    printf '%s' "$total"
}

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

# -------------------------------------------------------------------- pushing

# Push as the bot too, so the branch and the PR carry one identity. The token
# reaches git through the askpass helper's environment — never through argv,
# where ps would show it, nor a remote URL, where the reflog would keep it.
# The empty credential.helper clears the list, or the keychain would answer
# first as hevi-public.
#
# Two stages push the same branch now — the run that opens the PR and the fix
# round that answers a review on it (#90) — and the fallback to ambient
# credentials is exactly the kind of path that rots when it exists twice. One
# copy, called from both. Returns 1 if nothing reached origin; $WT and $BRANCH
# say what to push.
push_branch() {
    local askpass rc=0
    askpass=$(mktemp -t dev-loop-askpass)
    printf '#!/bin/sh\ncase "$1" in Username*) echo x-access-token ;; *) printf %%s "$GITHUB_CLAUDEBOT_TOKEN" ;; esac\n' > "$askpass"
    chmod 700 "$askpass"
    if GIT_ASKPASS="$askpass" GIT_TERMINAL_PROMPT=0 GITHUB_CLAUDEBOT_TOKEN="$GITHUB_CLAUDEBOT_TOKEN" \
        git -C "$WT" -c credential.helper= push --quiet -u origin "$BRANCH" 2>>"$RUN_LOG"; then
        log "pushed $BRANCH as hevi-claudebot"
    else
        # Never let an hour of work die on a credentials detail: fall back to
        # whatever git is already configured with and say so.
        log "bot push failed — retrying with the ambient git credentials"
        if ! git -C "$WT" push --quiet -u origin "$BRANCH" 2>>"$RUN_LOG"; then
            log "push failed entirely; branch is local only at $WT"
            rc=1
        fi
    fi
    rm -f "$askpass"
    return $rc
}

# ---------------------------------------------------------------- take the lock

take_lock || exit 0
LOCK_HELD=1

# ------------------------------------------------------------------ resume a PR

# The fix half of the fresh-reviewer rule, made to survive the process (#67):
# the agent that wrote a PR is the one that should answer for it later,
# because it holds the context for why the code looks the way it does. This
# mode brings that session back from its record; the coming fix stage will
# call it with a review comment on stdin, and until then it is exercisable by
# hand. It never writes to GitHub — reads only — so the one-identity,
# one-code-path rule for outbound writes stands untouched.
#
# Two decisions live here rather than in the future fix stage, on purpose.
# A resumed session's memory is a snapshot: main may have moved, other PRs
# may have merged, and trusting remembered file contents is how it would go
# wrong. The cheap alternative to re-reading the tree is an anchor check:
# diff the recorded shas against today and name exactly the files that
# moved. And sessions do not live forever, so the fallback is decided now:
# a record, worktree, transcript or startup that fails degrades to a fresh
# session grounded in the diff, the issue and the PR body — worse, but not
# broken — and told to say it started cold, so a stranger's answer is never
# dressed up as the author's.

# A recorded session can be unwakeable in two ways, and both have to be
# checked before the briefing is built, not discovered inside it: its
# transcript may be gone, or its anchors may be empty. An EMPTY anchor is
# worse than a missing one — `"$OLD_BASE..origin/main"` with an empty left
# side is legal git for `HEAD..origin/main`, so a degenerate record yields a
# confident briefing that lists the branch's OWN files as main-side churn
# (#94). Returns the blocker, or nothing when the session is good to wake.
session_blocker() {   # id, transcript, head_sha, base_sha
    local id=$1 file=$2 head=$3 base=$4
    if [ -z "$id" ]; then printf 'not recorded'; return 0; fi
    if [ ! -f "$file" ]; then printf 'its transcript at %s is gone' "${file:-an unrecorded path}"; return 0; fi
    if [ -z "$head" ] || [ -z "$base" ]; then printf 'its git anchors in the record are empty'; return 0; fi
}

# Bring back the session that wrote a PR, give it a task, and report which
# session actually answered. Called twice: by --resume-pr, which hands it
# stdin and exits on the result, and by the fix stage, which hands it a review
# comment and then owns the commit/push/label half itself (#90). The split is
# deliberate — this function never writes to GitHub, so the one-identity,
# one-code-path rule for outbound writes holds whichever caller is driving.
#
#   $1  PR number    $2  run-dir label ("resume" or "fix")    $3  task file
#
# Sets, for the caller: RUN_DIR, WT, BRANCH, SESSION_ID, ISSUE, MODE
# ("warm" or "cold"), COLD_REASON, RC. Returns the agent's exit status, or 2
# when it could not get far enough to start one — the two `fail`s this block
# used to take are returns now, because a fix round that cannot find a
# worktree still owes its PR a comment and a label, and exiting from three
# frames down would leave it queued forever.
resume_pr_session() {
    RESUME_PR=$1 RESUME_LABEL=$2 TASK_SRC=$3
    RECORD="$SESSION_DIR/pr-$RESUME_PR.json"
    COLD_REASON=""
    SESSION_ID=""; SESSION_FILE=""; WT=""; BRANCH=""
    OLD_HEAD=""; OLD_BASE=""; SAVED_AT=""; ISSUE=""; REC_MODEL=""; REC_WRITTEN_ON=""
    AUTHOR_ID=""; AUTHOR_FILE=""; AUTHOR_HEAD=""; AUTHOR_BASE=""; AUTHOR_AT=""
    LATEST_WHY=""; AUTHOR_WHY=""
    if [ -s "$RECORD" ]; then
        SESSION_ID=$(jq -r '.session_id // empty' "$RECORD" 2>/dev/null)
        SESSION_FILE=$(jq -r '.session_file // empty' "$RECORD" 2>/dev/null)
        WT=$(jq -r '.worktree // empty' "$RECORD" 2>/dev/null)
        BRANCH=$(jq -r '.branch // empty' "$RECORD" 2>/dev/null)
        OLD_HEAD=$(jq -r '.head_sha // empty' "$RECORD" 2>/dev/null)
        OLD_BASE=$(jq -r '.base_sha // empty' "$RECORD" 2>/dev/null)
        SAVED_AT=$(jq -r '.saved_at // empty' "$RECORD" 2>/dev/null)
        ISSUE=$(jq -r '.issue // empty' "$RECORD" 2>/dev/null)
        REC_MODEL=$(jq -r '.model // empty' "$RECORD" 2>/dev/null)
        REC_WRITTEN_ON=$(jq -r '.written_on // empty' "$RECORD" 2>/dev/null)
        # The second link in the chain. Records written before #94 carry no
        # author fields; the chain is then one long, exactly as it was.
        AUTHOR_ID=$(jq -r '.author_session_id // empty' "$RECORD" 2>/dev/null)
        AUTHOR_FILE=$(jq -r '.author_session_file // empty' "$RECORD" 2>/dev/null)
        AUTHOR_HEAD=$(jq -r '.author_head_sha // empty' "$RECORD" 2>/dev/null)
        AUTHOR_BASE=$(jq -r '.author_base_sha // empty' "$RECORD" 2>/dev/null)
        AUTHOR_AT=$(jq -r '.author_saved_at // empty' "$RECORD" 2>/dev/null)
        # The author IS the latest session in the common case; one link, not
        # two, so the chain never offers the same session twice.
        [ "$AUTHOR_ID" = "$SESSION_ID" ] && AUTHOR_ID=""
        if [ -z "$SESSION_ID" ] || [ -z "$WT" ] || [ -z "$BRANCH" ]; then
            COLD_REASON="the record at $RECORD is incomplete"
        elif [ ! -d "$WT" ]; then
            COLD_REASON="the implementing worktree $WT is gone"
        elif [ "$(git -C "$WT" rev-parse --abbrev-ref HEAD 2>/dev/null)" != "$BRANCH" ]; then
            COLD_REASON="the worktree at $WT is no longer on $BRANCH"
        else
            LATEST_WHY=$(session_blocker "$SESSION_ID" "$SESSION_FILE" "$OLD_HEAD" "$OLD_BASE")
            AUTHOR_WHY=$(session_blocker "$AUTHOR_ID" "$AUTHOR_FILE" "$AUTHOR_HEAD" "$AUTHOR_BASE")
            if [ -n "$LATEST_WHY" ] && [ -n "$AUTHOR_WHY" ]; then
                COLD_REASON="no session in $RECORD can be woken — the last one ($SESSION_ID): $LATEST_WHY; the author's: $AUTHOR_WHY"
            fi
        fi
    else
        COLD_REASON="no session record at $RECORD — the PR predates #67, or the record was cleaned up"
    fi

    if [ "$DRY_RUN" = "1" ]; then
        if [ -n "$COLD_REASON" ]; then
            log "DRY RUN — would start PR #$RESUME_PR cold: $COLD_REASON"
        elif [ -z "$LATEST_WHY" ]; then
            log "DRY RUN — would resume PR #$RESUME_PR warm: session $SESSION_ID (saved $SAVED_AT) in $WT${AUTHOR_ID:+, with author session $AUTHOR_ID behind it}"
        else
            log "DRY RUN — would resume PR #$RESUME_PR warm on the AUTHOR session $AUTHOR_ID in $WT — the last session ($SESSION_ID) is out: $LATEST_WHY"
        fi
        return 0
    fi

    RUN_DIR="$LOG_ROOT/$(date -u +%Y%m%dT%H%M%SZ)-$RESUME_LABEL-pr-$RESUME_PR"
    mkdir -p "$RUN_DIR"
    RUN_LOG="$RUN_DIR/run.log"
    log "resume requested for PR #$RESUME_PR"
    [ "$LEASH_SET" = "1" ] && log "--leash ${LEASH}s applies to this resume (overriding DEV_LOOP_FIX_LEASH)"
    [ -n "$COLD_REASON" ] && log "warm resume is off the table: $COLD_REASON"

    # The branch outlives everything else in the record — recover it from
    # GitHub when the record is gone, and recut the worktree when it is. A
    # recut worktree always means a cold start (the transcript is keyed to
    # the old path), but the session still needs somewhere to stand.
    if [ -z "$BRANCH" ]; then
        BRANCH=$(gh_ pr view "$RESUME_PR" --repo "$REPO" --json headRefName --jq '.headRefName' 2>/dev/null)
        [ -z "$BRANCH" ] && { log "ABORT: cannot resume PR #$RESUME_PR: $COLD_REASON, and GitHub would not say which branch it is on"; return 2; }
    fi
    if [ -z "$WT" ] || [ ! -d "$WT" ] \
        || [ "$(git -C "$WT" rev-parse --abbrev-ref HEAD 2>/dev/null)" != "$BRANCH" ]; then
        WT="$MAIN/.claude/worktrees/resume-pr-$RESUME_PR-$(date -u +%H%M%S)"
        git -C "$MAIN" worktree add --quiet "$WT" "$BRANCH" 2>>"$RUN_LOG" \
            || git -C "$MAIN" worktree add --quiet -b "$BRANCH" "$WT" "origin/$BRANCH" 2>>"$RUN_LOG" \
            || { log "ABORT: could not recut a worktree for $BRANCH"; return 2; }
        log "recut worktree $WT on $BRANCH"
    fi
    [ -z "$ISSUE" ] && ISSUE=$(printf '%s' "$BRANCH" | sed -n 's|^claude/issue-\([0-9]\{1,\}\)-.*|\1|p')

    # Today's coordinates, for the briefing to hold against the record's.
    # base_sha..origin/main is the exact set of files whose remembered
    # contents are now wrong — the whole freshness check costs two
    # rev-parses and a diff, not a re-read of the tree.
    CUR_HEAD=$(git -C "$WT" rev-parse HEAD 2>/dev/null)
    CUR_BASE=$(git -C "$WT" rev-parse "origin/$BASE_BRANCH" 2>/dev/null)
    # --verify --quiet, or a branch absent from origin makes rev-parse echo
    # the ref name back and the "someone pushed" warning fires on garbage.
    REMOTE_HEAD=$(git -C "$WT" rev-parse --verify --quiet "origin/$BRANCH" 2>/dev/null)

    # The task arrives as a file the caller prepared — stdin under
    # --resume-pr, the review comment under the fix stage. Without one the run
    # becomes a bearings check, so `--resume-pr N` alone stays a safe
    # end-to-end probe of a record.
    TASK="$RUN_DIR/task.md"
    [ -s "$TASK_SRC" ] && cat "$TASK_SRC" > "$TASK"
    if [ ! -s "$TASK" ]; then
        {
            printf 'No task came with this resume, so treat it as a bearings check, in text only — change nothing, commit nothing.\n\n'
            printf 'Say what PR #%s does, in a paragraph. Re-read whichever files from the moved-since list above overlap with it. Then say whether the PR still holds against current origin/%s, or what now needs rework.\n' "$RESUME_PR" "$BASE_BRANCH"
        } > "$TASK"
    fi

    standing_rules() {
        printf '## Standing rules (the same ones every dev-loop run gets)\n\n'
        printf -- '- Work only in `%s`, on branch `%s`.\n' "$WT" "$BRANCH"
        printf -- '- Never push, never open or merge a PR, never touch a git remote or gh — the script owns every outbound GitHub action. Local commits are yours.\n'
        printf -- '- Never run `./make-app.sh` — it force-quits a live SpeechChat session.\n'
        printf -- '- If you change code, `swift build` must pass before you stop.\n'
    }

    # The briefing is written per candidate, because which anchors are the
    # truth depends on which session is being woken: the author's snapshot is
    # older than the stand-in's, and briefing one against the other's shas
    # would under-report exactly the churn it exists to report.
    # Reads CAND_ID / CAND_HEAD / CAND_AT / CAND_INTRO; writes prompt.md.
    warm_briefing() {
        local unseen moved_n moved_list
        {
            printf '# Resumed: you worked on PR #%s (issue #%s) on `%s`\n\n' "$RESUME_PR" "${ISSUE:-?}" "$BRANCH"
            printf '%s' "$CAND_INTRO"
            printf 'Your memory of this repository is a snapshot from then, and the world may have moved. Re-read before you edit — but only where the anchors below say your picture is stale. Skipping the full re-read is what the anchors are for.\n\n'
            printf '## Anchors, then vs now\n\n'
            if [ -n "$CUR_HEAD" ] && [ "$CUR_HEAD" = "$CAND_HEAD" ]; then
                printf -- '- Branch head unchanged (`%s`) — the files you touched are as you left them.\n' "$CUR_HEAD"
            else
                unseen=$(git -C "$WT" rev-list --count "$CAND_HEAD..HEAD" 2>/dev/null)
                printf -- '- Branch head has MOVED: `%s` when you last ran, `%s` now. %s commit(s) you have never seen:\n\n```\n' "$CAND_HEAD" "$CUR_HEAD" "${unseen:-an unknown number of}"
                git -C "$WT" log --oneline "$CAND_HEAD..HEAD" 2>/dev/null | head -20
                printf '```\n'
                # The list is capped; say by how much, so "20 commits" is
                # never read as "all of them" (#94).
                if [ -n "$unseen" ] && [ "$unseen" -gt 20 ]; then
                    printf '\n  Newest 20 only — %s more are not shown. `git log %s..HEAD` in the worktree for the rest.\n' "$(( unseen - 20 ))" "$CAND_HEAD"
                fi
            fi
            MAIN_AHEAD=$(git -C "$WT" rev-list --count "$CAND_BASE..origin/$BASE_BRANCH" 2>/dev/null)
            if [ -z "$MAIN_AHEAD" ]; then
                printf -- '- The recorded fork point could not be compared against origin/%s — treat your memory of files outside this branch as suspect, and re-read before you lean on one.\n' "$BASE_BRANCH"
            elif [ "$MAIN_AHEAD" -gt 0 ]; then
                # Written out in full first: the cap below is a display
                # limit, and the agent is pointed at the whole list rather
                # than told the remainder does not exist.
                moved_list="$RUN_DIR/moved-since-fork.txt"
                git -C "$WT" diff --name-only "$CAND_BASE..origin/$BASE_BRANCH" 2>/dev/null > "$moved_list"
                moved_n=$(wc -l < "$moved_list" 2>/dev/null | tr -d ' ')
                moved_n=${moved_n:-0}
                printf -- '- origin/%s has moved %s commit(s) since your fork point, touching %s file(s). Files whose remembered contents are now WRONG — re-read any of these before editing it or reasoning from it:\n\n```\n' "$BASE_BRANCH" "$MAIN_AHEAD" "$moved_n"
                head -100 "$moved_list"
                printf '```\n\n'
                if [ "$moved_n" -gt 100 ]; then
                    # The cap has bitten. Anything but an explicit inversion
                    # here turns a truncation into a false guarantee (#94).
                    printf '  That list is TRUNCATED at 100 — %s more files changed and are NOT shown. Do not read absence from it as a promise of freshness: your picture of %s is broadly stale, so re-read before trusting anything outside this branch. The full list is in `%s`.\n' "$(( moved_n - 100 ))" "$BASE_BRANCH" "$moved_list"
                else
                    printf '  That is the complete list. Files not on it are as you remember them; do not burn the leash re-reading the tree.\n'
                fi
            else
                printf -- '- origin/%s has not moved since your fork point — your picture of it is current.\n' "$BASE_BRANCH"
            fi
            if [ -n "$REMOTE_HEAD" ] && [ "$REMOTE_HEAD" != "$CUR_HEAD" ]; then
                printf -- '- The branch on origin (`%s`) differs from this worktree — someone pushed. Read `git log HEAD..origin/%s`, fast-forward with `git merge --ff-only origin/%s` before editing, and if that refuses, say so and stop rather than force anything.\n' "$REMOTE_HEAD" "$BRANCH" "$BRANCH"
            fi
            printf '\n'
            standing_rules
            printf '\n---\n\n# Task\n\n'
            cat "$TASK"
        } > "$RUN_DIR/prompt.md"
    }

    fix_warm() {
        ( cd "$WT" && claude -p \
            --resume "$CAND_ID" \
            --model "$MODEL" \
            --permission-mode bypassPermissions \
            --output-format stream-json --verbose \
            < "$RUN_DIR/prompt.md" \
            >> "$RUN_DIR/stream.jsonl" 2>> "$RUN_DIR/agent-stderr.log" )
    }

    # A dead attempt's output is moved aside rather than appended to, so the
    # next attempt's startup check reads only its own stream and stderr — a
    # verdict taken by offset into a shared file is exactly the trap the
    # verify scripts fell into.
    rotate_attempt() {
        local n=$1
        mv "$RUN_DIR/stream.jsonl"     "$RUN_DIR/stream-attempt-$n.jsonl"    2>/dev/null
        mv "$RUN_DIR/agent-stderr.log" "$RUN_DIR/agent-stderr-attempt-$n.log" 2>/dev/null
        mv "$RUN_DIR/prompt.md"        "$RUN_DIR/prompt-attempt-$n.md"       2>/dev/null
        return 0
    }

    MODE=""
    MODE_NOTE=""
    RC=1
    # The chain: the session that last did work on this PR, then the session
    # that wrote it. Latest-wins alone makes a transient startup failure
    # permanent — the stand-in is recorded, and every later resume reaches it
    # instead of the agent holding the "why". Keep-author alone ignores that a
    # stand-in which then did real work holds context the author lacks. So
    # keep both and resolve in order, cold only if neither wakes (#94).
    ATTEMPT=0
    CHAIN_LOG=""
    if [ -z "$COLD_REASON" ]; then
        for CAND in latest author; do
            [ -n "$MODE" ] && break
            case "$CAND" in
                latest)
                    CAND_ID=$SESSION_ID; CAND_HEAD=$OLD_HEAD; CAND_BASE=$OLD_BASE
                    CAND_AT=$SAVED_AT; CAND_WHY=$LATEST_WHY
                    if [ -n "$AUTHOR_ID" ]; then
                        CAND_LABEL="the last session to work on this PR"
                        CAND_INTRO=$(printf 'You have worked on this PR before, but you did not write it — session `%s` did, and it is the fallback behind you. Brought back on %s; you last ran %s. ' "$AUTHOR_ID" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${CAND_AT:-at an unrecorded time}")
                    else
                        CAND_LABEL="the recorded session"
                        CAND_INTRO=$(printf 'You are the session that wrote this code, brought back on %s; you last ran %s. ' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${CAND_AT:-at an unrecorded time}")
                    fi ;;
                author)
                    CAND_ID=$AUTHOR_ID; CAND_HEAD=$AUTHOR_HEAD; CAND_BASE=$AUTHOR_BASE
                    CAND_AT=$AUTHOR_AT; CAND_WHY=$AUTHOR_WHY
                    CAND_LABEL="the author's session"
                    CAND_INTRO=$(printf 'You are the session that WROTE this code, brought back on %s; you last ran %s. A later session stood in for you on this PR and could not be reached just now, so you are being woken in its place — whatever it did to this branch is in the unseen commits below. ' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${CAND_AT:-at an unrecorded time}") ;;
            esac
            if [ -n "$CAND_WHY" ]; then
                log "skipping $CAND_LABEL: $CAND_WHY"
                CHAIN_LOG="${CHAIN_LOG:+$CHAIN_LOG; }$CAND_LABEL is unusable ($CAND_WHY)"
                continue
            fi
            [ "$ATTEMPT" -gt 0 ] && { rotate_attempt "$ATTEMPT"; log "falling back to $CAND_LABEL, $CAND_ID"; }
            ATTEMPT=$(( ATTEMPT + 1 ))
            warm_briefing
            STARTED=$(date +%s)
            # Switching models mid-session is allowed but never silent (#92):
            # records written before this knob existed carry no model and say
            # nothing. Two facts, logged separately because they answer
            # different questions and can differ from each other (#96):
            # `model` is what last ran this session — the switch, if there is
            # one — and `written_on` is what wrote the code, which a third
            # resume can no longer infer from `model` at all. Until that
            # second resume they hold the same value, and the first line has
            # already named it — so the second is held back rather than
            # repeating it. It is the first resume that is the common case,
            # and a line that reliably says nothing new is what teaches you
            # to skim the ones that do.
            [ -n "$REC_MODEL" ] && [ "$REC_MODEL" != "$MODEL" ] \
                && log "NOTE: this session last ran on $REC_MODEL, resuming on $MODEL"
            [ -n "$REC_WRITTEN_ON" ] && [ "$REC_WRITTEN_ON" != "$MODEL" ] \
                && [ "$REC_WRITTEN_ON" != "$REC_MODEL" ] \
                && log "NOTE: this PR was written on $REC_WRITTEN_ON, resuming on $MODEL"
            log "resuming $CAND_LABEL $CAND_ID warm on $MODEL (leash ${FIX_LEASH}s)"
            run_leashed "$FIX_LEASH" "$RUN_DIR/leash-fired" fix_warm
            RC=$?
            [ "$LEASH_FIRED" = "1" ] && log "LEASH FIRED after ${FIX_LEASH}s — the agent was killed"
            log "agent exited $RC after $(( $(date +%s) - STARTED ))s"
            # A resume that dies on the launchpad is a stale session, not a
            # failed task: nothing reached the stream, or claude said outright
            # it has no such conversation. Only THAT moves down the chain —
            # a task that failed mid-flight is not rerun by anyone else, which
            # could double-apply whatever the warm attempt half-did.
            if [ "$RC" -ne 0 ] && { [ ! -s "$RUN_DIR/stream.jsonl" ] \
                || grep -q 'No conversation found' "$RUN_DIR/agent-stderr.log" "$RUN_DIR/stream.jsonl" 2>/dev/null; }; then
                CHAIN_LOG="${CHAIN_LOG:+$CHAIN_LOG; }claude could not restart $CAND_LABEL $CAND_ID (exit $RC)"
                log "warm resume of $CAND_ID failed at startup"
                continue
            fi
            MODE="warm"
            SESSION_ID=$CAND_ID
            [ "$CAND" = "author" ] && MODE_NOTE="woke the author's session $CAND_ID after $CHAIN_LOG"
        done
        [ -z "$MODE" ] && COLD_REASON="${CHAIN_LOG:-no session could be woken} — see agent-stderr*.log in $RUN_DIR"
    fi

    if [ -z "$MODE" ]; then
        # Cold: a fresh session, grounded in what outlives the record — the
        # issue, the PR body and a diff it reads itself — and told to
        # disclose the cold start wherever its output ends up.
        [ "$ATTEMPT" -gt 0 ] && { rotate_attempt "$ATTEMPT"
            log "no session in the chain woke — degrading: $COLD_REASON"; }
        gh_ pr view "$RESUME_PR" --repo "$REPO" --json body --jq '.body' > "$RUN_DIR/pr-body.md" 2>/dev/null
        [ -n "$ISSUE" ] && gh_ issue view "$ISSUE" --repo "$REPO" --json body --jq '.body' > "$RUN_DIR/issue-body.md" 2>/dev/null
        MERGE_BASE=$(git -C "$WT" merge-base HEAD "origin/$BASE_BRANCH" 2>/dev/null)
        SESSION_ID=$(uuidgen | tr '[:upper:]' '[:lower:]')
        {
            printf '# Cold start on PR #%s — the session that wrote it could not be resumed\n\n' "$RESUME_PR"
            printf 'Reason: %s.\n\n' "$COLD_REASON"
            printf 'You are a fresh session: you did NOT write this code and remember nothing about it. Do not bluff otherwise. Ground yourself before the task:\n\n'
            [ -s "$RUN_DIR/issue-body.md" ] && printf -- '- The issue it implements (#%s): `%s/issue-body.md`\n' "$ISSUE" "$RUN_DIR"
            [ -s "$RUN_DIR/pr-body.md" ] && printf -- '- What the PR claims: `%s/pr-body.md`\n' "$RUN_DIR"
            printf -- '- What it actually did: `git log --oneline %s..HEAD` and `git diff %s..HEAD` in the worktree\n' "${MERGE_BASE:-origin/$BASE_BRANCH}" "${MERGE_BASE:-origin/$BASE_BRANCH}"
            if [ -n "$REMOTE_HEAD" ] && [ "$REMOTE_HEAD" != "$(git -C "$WT" rev-parse HEAD 2>/dev/null)" ]; then
                printf -- '- The branch on origin differs from this worktree — `git merge --ff-only origin/%s` before editing.\n' "$BRANCH"
            fi
            printf '\nIn anything you write that will reach the PR, say plainly that you started cold — the difference between the author answering and a stranger answering must stay visible.\n\n'
            standing_rules
            printf '\n---\n\n# Task\n\n'
            cat "$TASK"
        } > "$RUN_DIR/prompt.md"

        fix_cold() {
            ( cd "$WT" && claude -p \
                --session-id "$SESSION_ID" \
                --model "$MODEL" \
                --permission-mode bypassPermissions \
                --output-format stream-json --verbose \
                < "$RUN_DIR/prompt.md" \
                >> "$RUN_DIR/stream.jsonl" 2>> "$RUN_DIR/agent-stderr.log" )
        }
        STARTED=$(date +%s)
        log "starting cold session $SESSION_ID on $MODEL (leash ${FIX_LEASH}s)"
        run_leashed "$FIX_LEASH" "$RUN_DIR/leash-fired" fix_cold
        RC=$?
        [ "$LEASH_FIRED" = "1" ] && log "LEASH FIRED after ${FIX_LEASH}s — the agent was killed"
        log "agent exited $RC after $(( $(date +%s) - STARTED ))s"
        MODE="cold"
    fi

    # The fix stage reads this to disclose warm-vs-cold in its PR comment.
    # First word stays warm/cold; the rest is detail.
    printf '%s\n' "$MODE${COLD_REASON:+ — $COLD_REASON}${MODE_NOTE:+ — $MODE_NOTE}" > "$RUN_DIR/resume-mode.txt"

    # Whichever session just ran now holds the freshest context — re-anchor
    # the record to it, so the next resume of this PR reaches it warm. The
    # author it displaces is kept as the fallback, never overwritten (#94).
    # An empty stream means nothing ran: the old record, whatever its state,
    # is still the best pointer there is, so it is left alone.
    if [ -s "$RUN_DIR/stream.jsonl" ]; then
        save_pr_session "$RESUME_PR" "$ISSUE"
    fi

    log "subagents spawned: $(count_subagents "$RUN_DIR"/stream.jsonl "$RUN_DIR"/stream-attempt-*.jsonl)"
    log "resume of PR #$RESUME_PR finished: $MODE, agent exit $RC — transcript in $RUN_DIR"
    [ "$RC" -eq 0 ] && return 0
    return 1
}

if [ -n "$RESUME_PR" ]; then
    # stdin belongs to this process, so it is drained here rather than inside
    # the function — the fix stage has no stdin of its own to pass along.
    RESUME_TASK=$(mktemp -t dev-loop-task)
    [ ! -t 0 ] && cat > "$RESUME_TASK"
    resume_pr_session "$RESUME_PR" resume "$RESUME_TASK"
    RESUME_RC=$?
    rm -f "$RESUME_TASK"
    exit "$RESUME_RC"
fi

# ----------------------------------------------------------------------- labels

ensure_label ready          "Blessed for the dev loop — its input queue"    "0e8a16"
ensure_label in-progress    "Claimed by the dev loop"                       "fbca04"
ensure_label in-review      "Dev loop opened a PR"                          "1d76db"
ensure_label needs-input    "Dev loop is blocked and needs Hevi"            "d93f0b"
ensure_label reviewed       "Dev loop reviewed it and found nothing blocking" "5319e7"
ensure_label needs-decision "Reviewed — waiting on a call only Hevi can make" "e99695"
ensure_label fixing         "A review found something blocking — the fix stage's queue" "c5def5"

# The queued-PR picker, shared by both stages that have a queue. There are two
# now — `in-review` for the reviewer and `fixing` for the fixer (#90) — and
# both need the same bounding: a PR whose label swap failed is pinged once,
# its swap retried cheaply on later ticks, and then skipped, so one stuck PR
# cannot pin a stage while the ready queue starves (#84, #86). Duplicating
# that loop per queue would mean two copies of the subtlest code in the
# script, each free to drift.
#
#   $1  the queue label     $2  the verb for messages ("reviewing"/"fixing")
#
# Sets QUEUE_JSON to the chosen PR's JSON, or to "" when the queue is empty or
# every PR on it is skipped.
select_queued_pr() {
    local queue=$1 verb=$2
QUEUE_JSON=""
CANDIDATES=$(gh_ pr list --repo "$REPO" --state open --limit 20 \
    --search "label:$queue draft:false sort:created-asc" \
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
                log "DRY RUN — would retry the stuck swap on PR #$CAND_NUM ($SWAP_PING_REMOVE -> $SWAP_PING_ADD), then skip it"
            else
                log "DRY RUN — would skip PR #$CAND_NUM (pinged, and its ping names no label to retry)"
            fi
            i=$(( i + 1 ))
            continue
        fi
        RETRY_RC=1
        if [ -n "$SWAP_PING_ADD" ]; then
            swap_pr_labels "$CAND_NUM" "$SWAP_PING_ADD" "$SWAP_PING_REMOVE"
            RETRY_RC=$?
        fi
        if [ "$RETRY_RC" -eq 0 ] || [ "$RETRY_RC" -eq 2 ]; then
            # Both outcomes comment; only rc=2 @-mentions. The thread has
            # to close the loop either way — the ping above said "fix this
            # by hand", and something should say how that ended — but the
            # clean heal asks nothing of anyone, and a notification that
            # never requires action trains you to ignore notifications
            # (#96). rc=2 is the half-heal: `in-review` came off but the
            # target label did not, so the ping's hand-fix is still wanted
            # and the mention is still earned. Log-level for the log,
            # mention-level for "you're needed" — the same bounding rule
            # as the one-ping-then-silence marker (#84).
            if [ "$RETRY_RC" -eq 0 ]; then
                log "the stuck swap on PR #$CAND_NUM took on retry ($SWAP_PING_REMOVE -> $SWAP_PING_ADD) — it has dequeued itself"
                RETRY_LEAD="The dev loop"
                RETRY_OUTCOME="took: \`$SWAP_PING_REMOVE\` came off and \`$SWAP_PING_ADD\` is on, so the hand-fix in the ping above is no longer needed — no action wanted, which is why this comment does not tag anyone"
            else
                log "the retry took '$SWAP_PING_REMOVE' off PR #$CAND_NUM though '$SWAP_PING_ADD' did not stick — it has left the queue"
                RETRY_LEAD="@$MENTION the dev loop"
                RETRY_OUTCOME="half-took: \`$SWAP_PING_REMOVE\` came off, so this PR has left the \`$SWAP_PING_REMOVE\` queue, but \`$SWAP_PING_ADD\` did not stick — the ping above still shows the hand-fix for adding it"
            fi
            # The dequeue is a state change, and if `in-review` was put
            # back by hand it was a human edit the retry just reverted —
            # either way it gets a signal, not a silent swap (#80, #89).
            # Bounded: a dequeued PR is never retried again. A failed
            # comment changes nothing — the labels are already right.
            gh_ pr comment "$CAND_NUM" --repo "$REPO" --body "$RETRY_LEAD retried the label swap flagged in the ping above, and it $RETRY_OUTCOME.

If you had re-added \`$SWAP_PING_REMOVE\` by hand to ask for another pass, this retry is what undid it — on a pinged PR the loop always retries the swap instead of $verb, so a relabel gets swapped straight back (#89). \`scripts/dev-loop.sh --pr $CAND_NUM\` is the way to force a fresh review." \
                >/dev/null 2>&1 \
                || log "could not comment the retry outcome on PR #$CAND_NUM — the labels changed anyway"
        else
            log "skipping PR #$CAND_NUM — its label swap failed and was pinged already (--pr $CAND_NUM forces a review)"
        fi
        i=$(( i + 1 ))
        continue
    fi
    QUEUE_JSON=$(printf '%s' "$CANDIDATES" | jq -c ".[$i]")
    break
    done
}

# ------------------------------------------------------------------- fix stage

# The other half of the review cycle (#90). A review that found something
# blocking labels the PR `fixing`; this stage takes it off that queue, wakes
# the session that WROTE the code, hands it the review, and puts the result
# back on `in-review` for another look.
#
# It resumes rather than starting fresh, which is the exact inverse of the
# reviewer rule one stage down, and both directions matter: the reviewer must
# not remember writing the code or it defends it, and the fixer must, or it
# re-derives from scratch the reasoning that produced the shape being
# criticised. When the session cannot be woken the round still runs, cold —
# and says so in the comment, because a stranger's answer must never be
# dressed up as the author's (#67).
#
# It drains BEFORE the review stage. A PR on `fixing` has a review already
# spent on it and is waiting on nothing but this; a PR on `in-review` is
# waiting for work not yet begun. Finishing what is in flight before starting
# more is the same rule that puts the review stage ahead of the ready queue.
# Nothing starves: a fix round consumes its own `fixing` label, so the queue
# it drains is one it cannot refill.
#
# The rounds are capped in the review stage, not here — the count lives on the
# reviews, and the stage that posts one is the stage that can see the count
# change. This stage runs whatever reached its queue.

if [ -n "$FORCE_PR" ] || [ -n "$FORCE_ISSUE" ]; then
    FIX_JSON=""   # a forced review or a forced issue is not a fix round
else
    select_queued_pr fixing fixing
    FIX_JSON=$QUEUE_JSON
fi

if [ -n "$FIX_JSON" ] && [ "$FIX_JSON" != "null" ]; then
    FIX_PR=$(printf '%s' "$FIX_JSON"    | jq -r '.number')
    FIX_TITLE=$(printf '%s' "$FIX_JSON" | jq -r '.title')
    FIX_HEAD=$(printf '%s' "$FIX_JSON"  | jq -r '.headRefName')

    if [ "$DRY_RUN" = "1" ]; then
        log "DRY RUN — would run a fix round on PR #$FIX_PR: $FIX_TITLE"
        log "  branch $FIX_HEAD   leash ${FIX_LEASH}s   cap ${MAX_FIX_ROUNDS} round(s)"
        exit 0
    fi

    # The findings, before anything else is set up: a fix round with nothing
    # to fix is not a round, and finding that out after waking a session and
    # cutting a worktree wastes both.
    FIX_TMP=$(mktemp -d -t dev-loop-fix)
    if ! latest_review_body "$FIX_PR" > "$FIX_TMP/review.md" || [ ! -s "$FIX_TMP/review.md" ]; then
        log "PR #$FIX_PR is labelled fixing but carries no loop review to answer — flagging it"
        gh_ pr comment "$FIX_PR" --repo "$REPO" --body "@$MENTION this PR is labelled \`fixing\`, but the loop cannot find a review of its own on it to answer — so there is nothing for a fix round to act on, and it has been moved to \`needs-input\` rather than run blind (#90).

If the label was added by hand, \`scripts/dev-loop.sh --pr $FIX_PR\` posts a review first; the fix round then follows from that review's verdict." >/dev/null 2>&1
        swap_pr_labels "$FIX_PR" needs-input fixing
        [ "$?" -eq 1 ] && ping_stuck_pr "$FIX_PR" needs-input \
            "this PR is labelled \`fixing\` with no loop review to answer, and swapping the label off failed too." fixing
        rm -rf "$FIX_TMP"
        exit 1
    fi

    # Has a human pushed to this branch? The loop's own commits carry the
    # ambient git identity, so the author of a commit says nothing about who
    # made it — but the session record's head_sha is the tip the loop itself
    # last pushed, so a branch that has moved past it moved outside the loop.
    # Leave those alone: a fix round would commit on top of someone else's
    # work, and the review that follows would review it (#90).
    #
    # No record means no answer, and no answer is not evidence of a push. The
    # round proceeds, and the comment says the check could not be made rather
    # than implying it passed.
    FIX_RECORD="$SESSION_DIR/pr-$FIX_PR.json"
    FIX_KNOWN_HEAD=$(jq -r '.head_sha // empty' "$FIX_RECORD" 2>/dev/null)
    FIX_PR_HEAD=$(gh_ pr view "$FIX_PR" --repo "$REPO" --json headRefOid --jq '.headRefOid' 2>/dev/null)
    FIX_PUSH_NOTE=""
    if [ -n "$FIX_KNOWN_HEAD" ] && [ -n "$FIX_PR_HEAD" ] && [ "$FIX_KNOWN_HEAD" != "$FIX_PR_HEAD" ]; then
        log "PR #$FIX_PR has moved past the tip the loop pushed ($FIX_KNOWN_HEAD -> $FIX_PR_HEAD) — not fixing over someone else's commits"
        gh_ pr comment "$FIX_PR" --repo "$REPO" --body "@$MENTION a review of this PR found something blocking, but the branch has commits on it that the dev loop did not push — \`$FIX_KNOWN_HEAD\` is the last tip it knows about, and \`$FIX_PR_HEAD\` is the tip now.

So the loop has left it alone rather than committing on top of your work, and moved it to \`needs-input\`. Put \`in-review\` back on it to ask for a fresh review of what is there now (#90)." >/dev/null 2>&1
        swap_pr_labels "$FIX_PR" needs-input fixing
        [ "$?" -eq 1 ] && ping_stuck_pr "$FIX_PR" needs-input \
            "this PR has commits the loop did not push, so it skipped the fix round — and swapping the label off failed too." fixing
        rm -rf "$FIX_TMP"
        exit 1
    fi
    [ -z "$FIX_KNOWN_HEAD" ] && FIX_PUSH_NOTE="The loop has no record of the tip it last pushed for this PR, so it could not check whether anything else has been pushed to the branch."

    # Which round this is, for the fixer and for the comment. The reviews are
    # the count (#90); one has already been posted for the finding being
    # answered, so this round is that number.
    FIX_ROUND=$(count_reviews "$FIX_PR")
    [ -z "$FIX_ROUND" ] && FIX_ROUND="?"
    log "fix round $FIX_ROUND of $MAX_FIX_ROUNDS on PR #$FIX_PR: $FIX_TITLE"

    # The fixer's own account of what it did, for the comment below. Same
    # shape as DEV_LOOP_PR_BODY: the agent writes a file, the script posts it.
    # Exported here so it is in the environment claude is launched with, three
    # frames down inside resume_pr_session.
    export DEV_LOOP_FIX_NOTE="$FIX_TMP/fix-note.md"

    {
        printf 'A review of PR #%s found something blocking, and you are being brought back to answer it. This is **fix round %s of at most %s** — after the cap the loop stops and hands the PR to Hevi, so this is not an unlimited number of attempts (#90).\n\n' \
            "$FIX_PR" "$FIX_ROUND" "$MAX_FIX_ROUNDS"
        printf '## What to do\n\n'
        printf -- '- Address the **blocking** findings in the review below, and commit. The review goes back to a fresh reviewer afterwards, so the fix has to stand on its own.\n'
        printf -- '- The reviewer is a stranger to this code and may be wrong. If a finding is mistaken, say so plainly in the note below and leave the code alone — do not change something you believe is right in order to close a finding. A disagreement stated once is worth more than a change neither of you wanted.\n'
        printf -- '- **Do not try to answer the review'"'"'s question for Hevi.** Reviews here end on a judgement call — "do you want X or Y?" — and that is not yours to settle. Leave it for them; it is not a defect.\n'
        printf -- '- `swift build` must pass, and `scripts/verify-narration.sh` too if you went near approvals, narration or the permission path. The loop runs both after you stop, and a red build sends the PR to Hevi instead of back to review.\n'
        printf -- '- Do not touch the PR, the labels or the remote. The script pushes and comments; you commit.\n\n'
        printf '## What to leave behind\n\n'
        printf 'Write a short note — a few sentences, markdown — to **`%s`**. The loop posts it on the PR as this round'"'"'s reply, so write it to the reviewer: which findings you took, which you did not and why, and anything you could not verify. If you disagreed with something, this is where that goes.\n\n' \
            "$DEV_LOOP_FIX_NOTE"
        printf -- '---\n\n# The review to answer\n\n'
        cat "$FIX_TMP/review.md"
    } > "$FIX_TMP/task.md"

    resume_pr_session "$FIX_PR" fix "$FIX_TMP/task.md"
    FIX_RC=$?
    FIX_MODE=$(cat "$RUN_DIR/resume-mode.txt" 2>/dev/null)
    FIX_MODE_WORD=${FIX_MODE%% *}

    if [ "$FIX_RC" -eq 2 ]; then
        log "the fix round could not start on PR #$FIX_PR — flagging it"
        gh_ pr comment "$FIX_PR" --repo "$REPO" --body "@$MENTION the dev loop tried a fix round on this PR and could not get far enough to start an agent.

Run log: \`$RUN_DIR\`" >/dev/null 2>&1
        swap_pr_labels "$FIX_PR" needs-input fixing
        [ "$?" -eq 1 ] && ping_stuck_pr "$FIX_PR" needs-input \
            "the fix round could not start, and swapping this PR's label off \`fixing\` failed too." fixing
        rm -rf "$FIX_TMP"
        exit 1
    fi

    # An agent killed mid-edit leaves work uncommitted; the same reasoning as
    # the implementing stage. Committing it is what makes the difference
    # between a round that shows where it got to and one thrown away.
    if [ -n "$(git -C "$WT" status --porcelain)" ]; then
        log "uncommitted changes left behind by the fix round — committing them"
        git -C "$WT" add -A
        git -C "$WT" commit --quiet -m "WIP: fix round stopped before this was committed

The round hit its leash or its gate with these changes unstaged. Kept so the
PR shows where it got to rather than discarding the work.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>" || true
    fi

    # What this round added, measured from the tip the PR was at. If GitHub
    # would not say, the worktree's own remote-tracking ref is the same fact
    # locally — an empty left side would make `..HEAD` mean HEAD..HEAD and
    # report every round as having produced nothing.
    FIX_BASE_REV=$FIX_PR_HEAD
    [ -z "$FIX_BASE_REV" ] && FIX_BASE_REV=$(git -C "$WT" rev-parse --verify --quiet "origin/$FIX_HEAD" 2>/dev/null)
    FIX_NEW_HEAD=$(git -C "$WT" rev-parse HEAD 2>/dev/null)
    if [ -n "$FIX_BASE_REV" ]; then
        FIX_COMMITS=$(git -C "$WT" log --reverse --format='- %s' "$FIX_BASE_REV..HEAD" 2>/dev/null)
    else
        # Neither anchor is available. Rather than report "no commits" — which
        # sends the PR to Hevi — say the round cannot be measured and let the
        # gate and the reviewer judge what is there.
        log "WARNING: no anchor to measure PR #$FIX_PR's fix round against; reporting the branch tip instead"
        FIX_COMMITS=$(git -C "$WT" log -1 --format='- %s' 2>/dev/null)
    fi

    if [ -z "$FIX_COMMITS" ] || [ "$FIX_NEW_HEAD" = "$FIX_BASE_REV" ]; then
        # Nothing changed. That is a legitimate outcome — the fixer may have
        # concluded the review was wrong — but it is not a state the cycle can
        # advance from, so it goes to Hevi rather than back to a reviewer that
        # would find the same thing again and spend a round doing it.
        log "the fix round on PR #$FIX_PR produced no commits — flagging it"
        {
            printf '@%s the dev loop ran a fix round on this PR and it produced no commits.\n\n' "$MENTION"
            printf 'The session answering was **%s**%s.\n\n' "${FIX_MODE_WORD:-unknown}" \
                "$([ "$FIX_MODE_WORD" = "cold" ] && printf ' — it did NOT write this code and holds none of its context')"
            if [ -s "$DEV_LOOP_FIX_NOTE" ]; then
                printf -- '---\n\n### What it said\n\n'
                cat "$DEV_LOOP_FIX_NOTE"
                printf '\n\n'
            fi
            printf -- '---\n\nAgent exit %s. Run log: `%s`\n' "$FIX_RC" "$RUN_DIR"
        } > "$RUN_DIR/fix-comment.md"
        gh_ pr comment "$FIX_PR" --repo "$REPO" --body-file "$RUN_DIR/fix-comment.md" >/dev/null 2>&1
        swap_pr_labels "$FIX_PR" needs-input fixing
        [ "$?" -eq 1 ] && ping_stuck_pr "$FIX_PR" needs-input \
            "the fix round produced no commits, and swapping this PR's label off \`fixing\` failed too." fixing
        rm -rf "$FIX_TMP"
        exit 1
    fi

    # The same gate the implementing stage runs, and for the same reason: the
    # PR goes back to a reviewer that will run a build, so sending it there
    # red spends a whole review discovering what two seconds would have said.
    # No second attempt here — the round IS the second attempt.
    log "gate: swift build + verify-narration.sh"
    run_gate
    FIX_GATE_RC=$?
    [ "$FIX_GATE_RC" -eq 0 ] && log "gate GREEN" || log "gate RED: $GATE_NOTE"

    # Pushed either way. A red gate does not make the commits worthless — they
    # are where the round got to, and stranding them in a worktree on this
    # machine is how an hour of work disappears. The label is what carries the
    # verdict; the branch just carries the work.
    BRANCH=$FIX_HEAD
    FIX_PUSHED=1
    push_branch || FIX_PUSHED=0

    if [ "$FIX_GATE_RC" -eq 0 ] && [ "$FIX_PUSHED" = "1" ]; then
        FIX_NEXT_LABEL="in-review"
    else
        FIX_NEXT_LABEL="needs-input"
    fi

    {
        printf '### Fix round %s of at most %s\n\n' "$FIX_ROUND" "$MAX_FIX_ROUNDS"
        if [ "$FIX_MODE_WORD" = "warm" ]; then
            printf 'Answered by the session that wrote this code, resumed — so the reasoning behind the shape being reviewed is context it still holds.\n\n'
        else
            printf '**Answered cold.** The session that wrote this code could not be resumed, so a fresh one did the round: it did not write this code and holds none of its author'"'"'s context. Weigh it accordingly.\n\n'
            printf '<details><summary>Why the resume failed</summary>\n\n```\n%s\n```\n\n</details>\n\n' "${FIX_MODE:-no reason recorded}"
        fi
        if [ -s "$DEV_LOOP_FIX_NOTE" ]; then
            cat "$DEV_LOOP_FIX_NOTE"
            printf '\n\n'
        else
            printf 'The fixer left no note, so what follows is only what it committed.\n\n'
        fi
        printf -- '---\n\n**Commits**\n\n%s\n\n' "$FIX_COMMITS"
        if [ "$FIX_GATE_RC" -eq 0 ]; then
            printf '`swift build` and `scripts/verify-narration.sh` both pass.\n\n'
        else
            printf '**The gate is red:** %s. That is why this is `needs-input` rather than back in the review queue — sending a broken build to a reviewer spends a whole review on something a build would have said. Gate output: `%s`\n\n' \
                "${GATE_NOTE:-no reason recorded}" "$RUN_DIR"
        fi
        [ "$FIX_PUSHED" = "0" ] && printf '**The push failed**, so the commits above exist only in `%s` on this machine and the branch on GitHub is unchanged. Run log: `%s`\n\n' "$WT" "$RUN_DIR"
        [ -n "$FIX_PUSH_NOTE" ] && printf '%s\n\n' "$FIX_PUSH_NOTE"
        if [ "$FIX_NEXT_LABEL" = "in-review" ]; then
            printf 'Back to `in-review` for another look, in a fresh session that has not seen any of this. '
            printf 'The next review states where this PR then stands against the %s-round cap; if it is still blocking after that, the loop stops and asks @%s rather than trying again.\n' \
                "$MAX_FIX_ROUNDS" "$MENTION"
        else
            printf '@%s this needs you — it is not going back for another review as it stands.\n' "$MENTION"
        fi
        printf '\nFix round by natter'"'"'s dev loop (`scripts/dev-loop.sh`). It commits and comments only — nothing merges without @%s.\n' "$MENTION"
    } > "$RUN_DIR/fix-comment.md"

    gh_ pr comment "$FIX_PR" --repo "$REPO" --body-file "$RUN_DIR/fix-comment.md" >/dev/null 2>&1 \
        || log "posting the fix round's comment on PR #$FIX_PR failed — the labels below are the only signal"

    swap_pr_labels "$FIX_PR" "$FIX_NEXT_LABEL" fixing
    FIX_SWAP_RC=$?
    if [ "$FIX_SWAP_RC" -eq 0 ]; then
        log "PR #$FIX_PR dequeued (fixing -> $FIX_NEXT_LABEL)"
    elif [ "$FIX_SWAP_RC" -eq 2 ]; then
        log "PR #$FIX_PR left the fix queue, but '$FIX_NEXT_LABEL' did not stick — the comment above is the only marker"
    else
        # Still on `fixing`, so without a bound the next run would wake the
        # session again and re-do a round that already happened — and burn a
        # round of a capped budget doing it. Ping once, then skip (#84).
        ping_stuck_pr "$FIX_PR" "$FIX_NEXT_LABEL" \
            "the fix round above ran and its commits are pushed, but swapping this PR's labels failed — \`fixing\` is still on it, and without this ping every run would re-run the round." fixing
    fi

    # The review answered and the note written are what this round WAS; they
    # belong with its transcript, not in a temp directory that goes away.
    cp "$FIX_TMP/review.md" "$RUN_DIR/review-answered.md" 2>/dev/null
    cp "$DEV_LOOP_FIX_NOTE" "$RUN_DIR/fix-note.md" 2>/dev/null
    rm -rf "$FIX_TMP"
    [ "$FIX_NEXT_LABEL" = "in-review" ] && [ "$FIX_SWAP_RC" -eq 0 ] && exit 0
    exit 1
fi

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
    select_queued_pr in-review reviewing
    REVIEW_JSON=$QUEUE_JSON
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
    # The reviewer's conclusion arrives as a file it writes, never as a marker
    # parsed out of the comment it posts: this repo's reviewers quote code and
    # quote each other, and a marker matched anywhere in any body is exactly
    # the ambiguity that poisoned the ping-skip (#86). Same shape as
    # DEV_LOOP_QUESTION — agent writes a file, script reads it and acts.
    export DEV_LOOP_VERDICT="$RUN_DIR/verdict.txt"
    {
        sed -e "s|{{PR_NUMBER}}|$PR_NUM|g" \
            -e "s|{{ISSUE_NUMBER}}|${ISSUE_NUM:-unknown}|g" \
            -e "s|{{HEAD_BRANCH}}|$HEAD_REF|g" \
            -e "s|{{BASE_BRANCH}}|$BASE_BRANCH|g" \
            -e "s|{{WORKTREE}}|$WT|g" \
            -e "s|{{REVIEW_PATH}}|$REVIEW_FILE|g" \
            -e "s|{{VERDICT_PATH}}|$DEV_LOOP_VERDICT|g" \
            -e "s|{{LEASH_MIN}}|$(( REVIEW_LEASH / 60 ))|g" \
            -e "s|{{SUBAGENT_MODEL}}|$SUBAGENT_MODEL|g" \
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
            --model "$MODEL" \
            --permission-mode bypassPermissions \
            --output-format stream-json --verbose \
            < "$RUN_DIR/prompt.md" \
            >> "$RUN_DIR/stream.jsonl" 2>> "$RUN_DIR/agent-stderr.log" )
    }

    STARTED=$(date +%s)
    log "running the reviewer (leash ${REVIEW_LEASH}s, fresh session $SESSION_ID, model $MODEL)"
    run_leashed "$REVIEW_LEASH" "$RUN_DIR/leash-fired" review_run
    REVIEW_RC=$?
    [ "$LEASH_FIRED" = "1" ] && log "LEASH FIRED after ${REVIEW_LEASH}s — the reviewer was killed"
    log "reviewer exited $REVIEW_RC after $(( $(date +%s) - STARTED ))s"
    log "subagents spawned: $(count_subagents "$RUN_DIR"/stream.jsonl)"

    # A reviewer killed mid-thought may still have written the file — post
    # what exists. The script posts, never the agent, for the same reason the
    # script opens PRs: every GitHub write on one identity, one code path.
    if [ -s "$REVIEW_FILE" ]; then
        # The verdict picks the label, so `reviewed` stops meaning "a review
        # was posted" and starts meaning "clean as far as the loop can tell".
        # Whitespace and case are forgiven because a trailing newline is not a
        # mistake; anything else is not, because the whole point is that a
        # verdict is one word. BLOCKING now lands in `fixing`, the fix stage's
        # queue (#90) — but only while the cycle has rounds left.
        #
        # Anything unreadable — file missing, empty, or a sentence where a
        # word should be — is QUESTION, never `reviewed`. A reviewer killed by
        # its leash, or one that simply forgot, must not hand back a PR marked
        # as though it had been cleared: that is silent false reassurance, and
        # it fails toward "merge me" instead of toward the human (#80). Logged
        # rather than swallowed, so a reviewer that habitually forgets shows up
        # in the run log instead of quietly defaulting forever (#71).
        VERDICT=""
        VERDICT_DEFAULTED=0
        CAP_HIT=0
        [ -f "$DEV_LOOP_VERDICT" ] && VERDICT=$(head -c 4096 "$DEV_LOOP_VERDICT" \
            | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')
        # How many rounds this PR has already had. The reviews the loop has
        # posted ARE the round count (#90), so this is read from GitHub rather
        # than tracked: no counter file to fall out of step, no extra label
        # whose own swap could fail, and it survives a restart. Counted BEFORE
        # this review is posted, so the review about to land is number
        # PRIOR_REVIEWS + 1 — which the comment below has to name, and the
        # comment goes out before the label does.
        #
        # A count that cannot be established reads as exhausted, never as
        # zero. Zero is the answer that grants another round, and an
        # unbounded cycle is exactly what this cap exists to prevent: the
        # failure has to land on Hevi, not on "go round again" (#80, #84).
        # PRIOR_REVIEWS stays digits-or-empty; the "unknown" case is carried
        # by the emptiness, never by a word standing in a numeric slot, or
        # the ordinal below becomes an arithmetic error in the one path that
        # already went wrong.
        PRIOR_REVIEWS=$(count_reviews "$PR_NUM")
        ROUNDS_LEFT=1
        REVIEW_N=""
        if [ -z "$PRIOR_REVIEWS" ]; then
            log "could not count the reviews already on PR #$PR_NUM — treating the fix cycle as exhausted"
            ROUNDS_LEFT=0
        else
            REVIEW_N=$(( PRIOR_REVIEWS + 1 ))
            [ "$PRIOR_REVIEWS" -ge "$MAX_FIX_ROUNDS" ] && ROUNDS_LEFT=0
        fi
        log "PR #$PR_NUM: ${PRIOR_REVIEWS:-an uncountable number of} review(s) already posted, cap is $MAX_FIX_ROUNDS fix round(s)"

        case "$VERDICT" in
            BLOCKING)
                if [ "$ROUNDS_LEFT" = "1" ]; then
                    VERDICT_LABEL="fixing"
                else
                    # The cap. Two fix rounds means three reviews, and this is
                    # the third: no third attempt, because a change that is
                    # still wrong after two is usually a change whose ISSUE was
                    # wrong, and that is a human problem rather than a fixing
                    # one (#90).
                    VERDICT_LABEL="needs-input"
                    CAP_HIT=1
                fi ;;
            # A judgement call is never handed to the fixer, at any round
            # count. No amount of agent effort resolves a preference, so a
            # fix pass on a QUESTION would burn a round to restate it and
            # then hit the cap anyway — which is most of what the reviews
            # have honestly produced so far (#90).
            QUESTION) VERDICT_LABEL="needs-decision" ;;
            ADVISORY) VERDICT_LABEL="reviewed" ;;
            *)
                log "NO USABLE VERDICT from the reviewer of PR #$PR_NUM (verdict.txt: $(printf '%.40s' "${VERDICT:-<missing or empty>}")) — reading it as QUESTION"
                VERDICT="QUESTION"
                VERDICT_DEFAULTED=1
                VERDICT_LABEL="needs-decision" ;;
        esac
        log "reviewer verdict: $VERDICT -> label '$VERDICT_LABEL' (session $SESSION_ID, model $MODEL)"
        {
            # The marker first, before anything the reviewer wrote: it is what
            # makes this comment countable, and the count is the round number
            # the cap reads (#90). First-thing-in-the-body and bot-authored
            # are both load-bearing — a reviewer quoting this script must not
            # be able to inflate the count and retire its own fix cycle (#86).
            printf '%s\n' "$REVIEW_MARKER"
            cat "$REVIEW_FILE"
            # The same conclusion the label claims, said once in the thread —
            # so a human reading the comment can see a mismatch between what
            # the reviewer argued and what it wrote to the file.
            printf '\n\n---\n\n**Verdict: %s** — this PR is labelled `%s`.' "$VERDICT" "$VERDICT_LABEL"
            [ "$VERDICT_DEFAULTED" = "1" ] && printf ' The reviewer wrote no usable verdict, so the loop read it as `QUESTION` rather than as cleared (#80).'
            # Where this PR stands in the cycle, on every review — so the run
            # that eventually gives up is not the first mention that a budget
            # was being spent.
            if [ -n "$REVIEW_N" ]; then
                printf '\n\nReview %s of at most %s on this PR. ' "$REVIEW_N" "$(( MAX_FIX_ROUNDS + 1 ))"
            else
                printf '\n\nThe loop could not count the reviews already on this PR, so it assumed the fix cycle is spent. '
            fi
            if [ "$VERDICT_LABEL" = "fixing" ]; then
                printf 'The loop will now resume the session that wrote this code and give it the findings above; what it commits comes back here for another review.'
            elif [ "$CAP_HIT" = "1" ]; then
                printf 'That exhausts the fix cycle%s, and this review still finds something blocking — so the loop stops here rather than trying again. A change that is not right after %s attempts is usually a change whose issue was wrong, which is a human problem and not a fixing one (#90).' \
                    "${PRIOR_REVIEWS:+: $PRIOR_REVIEWS fix round(s) have already been spent}" "$MAX_FIX_ROUNDS"
            else
                printf 'No fix round follows — only a `BLOCKING` verdict triggers one.'
            fi
            printf '\n\nReview by natter'"'"'s dev loop (`scripts/dev-loop.sh`), '
            printf 'in a fresh session that did not write this code. '
            printf 'It comments only — nothing merges without @%s.\n' "$MENTION"
        } > "$RUN_DIR/review-final.md"
        if gh_ pr comment "$PR_NUM" --repo "$REPO" --body-file "$RUN_DIR/review-final.md" >/dev/null 2>&1; then
            log "review posted on PR #$PR_NUM"
            swap_pr_labels "$PR_NUM" "$VERDICT_LABEL" in-review
            SWAP_RC=$?
            if [ "$SWAP_RC" -eq 0 ]; then
                log "PR #$PR_NUM dequeued (in-review -> $VERDICT_LABEL)"
                git -C "$MAIN" worktree remove --force "$WT" 2>/dev/null
                exit 0
            fi
            if [ "$SWAP_RC" -eq 2 ]; then
                # in-review came off, so the loop moves on by itself and
                # nothing spins — only the verdict's marker is missing. The
                # ping must say exactly that and no more: claiming "every run
                # re-reviews this" here would be a stated fact about
                # behaviour that is not true (#71).
                {
                    printf '@%s the review above was posted and this PR has left the review queue — but adding the `%s` label failed, so only that marker is missing.\n\n' "$MENTION" "$VERDICT_LABEL"
                    printf 'Nothing re-reviews this PR. Add the label by hand over REST (`gh pr edit` no-ops silently on PR labels, #82), then read it back:\n\n'
                    printf '    gh api --method POST repos/%s/issues/%s/labels -f '"'"'labels[]=%s'"'"'\n' "$REPO" "$PR_NUM" "$VERDICT_LABEL"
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
                ping_stuck_pr "$PR_NUM" "$VERDICT_LABEL" \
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
        -e "s|{{SUBAGENT_MODEL}}|$SUBAGENT_MODEL|g" \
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
        --model "$MODEL" \
        --permission-mode bypassPermissions \
        --output-format stream-json --verbose \
        < "$RUN_DIR/prompt.md" \
        >> "$RUN_DIR/stream.jsonl" 2>> "$RUN_DIR/agent-stderr.log" )
}

agent_resume() {
    ( cd "$WT" && claude -p \
        --resume "$SESSION_ID" \
        --model "$MODEL" \
        --permission-mode bypassPermissions \
        --output-format stream-json --verbose \
        < "$RUN_DIR/retry.md" \
        >> "$RUN_DIR/stream.jsonl" 2>> "$RUN_DIR/agent-stderr.log" )
}

STARTED=$(date +%s)
log "running the agent (leash ${LEASH}s, session $SESSION_ID, model $MODEL)"
run_leashed "$LEASH" "$RUN_DIR/leash-fired" agent_run
AGENT_RC=$?
AGENT_LEASH_FIRED=$LEASH_FIRED
[ "$AGENT_LEASH_FIRED" = "1" ] && log "LEASH FIRED after ${LEASH}s — the agent was killed"
log "agent exited $AGENT_RC after $(( $(date +%s) - STARTED ))s"

# ------------------------------------------------------------------------- gate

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

# Both attempts append to the same stream; the attempt files only exist on the
# resume path. Glob both so this stays right if that ever changes.
log "subagents spawned: $(count_subagents "$RUN_DIR"/stream.jsonl "$RUN_DIR"/stream-attempt-*.jsonl)"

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

push_branch || exit 1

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

# The PR number keys the session record — everything a later run needs to
# bring this session back to answer for its PR (#67). Drafts get one too:
# a draft flagged for input is exactly the PR whose author will be wanted.
PR_NUM=${PR_URL##*/}
case "$PR_NUM" in
    ''|*[!0-9]*) log "WARNING: no PR number in '$PR_URL' — session record not saved; --resume-pr will start cold" ;;
    *) save_pr_session "$PR_NUM" "$NUM" ;;
esac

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

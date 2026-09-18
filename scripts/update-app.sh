#!/bin/bash
# Update the dogfooded Natter.app to the latest `main`, and say what changed.
#
# Usage: scripts/update-app.sh [status|--status] [--branch [NAME]]
#        scripts/update-app.sh update [--yes] [--no-launch] [-c release] [--branch [NAME]]
#
#   (no arguments)   status: what is installed, what is running, what would land
#   update           fetch, fast-forward, build, confirm, swap, relaunch
#   --yes            skip the confirmation — it still prints what is being lost
#   --no-launch      swap the bundle but do not reopen the app
#   -c CONFIG        build configuration, passed to make-app.sh (default: debug)
#   --branch         work on the branch that is checked out, not on main
#   --branch NAME    the same, and refuse unless NAME is the checked-out branch
#
# Exit:  0 = the installed app is current (status), or the update finished
#        1 = the installed app is stale (status), or the build failed and the
#            installed app was left exactly as it was
#        2 = this script could not run: bad arguments, a failed precondition,
#            a missing dependency, or a question it had no terminal to ask
#        (the repo-wide contract — docs/DEV-LOOP.md, the verify-*.sh scripts)
#
# WHY THIS EXISTS (issue #127, raised by @hevi-public 2026-09-01: "we need a
# script for updating the project, so I wouldn't need to always pull main and
# those kinds of things").
#
# The honest description of the problem is not ergonomics. Issue #87 is "the
# loop runs whatever version is checked out, with no signal when that's stale —
# merged fixes silently don't apply", and it cost an evening of fixes looking
# broken when the checkout was simply old. The dogfooding session on the owner's
# Mac has exactly the same failure available to it, and M1's whole subject is
# that A FIX YOU CANNOT CONFIRM YOU ARE RUNNING IS A FIX YOU CANNOT TRUST.
# #81, #83, #51 and #57 are all verified by using the app rather than by reading
# a diff, so this script is their precondition.
#
# That is why the report in the middle is not decoration. `git pull && make-app`
# updates you; only the list of PRs and issues that landed tells you what you
# now have, and without it updating is an act of faith — the #87 failure with
# extra steps.
#
# NO-ARGUMENT IS STATUS, NOT UPDATE. The destructive verb is the one you spell
# out. Status is what gets run ten times per update and it matches the `git
# status` / `brew outdated` reflex; an `update` that fires because someone typed
# the script's name out of curiosity would quit a live session. There is
# deliberately no --dry-run: status already prints exactly what `update` would
# land, because it runs the same report over the same range.
#
# WHAT IT REFUSES TO DO, and why each refusal is a feature:
#
#   - It never stashes. A clearly labelled stash is still a stash of someone's
#     work, and a build made with local edits makes the entire "what changed"
#     report a lie (#127 requirement 1).
#   - It never resolves anything. --ff-only, and "behind" is told apart from
#     "diverged" before anything is merged (#127 requirement 2).
#   - It never switches your branch. The default target is `main` and being on
#     something else is a refusal with the `git switch` command printed, not a
#     checkout run on your behalf. --branch says "I meant this one" — see below.
#   - It never touches the installed app until a signed replacement exists.
#     That half lives in make-app.sh's stage/install split, which this script
#     drives and does not reimplement: the certificate search and the quit loop
#     stay in one place, because an ad-hoc signing fallback silently throws away
#     the microphone and Files & Folders TCC grants.
#
# --BRANCH, the escape hatch (Hevi, 2026-09-18: "Yes, main as main, but I should
# be able to force it with --branch or something"). Refusing off main stays the
# default because dogfooding a feature branch by accident is how you spend an
# evening reproducing a bug that was never on main. But doing it ON PURPOSE is
# a real thing to want — testing a branch in the real app is the only way to
# verify half of M1 — so:
#
#   --branch         builds whatever is checked out right now
#   --branch NAME    builds NAME, and refuses if NAME is not what is checked
#                    out, printing `git switch NAME`. Still never switches.
#
#   Fast-forward-only still applies: with an upstream, the same fetch and the
#   same `merge --ff-only`, against origin/<branch> rather than origin/main. A
#   local-only branch with no upstream has nothing to fetch, so it says so in
#   one line and builds what is there rather than failing — refusing to build a
#   branch you have not pushed would make the flag useless for the case it was
#   asked for.
#
#   Status then reports which branch the installed bundle came FROM (the stamp
#   carries NatterBuildBranch), so a bundle built off a feature branch can never
#   silently read as "up to date with main".
#
# IT RUNS NO PROBES. verify-typed.sh and friends exercise .build/debug/natter —
# the CLI, not the bundle — CI already proves origin/main builds and tests
# green, and every probe spawns a real authenticated `claude`, which costs about
# 25 seconds and actual money. The only check worth doing here is bundle-level
# and free: after `open`, wait for the process and say whether it came up.
#
# (The issue's third hazard bullet, "the flight recorder — this script must not
# verify while the app is alive", is stale. PR 8.5 gave every probe a private
# per-run trace via scripts/lib/trace.sh and CONVENTIONS.md §4 retired the rule.
# No guard was written for it, deliberately.)
#
# THE PARSING IS PYTHON. scripts/lib/update_report.py owns the landed-changes
# report, the fast-forward verdict and the build stamp — the three answers that
# can be wrong without looking wrong — and scripts/test-update-app.py asserts
# them. It never shells out to git; it takes git's OUTPUT as input, which is why
# the test needs no repository. This file keeps the imperative half: git,
# make-app.sh, pgrep, open, and the question it puts to the owner.
#
# On a MacBook Air this quits a live conversation, so the confirmation before
# the quit names it and says what is lost. That path cannot be exercised on a
# machine where nothing is being dogfooded; it is a hand-check on the Air.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PY="$ROOT/scripts/lib/update_report.py"

APP="$ROOT/dist/Natter.app"
STAGED="$ROOT/dist/.next/Natter.app"

# ---------------------------------------------------------------- arguments

MODE=status
ASSUME_YES=0
LAUNCH=1
CONFIG=debug
BRANCH_FLAG=0
BRANCH_NAME=""

while [ $# -gt 0 ]; do
    case "$1" in
        status|--status) MODE=status ;;
        update)          MODE=update ;;
        --yes|-y)        ASSUME_YES=1 ;;
        --no-launch)     LAUNCH=0 ;;
        -c)              CONFIG=${2:-}
                         [ -n "$CONFIG" ] || { echo "-c needs a configuration (debug or release)" >&2; exit 2; }
                         shift ;;
        # An optional value: the next word is the branch name only when there is
        # one and it is not another flag, so `--branch update` cannot swallow
        # the verb and `--branch --yes` cannot name a branch called "--yes".
        --branch)        BRANCH_FLAG=1
                         case "${2:-}" in
                             ""|-*|status|update) ;;
                             *) BRANCH_NAME=$2; shift ;;
                         esac ;;
        -h|--help)       sed -n '2,105p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)               echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
    esac
    shift
done

# ------------------------------------------------------------------- output
# No colour anywhere in this repo's scripts, on purpose: this output is read in
# a terminal, in a pipe and in a dev-loop log, and only one of those three
# renders escape codes.

say()  { printf '%-13s %s\n' "$1" "$2"; }
cont() { printf '%-13s %s\n' "" "$1"; }
fail() { echo "$*" >&2; exit 2; }

# ---------------------------------------------------------------- preflight

command -v git >/dev/null 2>&1 || fail "git is not on PATH"
command -v python3 >/dev/null 2>&1 || fail "python3 is not on PATH (it parses the report — scripts/lib/update_report.py)"
[ -r "$PY" ] || fail "$PY is missing"
[ -x "$ROOT/make-app.sh" ] || fail "$ROOT/make-app.sh is missing or not executable"

# The main clone, derived the way scripts/dev-loop.sh does it. In a linked
# worktree --git-common-dir points back at the main clone's .git, so the two
# differ and we refuse: dist/ and .venv/ belong to the main clone, a worktree
# has neither, and a bundle built in one would walk out of it looking for the
# venv anyway. The visible symptom of a worktree is that $ROOT/.git is a file.
MAIN=$(dirname "$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)")
[ -d "$MAIN" ] || fail "$ROOT is not inside a git checkout"
if [ "$MAIN" != "$ROOT" ]; then
    fail "this is a linked worktree; dist/ and .venv/ belong to the main clone.
       run it there instead: $MAIN/scripts/update-app.sh"
fi

# ------------------------------------------------------------------- target

CURRENT_BRANCH=$(git -C "$ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null)
if [ "$BRANCH_FLAG" = "1" ]; then
    TARGET=${BRANCH_NAME:-$CURRENT_BRANCH}
else
    TARGET=main
fi

# The ref the target tracks. @{upstream} first, because that is the branch's own
# answer; `origin/<name>` second, for a branch pushed without -u. Neither means
# a local-only branch, which --branch builds as-is rather than refusing.
UPSTREAM=$(git -C "$ROOT" rev-parse --abbrev-ref --symbolic-full-name "$TARGET@{upstream}" 2>/dev/null)
if [ -z "$UPSTREAM" ] && git -C "$ROOT" rev-parse --verify --quiet "refs/remotes/origin/$TARGET" >/dev/null 2>&1; then
    UPSTREAM="origin/$TARGET"
fi

# --------------------------------------------------------- process lookups

# Anchored with $ so an editor, a `tail`, or this very script holding that path
# in its command line does not match. This pgrep is make-app.sh's live-quit
# detection, NOT the probe guard PR 8.5 retired: CONVENTIONS.md §4/§5 retired
# the rule that verify-*.sh must check for a running app before trusting the
# flight recorder, and said nothing about knowing whether the app you are about
# to delete is running. Do not "fix" this away.
NATTER_PATTERN='/dist/Natter\.app/Contents/MacOS/Natter$'
SPEECHCHAT_PATTERN='/dist/SpeechChat\.app/Contents/MacOS/SpeechChat$'

# natter_pids [bundle] — pids running a Natter bundle; with an argument, only
# that exact bundle. This machine has more than one clone of this repository, so
# "a Natter is running" and "YOUR Natter is running" are different facts and the
# script says which one it means rather than pretending.
natter_pids() {
    local want="${1:-}" pid comm
    for pid in $(pgrep -f "$NATTER_PATTERN" 2>/dev/null); do
        comm=$(ps -o comm= -p "$pid" 2>/dev/null)
        if [ -z "$want" ]; then
            echo "$pid"
        elif [ "$comm" = "$want/Contents/MacOS/Natter" ]; then
            echo "$pid"
        fi
    done
    return 0
}

# The epoch second a pid started, from `ps -o lstart=` ("Thu Sep 18 20:36:00
# 2026"). etime would be shorter but changes its own format at 24 hours.
pid_started() {
    local lstart
    lstart=$(ps -o lstart= -p "$1" 2>/dev/null) || return 1
    [ -n "$lstart" ] || return 1
    date -j -f '%a %b %e %T %Y' "$lstart" '+%s' 2>/dev/null
}

age_of() { python3 "$PY" age --since "$1" 2>/dev/null || echo "at an unknown time"; }

# Refuse to be run by the app we are about to quit. If Hevi asks Natter's Claude
# to run this, the script is a DESCENDANT of the Natter process, so the quit
# below kills the thing running the swap — half-installed bundle, no report, no
# app. Making it work needs a setsid detach and somewhere for the output to go;
# that is its own issue, and refusing is the honest stopgap.
guard_self_update() {
    local pid="$$" comm
    while :; do
        case "$pid" in ''|0|1|*[!0-9]*) return 0 ;; esac
        comm=$(ps -o comm= -p "$pid" 2>/dev/null)
        case "$comm" in
            */dist/Natter.app/Contents/MacOS/Natter)
                fail "you are asking Natter to update itself (this shell descends from pid $pid).
       The quit would kill the process running the swap.
       Run it from Terminal instead: $ROOT/scripts/update-app.sh update" ;;
        esac
        pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
    done
}

# -------------------------------------------------------- the installed app

# INSTALLED_COMMIT stays empty for both "no bundle" and "no stamp". Every bundle
# built before #127 is stampless and the only honest thing to say about one is
# that we cannot tell what is in it.
INSTALLED_COMMIT=""
INSTALLED_DIRTY=""
INSTALLED_BRANCH=""
INSTALLED_CONFIG=""
INSTALLED_DESC=""
read_installed() {
    INSTALLED_COMMIT=""; INSTALLED_DIRTY=""; INSTALLED_BRANCH=""
    INSTALLED_CONFIG=""; INSTALLED_DESC=""
    [ -d "$APP" ] || return 1
    local tsv
    tsv=$(python3 "$PY" stamp --plist "$APP/Contents/Info.plist" --tsv 2>/dev/null) || return 1
    # The date is only ever shown through INSTALLED_DESC, so it is read and dropped.
    IFS=$'\t' read -r INSTALLED_COMMIT INSTALLED_DIRTY INSTALLED_BRANCH INSTALLED_CONFIG _ <<<"$tsv"
    INSTALLED_DESC=$(python3 "$PY" stamp --plist "$APP/Contents/Info.plist" 2>/dev/null)
    return 0
}

# GIT_TERMINAL_PROMPT=0 turns a missing credential into an error instead of a
# prompt that hangs a script nobody is watching. Status tolerates a failure and
# says the distance is from the last fetch; `update` does not, because
# fast-forwarding onto a stale ref is the very bug being fixed.
FETCH_NOTE=""
try_fetch() {
    if [ -z "$UPSTREAM" ]; then
        FETCH_NOTE="no upstream — nothing to fetch"
        return 1
    fi
    if GIT_TERMINAL_PROMPT=0 git -C "$ROOT" fetch --quiet origin "$TARGET" 2>/dev/null; then
        FETCH_NOTE="fetched just now"
        return 0
    fi
    FETCH_NOTE="COULD NOT FETCH — distance is from the last successful fetch"
    return 1
}

# The "before" side of the report is the STAMP, not the pre-pull HEAD. "You were
# on X" means the app, and the two differ the moment anyone pulls without
# building — which is exactly the state #87 is about. A stamp from a commit this
# clone has never heard of (a branch that was force-pushed away, a bundle copied
# from another Mac) falls back too, rather than producing an empty range.
report_from() {
    if [ -n "$INSTALLED_COMMIT" ] && \
       git -C "$ROOT" cat-file -e "${INSTALLED_COMMIT}^{commit}" 2>/dev/null; then
        printf '%s\n' "$INSTALLED_COMMIT"
    else
        git -C "$ROOT" rev-parse HEAD 2>/dev/null
    fi
}

# owner/name for a github.com remote, nothing for anything else — which is what
# switches the gh enrichment off in a test clone, without a flag.
repo_slug() {
    local url
    url=$(git -C "$ROOT" remote get-url origin 2>/dev/null) || return 0
    case "$url" in *github.com*) ;; *) return 0 ;; esac
    url=${url%.git}; url=${url#*github.com}; url=${url#:}; url=${url#/}
    printf '%s\n' "$url"
}

# build_report <from> <to> — git walks, Python formats.
#
# The gh half is enrichment and nothing else: it turns "#130" into the PR's
# title and its closed issues. Every failure path is swallowed, because THE
# REPORT MUST NEVER FAIL THE UPDATE — an update refused because GitHub was slow
# would be a worse bug than the one this script fixes. `tr -d '\n'` makes each
# gh object one JSONL line, so the shell never constructs JSON itself (a JSON
# string cannot contain a literal newline, so this cannot corrupt one).
build_report() {
    local from="$1" to="$2" log enrich slug pr label
    log=$(git -C "$ROOT" log --first-parent --reverse --format='%h|%s' "$from..$to" 2>/dev/null)
    label=$(git -C "$ROOT" rev-parse --short "$from" 2>/dev/null || printf '%s' "$from")

    slug=$(repo_slug)
    enrich=""
    if [ -n "$slug" ] && [ "${NATTER_UPDATE_NO_GH:-0}" != "1" ] && command -v gh >/dev/null 2>&1; then
        enrich=$(mktemp -t natter-update-enrich) || enrich=""
    fi
    if [ -n "$enrich" ]; then
        for pr in $(printf '%s\n' "$log" | python3 "$PY" prs 2>/dev/null); do
            gh pr view "$pr" --repo "$slug" --json number,title,closingIssuesReferences 2>/dev/null \
                | tr -d '\n' >>"$enrich"
            echo >>"$enrich"
        done
        printf '%s\n' "$log" | python3 "$PY" report --from "$label" --enrich "$enrich"
        rm -f "$enrich"
    else
        printf '%s\n' "$log" | python3 "$PY" report --from "$label"
    fi
    return 0
}

# ------------------------------------------------------------------- status

do_status() {
    local rc=0 head counts verdict ahead behind pids pid started bundle_mtime other comm line tip from

    head=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null)

    # ---- what is installed
    if ! read_installed; then
        if [ -d "$APP" ]; then
            say installed "dist/Natter.app has no build stamp"
            cont "it was built before #127 added one; I can't say what is in it."
            cont "the next update stamps it, and every run after that is exact."
        else
            say installed "nothing at dist/Natter.app"
            cont "run: scripts/update-app.sh update"
        fi
        rc=1
    else
        say installed "$INSTALLED_DESC"
        # A bundle built off a feature branch must never read as "up to date
        # with main": the commit can be an ancestor of origin/main and still be
        # a build of something else entirely.
        if [ -n "$INSTALLED_BRANCH" ] && [ "$INSTALLED_BRANCH" != "$TARGET" ]; then
            cont "this build came from branch '$INSTALLED_BRANCH', not '$TARGET'."
            rc=1
        fi
        if [ "$INSTALLED_DIRTY" = "true" ]; then
            cont "built from a dirty tree, so its commit does not describe it."
            rc=1
        fi
        if [ -n "$INSTALLED_CONFIG" ] && [ "$INSTALLED_CONFIG" != "debug" ]; then
            cont "a $INSTALLED_CONFIG bundle: the verify-*.sh probes run .build/debug/natter,"
            cont "so they do not describe what is installed."
        fi
    fi

    # ---- where the checkout is
    say checkout "$head on $CURRENT_BRANCH  (comparing against $TARGET)"
    try_fetch || true
    if [ -z "$UPSTREAM" ]; then
        say upstream "'$TARGET' is local-only — no upstream to compare with"
    else
        tip=$(git -C "$ROOT" rev-parse --short "$UPSTREAM" 2>/dev/null)
        say "$UPSTREAM" "$tip  ($FETCH_NOTE)"
        counts=$(git -C "$ROOT" rev-list --left-right --count "$TARGET...$UPSTREAM" 2>/dev/null)
        if [ -n "$counts" ]; then
            read -r verdict ahead behind <<<"$(printf '%s' "$counts" | python3 "$PY" verdict)"
            case "$verdict" in
                current)  say state "$TARGET is up to date with $UPSTREAM" ;;
                behind)   say state "$TARGET is $behind commit(s) behind $UPSTREAM"; rc=1 ;;
                ahead)    say state "$TARGET is $ahead commit(s) AHEAD of $UPSTREAM — update would refuse"; rc=1 ;;
                diverged) say state "$TARGET has DIVERGED from $UPSTREAM ($ahead local, $behind remote) — update would refuse"; rc=1 ;;
            esac
        fi
        if [ -n "$INSTALLED_COMMIT" ] && \
           [ "$INSTALLED_COMMIT" != "$(git -C "$ROOT" rev-parse "$UPSTREAM" 2>/dev/null)" ]; then
            rc=1
        fi
    fi

    # ---- what is running
    pids=$(natter_pids "$APP")
    if [ -n "$pids" ]; then
        for pid in $pids; do
            started=$(pid_started "$pid") || started=""
            if [ -n "$started" ]; then
                say running "pid $pid, started $(age_of "$started"), from this checkout"
            else
                say running "pid $pid, from this checkout"
            fi
            # The trap make-app.sh documents: three consecutive fix builds sat
            # unused while a 20-minute-old process kept being "reopened".
            bundle_mtime=$(stat -f %m "$APP/Contents/MacOS/Natter" 2>/dev/null || echo 0)
            if [ -n "$started" ] && [ "$bundle_mtime" -gt 0 ] && [ "$started" -lt "$bundle_mtime" ]; then
                cont "this process PREDATES the installed bundle — it is running an older build."
                cont "quit and reopen it, or: scripts/update-app.sh update"
                rc=1
            fi
        done
    else
        say running "no Natter from this checkout is running"
    fi

    # Not a `$(... case ...)` one-liner: /bin/bash on macOS is 3.2, which cannot
    # parse a `case` inside a command substitution.
    other=""
    for pid in $(natter_pids); do
        comm=$(ps -o comm= -p "$pid" 2>/dev/null)
        case "$comm" in
            "$APP"/*) continue ;;
        esac
        other="${other}pid $pid $comm"$'\n'
    done
    if [ -n "$other" ]; then
        say elsewhere "a Natter from another clone is running:"
        printf '%s' "$other" | while read -r line; do cont "$line"; done
    fi

    if pgrep -f "$SPEECHCHAT_PATTERN" >/dev/null 2>&1; then
        say legacy "a pre-rename SpeechChat.app is still running — it holds the microphone"
        cont "and writes to the same flight recorder. update quits it too."
        rc=1
    fi

    # ---- what would land. Exactly what `update` would install, same function.
    # Said out loud when the range does not start at the stamp, because "landed
    # since HEAD" and "landed since the build you are running" are different
    # questions and only one of them is the one being asked.
    if [ -n "$UPSTREAM" ]; then
        from=$(report_from)
        if [ "$from" != "$INSTALLED_COMMIT" ]; then
            if [ -z "$INSTALLED_COMMIT" ]; then
                say note "no stamp to compare against; the report below is since HEAD."
            else
                say note "the stamped commit is not in this clone; the report below is since HEAD."
            fi
        fi
        echo
        build_report "$from" "$UPSTREAM"
    fi

    return "$rc"
}

# ------------------------------------------------------------ confirmation

# Printed only when THIS checkout's app is actually running. It has to be worth
# reading: the cost of saying yes is a live conversation, quite possibly the one
# being used to ask for the update.
confirm_quit() {
    local pids pid started convo title updated session adhoc kid kcomm claude_alive=0 answer=""
    pids=$(natter_pids "$APP")
    [ -n "$pids" ] || return 0

    pid=$(printf '%s\n' "$pids" | head -n1)
    started=$(pid_started "$pid") || started=""

    echo
    if [ -n "$started" ]; then
        printf 'Natter %s is running (pid %s, started %s).\n' \
            "$(printf '%s' "${INSTALLED_COMMIT:-unknown}" | cut -c1-7)" "$pid" "$(age_of "$started")"
    else
        printf 'Natter %s is running (pid %s).\n' \
            "$(printf '%s' "${INSTALLED_COMMIT:-unknown}" | cut -c1-7)" "$pid"
    fi

    # AppModel reopens the newest-updatedAt conversation at launch and the
    # on-screen selection is not persisted, so this names what WILL come back
    # and does not pretend to know what was on screen.
    convo=$(python3 "$PY" conversation 2>/dev/null) || convo=""
    if [ -n "$convo" ]; then
        IFS=$'\t' read -r title updated session <<<"$convo"
        printf '  most recent conversation: "%s" (last activity %s)\n' \
            "${title:-untitled}" "${updated:-unknown}"
        if [ -z "$session" ]; then
            printf '  that conversation has no Claude session to resume.\n'
        fi
        printf '  Natter reopens the most recently updated conversation on launch, so that one\n'
        printf '  comes back; if you were viewing a different one, pick it again.\n'
    else
        printf '  (couldn'\''t read the conversation list — the update is unaffected)\n'
    fi

    # A `claude` child of the app pid means a reply is probably mid-flight. It is
    # a heuristic, and it is labelled as one.
    for kid in $(pgrep -P "$pid" 2>/dev/null); do
        kcomm=$(ps -o comm= -p "$kid" 2>/dev/null)
        case "$kcomm" in *claude*) claude_alive=1 ;; esac
    done
    # shellcheck disable=SC2016  # the backticks are prose: a `claude` process
    [ "$claude_alive" = "1" ] && \
        printf '  a `claude` subprocess is alive under it: a reply is probably mid-flight and will be lost.\n'

    # Read off the STAGED bundle, so the cost lands in front of the person while
    # they can still say no.
    adhoc=$(codesign -dv "$STAGED" 2>&1 | grep -c 'Signature=adhoc')
    [ "$adhoc" != "0" ] && \
        printf '  this build is ad-hoc signed — the microphone and Files & Folders prompts will come back.\n'

    if [ "$ASSUME_YES" = "1" ]; then
        echo "--yes: quitting it."
        return 0
    fi

    # Read from /dev/tty, not stdin: a piped stdin must not be able to answer a
    # question about killing someone's session. No tty and no --yes is a refusal,
    # never a silent yes — unattended-quiet is exactly what #127 forbids here.
    if [ ! -r /dev/tty ]; then
        echo
        fail "Natter is running and there is no terminal to confirm on.
       Rerun from a terminal, or pass --yes if you really mean it.
       The staged build is kept at dist/.next/Natter.app either way."
    fi

    printf 'Quit and install %s? [y/N] ' "$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null)"
    read -r answer < /dev/tty
    case "$answer" in
        y|Y|yes|Yes|YES) return 0 ;;
    esac
    echo "staged build kept at dist/.next/Natter.app; rerun to install it."
    exit 0
}

# ------------------------------------------------------------------- update

do_update() {
    local dirty untracked counts verdict ahead behind from head_before pid i=0

    if [ "$CURRENT_BRANCH" != "$TARGET" ]; then
        if [ "$BRANCH_FLAG" = "1" ]; then
            fail "--branch $TARGET, but '$CURRENT_BRANCH' is checked out. I do not switch branches.
       run: git -C $ROOT switch $TARGET"
        fi
        fail "on branch '$CURRENT_BRANCH', not main. I do not switch branches.
       run: git -C $ROOT switch main
       or, to build this branch on purpose: scripts/update-app.sh update --branch"
    fi

    # Modified tracked files refuse, staged or not. Untracked files are reported
    # and left entirely alone — they cannot change what the build produces.
    dirty=$(git -C "$ROOT" status --porcelain --untracked-files=no 2>/dev/null)
    if [ -n "$dirty" ]; then
        echo "$dirty" >&2
        fail "the tree has modified tracked files. I will not stash them.
       A build with local edits makes the whole 'what changed' report a lie.
       Commit them, or put them somewhere yourself — that is your call, not mine."
    fi
    untracked=$(git -C "$ROOT" ls-files --others --exclude-standard 2>/dev/null | head -n 5)
    [ -n "$untracked" ] && say note "untracked files present; leaving them alone"

    guard_self_update
    read_installed || true

    if [ -z "$UPSTREAM" ]; then
        say upstream "'$TARGET' is local-only: nothing to fetch, building it as it stands"
    else
        try_fetch || fail "git fetch origin $TARGET failed.
       No credential prompt was shown (GIT_TERMINAL_PROMPT=0). Check the network
       or your git credentials, then rerun."
    fi

    # The report comes BEFORE the merge: the point is to let Hevi decide whether
    # the landed PRs are worth interrupting his session for, and a red build
    # should never get as far as asking a question.
    from=$(report_from)
    head_before=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null)
    if [ -z "$INSTALLED_COMMIT" ]; then
        say note "the installed build has no stamp; I can't say what changed THIS time."
        cont "falling back to what landed since the checkout's HEAD."
    elif [ "$INSTALLED_COMMIT" != "$head_before" ]; then
        say note "the app was built from $(printf '%s' "$INSTALLED_COMMIT" | cut -c1-7); the checkout is at $(printf '%s' "$head_before" | cut -c1-7)."
        cont "the report is from the APP's commit — that is what you are running."
    fi
    echo
    build_report "$from" "${UPSTREAM:-HEAD}"
    echo

    if [ -n "$UPSTREAM" ]; then
        counts=$(git -C "$ROOT" rev-list --left-right --count "$TARGET...$UPSTREAM" 2>/dev/null) \
            || fail "could not compare $TARGET with $UPSTREAM"
        read -r verdict ahead behind <<<"$(printf '%s' "$counts" | python3 "$PY" verdict)"
        case "$verdict" in
            behind)
                git -C "$ROOT" merge --ff-only "$UPSTREAM" >/dev/null 2>&1 \
                    || fail "git merge --ff-only $UPSTREAM failed even though $TARGET is only behind.
       Something changed under us; rerun."
                say pulled "$TARGET fast-forwarded to $(git -C "$ROOT" rev-parse --short HEAD)"
                ;;
            current)
                say pulled "$TARGET was already at $UPSTREAM"
                ;;
            ahead)
                fail "$TARGET is $ahead commit(s) AHEAD of $UPSTREAM. This script never pushes.
       Push them, or move them to another branch — then rerun."
                ;;
            diverged)
                fail "$TARGET has DIVERGED from $UPSTREAM ($ahead local, $behind remote).
       This script never resolves anything (#127 requirement 2).
       inspect: git -C $ROOT log --oneline --left-right $TARGET...$UPSTREAM"
                ;;
        esac
    fi

    # Stage: build, stamp and sign into dist/.next/. Nothing under
    # dist/Natter.app is touched, so a red build leaves the working app exactly
    # where it was — #127 requirement 3.
    echo
    say building "make-app.sh --stage -c $CONFIG"
    if ! "$ROOT/make-app.sh" --stage -c "$CONFIG"; then
        echo
        echo "the build failed. The installed app is untouched — it is still the one" >&2
        echo "you were running. Nothing was quit and nothing was swapped." >&2
        exit 1
    fi

    confirm_quit

    if ! "$ROOT/make-app.sh" --install; then
        echo
        echo "the swap failed. Check dist/ — the staged bundle may still be at" >&2
        echo "dist/.next/Natter.app; rerun to install it." >&2
        exit 1
    fi

    read_installed || true

    if [ "$LAUNCH" = "0" ]; then
        say installed "$(printf '%s' "${INSTALLED_COMMIT:-unknown}" | cut -c1-7) — not relaunched (--no-launch)"
        cont "launch: open $APP"
        return 0
    fi

    open "$APP" || { echo "open $APP failed" >&2; exit 1; }

    # The only smoke check worth running: bundle-level and free. No probe, no
    # claude subprocess, no money. 10 s is generous for a SwiftUI app that has
    # already been through LaunchServices once.
    pid=""
    while [ "$i" -lt 20 ]; do
        pid=$(natter_pids "$APP" | head -n1)
        [ -n "$pid" ] && break
        sleep 0.5
        i=$((i + 1))
    done
    if [ -n "$pid" ]; then
        say running "Natter $(printf '%s' "${INSTALLED_COMMIT:-unknown}" | cut -c1-7) (pid $pid)"
        return 0
    fi
    say running "Natter did not come up within 10s — check Console.app for a crash report"
    return 1
}

# --------------------------------------------------------------------- main

case "$MODE" in
    status) do_status; exit $? ;;
    update) do_update; exit $? ;;
esac

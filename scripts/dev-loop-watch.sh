#!/bin/bash
# Watched foreground runner for the dev loop — the step before launchd.
#
# Runs scripts/dev-loop.sh over and over in a terminal you can see, so ready
# issues get picked up without typing the command each time, while a human is
# still in the room. It dies when the window closes: that is a feature, not a
# limitation. The launchd timer is the next step and it is gated on isolation
# (#65), plus the failure paths having fired at least once while watched.
#
# Usage: dev-loop-watch.sh [--interval SECONDS] [--max-runs N]
#
#   --interval SECONDS   pause between ticks (default 300)
#   --max-runs N         stop after N pickups — an issue implemented or a PR
#                        reviewed each count as one (default: no cap)
#
# Exit status:
#   0  stopped cleanly — Ctrl-C, or --max-runs reached
#   1  stopped itself: dev-loop.sh failed several ticks in a row
#   2  bad arguments, or the loop script is missing
#
# One tick = one invocation of dev-loop.sh, which does its own preflight,
# locking and logging. The wrapper adds only what a loop needs: a timestamped
# line per tick (a quiet terminal must be distinguishable from a wedged one),
# an interruptible sleep, and a stop on repeated *script* failure — an agent
# producing a draft PR is a normal outcome and the loop carries on.
#
# A tick that picks nothing up says WHY. An empty queue, a hit PR cap and a
# held lock ask for three opposite responses — bless an issue, merge a PR,
# wait — and one "nothing ready" for all three reads as idle when the loop is
# blocked (#117). Same principle as the timestamped line, one level finer.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
LOOP="$ROOT/scripts/dev-loop.sh"

# Same config file dev-loop.sh reads; the wrapper needs DEV_LOOP_LEASH to
# judge whether a held lock is live or abandoned. Environment wins.
CONFIG="$HOME/.config/natter-dev-loop/env"
if [ -f "$CONFIG" ]; then
    # shellcheck disable=SC1090
    . "$CONFIG"
fi

INTERVAL=${DEV_LOOP_WATCH_INTERVAL:-300}
MAX_FAILURES=${DEV_LOOP_WATCH_MAX_FAILURES:-3}
LEASH=${DEV_LOOP_LEASH:-3600}
MAX_RUNS=""

STATE_DIR="$HOME/Library/Application Support/natter-dev-loop"
LOCK="$STATE_DIR/loop.lock"
NOOP_FILE="$STATE_DIR/last-noop"   # dev-loop.sh's reason for picking nothing up
LOG_ROOT="$HOME/Library/Logs/natter-dev-loop"

while [ $# -gt 0 ]; do
    case "$1" in
        --interval) INTERVAL=${2:-}; shift ;;
        --max-runs) MAX_RUNS=${2:-}; shift ;;
        -h|--help)  sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)          echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
    esac
    shift
done

case "$INTERVAL" in
    ''|*[!0-9]*) echo "--interval wants a whole number of seconds" >&2; exit 2 ;;
esac
[ "$INTERVAL" -ge 1 ] || { echo "--interval must be at least 1 second" >&2; exit 2; }
if [ -n "$MAX_RUNS" ]; then
    case "$MAX_RUNS" in *[!0-9]*) echo "--max-runs wants a whole number" >&2; exit 2 ;; esac
    [ "$MAX_RUNS" -ge 1 ] || { echo "--max-runs must be at least 1" >&2; exit 2; }
fi
[ -x "$LOOP" ] || { echo "$LOOP is missing or not executable" >&2; exit 2; }

# The wrapper's lines run for hours, so unlike dev-loop.sh they carry the date.
# The prefix keeps them apart from the loop's own output in the same terminal.
log() { printf '%s  watch: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*"; }

# ---------------------------------------------------------------------- signals

# Ctrl-C during the sleep must stop the wrapper immediately, so the sleep runs
# in the background and the wrapper waits on it — a trap interrupts `wait`
# where it would not interrupt a foreground sleep. Ctrl-C during a run reaches
# dev-loop.sh directly (same foreground process group); the wrapper notices
# afterwards and stops rather than ticking again. The loop's own EXIT trap
# releases its lock, so nothing is left held.
STOP=""
SLEEP_PID=""
on_signal() { STOP=1; }
trap on_signal INT TERM
trap '[ -n "$SLEEP_PID" ] && kill "$SLEEP_PID" 2>/dev/null' EXIT

# ------------------------------------------------------------------------ ticks

# "Did this tick pick up work?" cannot be read off the exit status — 0 covers
# both "work done" and "nothing ready". A real pickup always creates a run
# directory under LOG_ROOT, and nothing else does, so the count before and
# after is the honest signal. It is what --max-runs counts: units of work
# attempted (an issue implemented, or a PR reviewed), not ticks slept through.
run_dirs() { find "$LOG_ROOT" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' '; }

lock_age() {
    local started
    started=$(cat "$LOCK/started-at" 2>/dev/null)
    [ -z "$started" ] && started=$(stat -f %m "$LOCK" 2>/dev/null || echo 0)
    echo $(( $(date +%s) - started ))
}

TICK=0
RUNS=0
FAILURES=0

log "watching — every ${INTERVAL}s${MAX_RUNS:+, stopping after $MAX_RUNS pickup(s)}; Ctrl-C to stop"

while :; do
    TICK=$((TICK + 1))

    # A held lock means a run is already going — a manual one, or another
    # watcher's. Skip the tick rather than pile a preflight (a fetch and two
    # GitHub calls) on top of it. A lock older than the leash is abandoned;
    # run anyway and let dev-loop.sh steal it, as it knows how.
    if [ -d "$LOCK" ] && AGE=$(lock_age) && [ "$AGE" -le "$LEASH" ]; then
        log "tick $TICK: nothing picked up: another run has held the lock for ${AGE}s — wait for it to finish"
    else
        BEFORE=$(run_dirs)
        "$LOOP"
        RC=$?
        AFTER=$(run_dirs)

        if [ -n "$STOP" ]; then
            log "interrupted mid-run — the loop's output above says what it left behind"
            break
        fi

        if [ "$RC" -ge 2 ]; then
            # Exit 2 is the script failing (preflight, bad state), not the
            # agent — an agent stopping early exits 1 and is a normal day.
            # A loop that errors every tick is broken; stop instead of
            # hammering on it.
            FAILURES=$((FAILURES + 1))
            log "tick $TICK: dev-loop.sh exited $RC — script failure $FAILURES of $MAX_FAILURES"
            if [ "$FAILURES" -ge "$MAX_FAILURES" ]; then
                log "stopping: $FAILURES script failures in a row — fix the loop before looping it"
                exit 1
            fi
        else
            FAILURES=0
            if [ "$AFTER" -gt "$BEFORE" ]; then
                RUNS=$((RUNS + 1))
                if [ "$RC" -eq 0 ]; then
                    log "tick $TICK: pickup $RUNS${MAX_RUNS:+ of $MAX_RUNS} done — PR opened or review posted"
                else
                    log "tick $TICK: pickup $RUNS${MAX_RUNS:+ of $MAX_RUNS} stopped early — draft, failed review or needs-input; see above"
                fi
                if [ -n "$MAX_RUNS" ] && [ "$RUNS" -ge "$MAX_RUNS" ]; then
                    log "stopping: --max-runs $MAX_RUNS reached"
                    exit 0
                fi
            else
                # Nothing was picked up. Which of the three reasons it was
                # cannot be read off the exit status (all three are 0) or off
                # the run-directory count (none of them makes one), so
                # dev-loop.sh leaves it in $NOOP_FILE and this relays it
                # verbatim — one wording to keep true, not two that drift.
                REASON=$(head -n 1 "$NOOP_FILE" 2>/dev/null)
                if [ -n "$REASON" ]; then
                    log "tick $TICK: nothing picked up: $REASON"
                else
                    log "tick $TICK: nothing picked up, and no reason was recorded — see the loop's output above"
                fi
            fi
        fi
    fi

    [ -n "$STOP" ] && break

    sleep "$INTERVAL" &
    SLEEP_PID=$!
    wait "$SLEEP_PID" 2>/dev/null
    kill "$SLEEP_PID" 2>/dev/null
    SLEEP_PID=""

    [ -n "$STOP" ] && break
done

log "stopped after $TICK tick(s), $RUNS pickup(s)"
exit 0

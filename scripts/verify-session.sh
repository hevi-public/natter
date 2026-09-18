#!/bin/bash
# Headless engine session probe.
#
# Runs `natter chat` for a fixed duration, then reports on the typed JSONL
# trace this run produced (scripts/lib/trace.sh, verification design §2.5).
# `trace_begin` gives the run its own private JSONL and prose files, so
# there is no shared, self-deleting recorder to isolate a slice from any
# more — the whole trace already IS this run (PR 8.5 retired the
# byte-identical prose obligation along with
# scripts/check-log-vocabulary.sh; CONVENTIONS.md §4/§5).
#
# Usage: verify-session.sh [seconds] [extra natter args...]
#   e.g. verify-session.sh 25 --mic toggle
#
# Exit status is the verdict: 0 = clean session, 1 = stalls/lag detected or the
# engine never came up.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/trace.sh
source "$ROOT/scripts/lib/trace.sh"
trace_begin
SECS=${1:-25}
shift || true
OUT=$(mktemp -t natter-verify)

cd "$ROOT" || exit 1

if [ ! -x .build/debug/natter ]; then
  echo "FAIL: .build/debug/natter missing — run swift build first"
  exit 1
fi

echo "=== running: natter chat $* (${SECS}s) ==="
( { sleep "$SECS"; printf '\n'; } | ./.build/debug/natter chat "$@" > "$OUT" 2>&1 )
RC=$?

sleep 1

echo
echo "=== stdout (natter chat, exit $RC) ==="
cat "$OUT"

echo
echo "=== flight recorder, this run only ==="
trace_lines

echo
echo "=== verdict ==="
STARTS=$(trace_count 'engine.start')
STOPS=$(trace_count 'engine.stop')
HEARTBEATS=$(trace_count 'tick alive')
STALLS=$(trace_count 'EVENT LOOP STALL')
LAG=$(trace_count 'tick consumer lag')
FAILED=$(trace_count 'FAILED')

echo "engine start/stop : $STARTS / $STOPS"
echo "tick heartbeats   : $HEARTBEATS  (expect ~1 per 10s of session)"
echo "EVENT LOOP STALL  : $STALLS  (expect 0)"
echo "tick consumer lag : $LAG  (expect 0)"
echo "FAILED lines      : $FAILED  (expect 0)"

VERDICT=0
[ "$STARTS" -lt 1 ] && { echo "  -> engine never started"; VERDICT=1; }
[ "$HEARTBEATS" -lt 1 ] && { echo "  -> no heartbeat: event loop never ran"; VERDICT=1; }
[ "$STALLS" -gt 0 ] && { echo "  -> event loop stalled"; VERDICT=1; }
[ "$LAG" -gt 0 ] && { echo "  -> tick consumer lag present"; VERDICT=1; }
[ "$FAILED" -gt 0 ] && { echo "  -> pipeline failure logged"; VERDICT=1; }
[ "$VERDICT" -eq 0 ] && echo "CLEAN"

echo
echo "(stdout: $OUT   trace: $NATTER_EVENT_LOG   prose: $NATTER_DEBUG_LOG)"
exit $VERDICT

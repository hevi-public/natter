#!/bin/bash
# Headless engine session probe.
#
# Runs `speechtest chat` for a fixed duration, then reports ONLY the flight-recorder
# lines this run produced. The recorder at
#   ~/Library/Application Support/SpeechChat/engine-debug.log
# is shared with the user's bundled app, so the run is isolated by byte offset:
# everything appended while we held the process is ours.
#
# Usage: verify-session.sh [seconds] [extra speechtest args...]
#   e.g. verify-session.sh 25 --mic toggle
#
# Exit status is the verdict: 0 = clean session, 1 = stalls/lag detected or the
# engine never came up.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# Own the recorder outright: the default one is shared with the running GUI
# app and every other CLI session, and it DELETES itself past ~2MB — byte-offset
# isolation silently returns a foreign or truncated slice when either happens.
export SPEECHCHAT_DEBUG_LOG=$(mktemp -t speechchat-enginelog).log
LOG="$SPEECHCHAT_DEBUG_LOG"
SECS=${1:-25}
shift || true
OUT=$(mktemp -t speechchat-verify)

cd "$ROOT" || exit 1

if [ ! -x .build/debug/speechtest ]; then
  echo "FAIL: .build/debug/speechtest missing — run swift build first"
  exit 1
fi

# Byte offset before the run; everything after this is ours.
BEFORE=0
[ -f "$LOG" ] && BEFORE=$(wc -c < "$LOG" | tr -d ' ')

echo "=== running: speechtest chat $* (${SECS}s) ==="
( { sleep "$SECS"; printf '\n'; } | ./.build/debug/speechtest chat "$@" > "$OUT" 2>&1 )
RC=$?

sleep 1
AFTER=0
[ -f "$LOG" ] && AFTER=$(wc -c < "$LOG" | tr -d ' ')
# The recorder DELETES itself past ~2MB on engine start (see openDebugLog).
# When that happens mid-run the byte offset points past the new, smaller file
# and the slice comes back empty or truncated — which reads as a failed run.
# A shrunken log means it rotated: take the whole thing instead.
[ "$AFTER" -lt "$BEFORE" ] && BEFORE=0

SLICE=$(mktemp -t speechchat-slice)
if [ "$AFTER" -gt "$BEFORE" ]; then
  tail -c +$((BEFORE + 1)) "$LOG" > "$SLICE"
fi

echo
echo "=== stdout (speechtest chat, exit $RC) ==="
cat "$OUT"

echo
echo "=== flight recorder, this run only ($(wc -l < "$SLICE" | tr -d ' ') lines) ==="
cat "$SLICE"

echo
echo "=== verdict ==="
STARTS=$(grep -c '=== engine start' "$SLICE")
STOPS=$(grep -c '=== engine stop' "$SLICE")
HEARTBEATS=$(grep -c 'tick alive' "$SLICE")
STALLS=$(grep -c 'EVENT LOOP STALL' "$SLICE")
LAG=$(grep -c 'tick consumer lag' "$SLICE")
FAILED=$(grep -c 'FAILED' "$SLICE")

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
echo "(stdout: $OUT   slice: $SLICE)"
exit $VERDICT

#!/bin/bash
# Silent full-loop engine probe — no microphone, no speakers required.
#
# Drives a real conversation turn through piped stdin, exercising
#   userText -> SEND -> claude -> TTS -> playback -> spokenEnd
# i.e. the whole engine state machine except the mic/STT/endpointing leg.
# Playback still runs while the Mac is muted (muting affects audibility, not
# the audio graph), so `play start` / `play end` still appear in the trace.
#
# The flight recorder is shared with the bundled app, so this isolates its own
# slice by byte offset rather than reading the whole file.
#
# Usage: scripts/verify-typed.sh [--headless] [wait-seconds] [extra speechtest args...]
#        --headless runs the engine over null audio/STT/TTS backends (a Mac
#        with no microphone or speakers; PR 0.6) — same greps, same verdict.
# Exit:  0 = every stage observed and no stalls; 1 = otherwise.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# Own the recorder outright: the default one is shared with the running GUI
# app and every other CLI session, and it DELETES itself past ~2MB — byte-offset
# isolation silently returns a foreign or truncated slice when either happens.
export SPEECHCHAT_DEBUG_LOG=$(mktemp -t speechchat-enginelog).log
LOG="$SPEECHCHAT_DEBUG_LOG"
HEADLESS=""
if [ "${1:-}" = "--headless" ]; then HEADLESS="--headless"; shift; fi
WAIT=${1:-35}
shift || true
MSG=${SPEECHCHAT_PROBE_MSG:-"What is the capital of France? Answer in one short sentence."}
OUT=$(mktemp -t speechchat-typed)

cd "$ROOT" || exit 1
[ -x .build/debug/speechtest ] || { echo "FAIL: run swift build first"; exit 1; }

BEFORE=0
[ -f "$LOG" ] && BEFORE=$(wc -c < "$LOG" | tr -d ' ')

echo "=== typed-loop run: speechtest chat $* $HEADLESS (message at t+5s, quit at t+$((WAIT + 5))s) ==="
# $HEADLESS goes last: the CLI's option parser takes the next argument as a
# flag's value, so it must not precede the caller's own args.
( { sleep 5; printf '%s\n' "$MSG"; sleep "$WAIT"; printf '\n'; } \
    | ./.build/debug/speechtest chat "$@" $HEADLESS > "$OUT" 2>&1 )
RC=$?

sleep 1
SLICE=$(mktemp -t speechchat-typedslice)
AFTER=$(wc -c < "$LOG" | tr -d ' ')
# The recorder DELETES itself past ~2MB on engine start (see openDebugLog).
# When that happens mid-run the byte offset points past the new, smaller file
# and the slice comes back empty or truncated — which reads as a failed run.
# A shrunken log means it rotated: take the whole thing instead.
[ "$AFTER" -lt "$BEFORE" ] && BEFORE=0
[ "$AFTER" -gt "$BEFORE" ] && tail -c +$((BEFORE + 1)) "$LOG" > "$SLICE"

echo
echo "=== stdout (exit $RC) ==="
cat "$OUT"
echo
echo "=== flight recorder, this run only ==="
cat "$SLICE"

echo
echo "=== verdict ==="
V=0
check() {
  local n; n=$(grep -c "$2" "$SLICE")
  printf '%-22s %-4s' "$1" "$n"
  if [ "$n" -ge "$3" ]; then echo "ok"; else echo "MISSING (want >= $3)"; V=1; fi
}
check "engine start"    '=== engine start'        1
check "typed text"      'text '                   1
check "SEND"            'SEND '                   1
check "claude ready"    'clde ready'              1
check "turn done ok"    'clde turnDone err=false' 1
check "playback start"  'play start'              1
check "playback end"    'play end'                1
check "tick heartbeat"  'tick alive'              1
check "engine stop"     '=== engine stop'         1

# The regression metric for the actor refactor: these must stay at zero.
# (One `tick consumer lag` line is excusable only if the audio device changed
# mid-session — `handleAudioConfigChange` restarts the graph synchronously.)
for pat in 'EVENT LOOP STALL' 'tick consumer lag' 'FAILED'; do
  n=$(grep -c "$pat" "$SLICE")
  printf '%-22s %-4s%s\n' "$pat" "$n" "$([ "$n" -eq 0 ] && echo 'ok' || { echo 'PRESENT'; V=1; })"
done

if grep -q '^claude: ' "$OUT"; then echo "reply rendered        ok"; else echo "reply rendered        MISSING"; V=1; fi

[ "$V" -eq 0 ] && echo "TYPED LOOP OK" || echo "TYPED LOOP INCOMPLETE"
echo "(stdout: $OUT   slice: $SLICE)"
exit $V

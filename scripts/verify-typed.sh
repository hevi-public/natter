#!/bin/bash
# Silent full-loop engine probe — no microphone, no speakers required.
#
# Drives a real conversation turn through piped stdin, exercising
#   userText -> SEND -> claude -> TTS -> playback -> spokenEnd
# i.e. the whole engine state machine except the mic/STT/endpointing leg.
# Playback still runs while the Mac is muted (muting affects audibility, not
# the audio graph), so `play start` / `play end` still appear in the trace.
#
# The verdict is read from a typed JSONL trace (scripts/lib/trace.sh,
# verification design §2.5), not grepped off the prose flight recorder —
# PR 8.5 retired that byte-identical obligation along with
# scripts/check-log-vocabulary.sh. `trace_begin` gives this run its own
# private JSONL and prose files, so there is nothing to isolate by byte
# offset: the whole trace already IS this run (CONVENTIONS.md §4).
#
# Usage: scripts/verify-typed.sh [--headless] [wait-seconds] [extra natter args...]
#        --headless runs the engine over null audio/STT/TTS backends (a Mac
#        with no microphone or speakers; PR 0.6) — same checks, same verdict.
# Exit:  0 = every stage observed and no stalls; 1 = otherwise.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/trace.sh
source "$ROOT/scripts/lib/trace.sh"
trace_begin
HEADLESS=""
if [ "${1:-}" = "--headless" ]; then HEADLESS="--headless"; shift; fi
WAIT=${1:-35}
shift || true
MSG=${NATTER_PROBE_MSG:-"What is the capital of France? Answer in one short sentence."}
OUT=$(mktemp -t natter-typed)

cd "$ROOT" || exit 1
[ -x .build/debug/natter ] || { echo "FAIL: run swift build first"; exit 1; }

echo "=== typed-loop run: natter chat $* $HEADLESS (message at t+5s, quit at t+$((WAIT + 5))s) ==="
# $HEADLESS goes last: the CLI's option parser takes the next argument as a
# flag's value, so it must not precede the caller's own args.
( { sleep 5; printf '%s\n' "$MSG"; sleep "$WAIT"; printf '\n'; } \
    | ./.build/debug/natter chat "$@" $HEADLESS > "$OUT" 2>&1 )
RC=$?

sleep 1

echo
echo "=== stdout (exit $RC) ==="
cat "$OUT"
echo
echo "=== flight recorder, this run only ==="
trace_lines

echo
echo "=== verdict ==="
V=0
check() {
  local n; n=$(trace_count "$2")
  printf '%-22s %-4s' "$1" "$n"
  if [ "$n" -ge "$3" ]; then echo "ok"; else echo "MISSING (want >= $3)"; V=1; fi
}
check "engine start"    'engine.start'            1
check "typed text"      'text '                   1
check "SEND"            'SEND '                   1
check "claude ready"    'clde ready'              1
check "turn done ok"    'clde turnDone err=false' 1
check "playback start"  'play start'              1
check "playback end"    'play end'                1
check "tick heartbeat"  'tick alive'              1
check "engine stop"     'engine.stop'             1

# The regression metric for the actor refactor: these must stay at zero.
# (One `tick consumer lag` line is excusable only if the audio device changed
# mid-session — `handleAudioConfigChange` restarts the graph synchronously.)
for pat in 'EVENT LOOP STALL' 'tick consumer lag' 'FAILED'; do
  n=$(trace_count "$pat")
  printf '%-22s %-4s%s\n' "$pat" "$n" "$([ "$n" -eq 0 ] && echo 'ok' || { echo 'PRESENT'; V=1; })"
done

# The reply line starts with the agent's --harness name (`claude: `, or
# `copilot: ` when the caller passed `--harness copilot`; 2026-12-02).
AGENT=claude
PREV=""
for arg in "$@"; do
  [ "$PREV" = "--harness" ] && AGENT=$arg
  PREV=$arg
done
if grep -q "^$AGENT: " "$OUT"; then echo "reply rendered        ok"; else echo "reply rendered        MISSING"; V=1; fi

[ "$V" -eq 0 ] && echo "TYPED LOOP OK" || echo "TYPED LOOP INCOMPLETE"
echo "(stdout: $OUT   trace: $NATTER_EVENT_LOG   prose: $NATTER_DEBUG_LOG)"
exit $V

#!/bin/bash
# NatterHost probe — the engine process a second frontend drives (ADR 0015),
# exercised headless over its host protocol, with a real `claude`. No
# microphone, no speakers, no window.
#
# Two runs, each with its own private trace (`trace_begin`) and private stores
# (a temp NATTER_PERMISSIONS_FILE, so no standing rule on this Mac can
# auto-allow the ask), in a temp workspace:
#
#   reply  start, one typed message, a completed assistant row reached by
#          applying the frames' transcript patches, then `shutdown`.
#   eof    start, a message that needs a tool approval, then the command pipe
#          is closed WITHOUT an answer — what a crashed or quit frontend does.
#          The host must stop the engine (which refuses every parked ask,
#          checklist Q5), give no decision, run nothing, and exit.
#
#          The refusal itself is NOT checkable here: `VoiceSession.stopInternal()`
#          closes the recorder before `denyPendingApprovals`, so its
#          `perm deny-all (engine stop)` line never reaches a trace (verified
#          2026-09-24). It is pinned instead by
#          NatterCompositionTests/StopRefusesParkedAskTests; this probe shows the
#          host reaches that `stop()` on EOF.
#   sidebar  (since the host serves AppModel, ADR 0016) a new conversation,
#          switching back, and a relaunch on the same stores listing both. No
#          claude turn is needed.
#
# scripts/host_driver.py drives the host through anonymous pipes; the verdict
# is read from the typed JSONL trace and the host's own `exited` message.
#
# Usage: scripts/verify-host.sh [reply|eof|sidebar|all]      (default: all)
# Exit:  0 = every check held; 1 = otherwise.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/trace.sh
source "$ROOT/scripts/lib/trace.sh"
WHICH=${1:-all}
HOST=${NATTER_HOST_BIN:-$ROOT/.build/debug/NatterHost}
[ -x "$HOST" ] || { echo "FAIL: $HOST missing — run swift build first"; exit 1; }
[ -x "$NATTER_BIN" ] || { echo "FAIL: $NATTER_BIN missing — run swift build first"; exit 1; }

WORK=$(mktemp -d -t natter-host)
export NATTER_PERMISSIONS_FILE="$WORK/tool-permissions.json"
export NATTER_CONVERSATIONS_FILE="$WORK/conversations.json"
export NATTER_PREFERENCES_FILE="$WORK/preferences.json"
HOST_ARGS=(--headless --capability read-only --cues off --mic toggle --barge-in off --workspace "$WORK")

V=0
check() {  # check <label> <kind-or-substring> <min> [max]
  local n; n=$(trace_count "$2")
  printf '  %-26s %-4s' "$1" "$n"
  if [ "$n" -ge "$3" ] && { [ -z "${4:-}" ] || [ "$n" -le "$4" ]; }; then echo "ok"
  else echo "WANT ${3}${4:+..$4}"; V=1; fi
}
frames_say() {  # frames_say <label> <jq filter over all frames>
  local n; n=$(jq -s "$2" "$HOST_FRAMES" 2>/dev/null || echo 0)
  printf '  %-26s %-4s' "$1" "$n"
  if [ "$n" -ge 1 ]; then echo "ok"; else echo "MISSING"; V=1; fi
}

run() {  # run <scenario>
  trace_begin
  export HOST_FRAMES="$WORK/$1-frames.jsonl"
  echo "=== $1: NatterHost ${HOST_ARGS[*]} ==="
  python3 "$ROOT/scripts/host_driver.py" "$1" "$HOST" "${HOST_ARGS[@]}"
  local rc=$?
  sleep 1
  echo "--- verdict ($1, driver exit $rc) ---"
  [ "$rc" -eq 0 ] || V=1
}

if [ "$WHICH" = reply ] || [ "$WHICH" = all ]; then
  run reply
  check "engine start"             'engine.start'            1
  check "typed text"               'text '                   1
  check "turn done ok"             'clde turnDone err=false' 1
  check "engine stop"              'engine.stop'             1
  frames_say "exited(shutdown)"    '[.[] | select(.exited._0.reason == "shutdown")] | length'
fi

if [ "$WHICH" = eof ] || [ "$WHICH" = all ]; then
  run eof
  check "ask parked"               'perm ASK'                          1
  check "no decision given"        'perm decide'                       0 0
  check "engine stop"              'engine.stop'                       1
  frames_say "exited(inputClosed)" '[.[] | select(.exited._0.reason == "inputClosed")] | length'
  if [ -e "$WORK/permission-probe.tmp" ]; then echo "  tool did not run           RAN"; V=1
  else echo "  tool did not run           ok"; fi
fi

if [ "$WHICH" = sidebar ] || [ "$WHICH" = all ]; then
  run sidebar
  frames_say "two conversations listed" '[.[] | select((.sidebar._0.conversations // []) | length == 2)] | length'
  frames_say "exited(shutdown)"         '[.[] | select(.exited._0.reason == "shutdown")] | length'
fi

echo
[ "$V" -eq 0 ] && echo "verify-host: PASS" || echo "verify-host: FAIL (frames and stores in $WORK)"
exit "$V"

#!/bin/bash
# Tool-permission approval probe — no microphone, no clicking required.
#
# Drives a turn that needs a tool the session hasn't been granted, so the
# claude subprocess parks and asks. The driver WATCHES stdout for the prompt
# and answers only once it actually appears (a fixed sleep raced it), then
# checks that the answer went back and the turn completed instead of
# dead-ending.
#
# Runs with `--mic toggle`, which starts with the mic gated shut: room audio
# cannot barge in and deny the ask mid-probe.
#
# The flight recorder is shared with the bundled app, so this isolates its own
# slice by byte offset rather than reading the whole file.
#
# `a` (always allow) additionally runs a SECOND session and asserts the tool
# runs there with no prompt at all — the "next session doesn't ask" contract.
# It writes its rules to a temp file, never the user's real ones.
#
# `voice` speaks the answer through the speakers instead of typing it, so the
# mic -> STT -> approval path is covered too. It implies `--mic open --aec off`
# (with voice processing on, the engine's AEC cancels the `say` output and the
# mic hears nothing), and needs audible speakers.
#
# Usage: scripts/verify-permission.sh [answer] [extra natter args...]
#          answer: y (allow once, default) | a (always) | n (deny) | voice
#
# NATTER_HOLD=<seconds> sits on the prompt before answering, which is the
# only way to see the "waiting for your approval" cue — an instant answer
# never reaches it. The slice then carries `perm hold cue n` lines (the last
# one marked "window closed"), so the lead-in (~1.5s), the spacing (~2.5s),
# the "never over the announcement" rule and the 2-minute window are all
# checkable from the trace rather than by ear:
#   NATTER_HOLD=30 scripts/verify-permission.sh y
#
# NATTER_NO_NARRATOR=1 makes the approval line skip the on-device
# paraphrase, which is what every Mac without Apple Intelligence gets. The
# slice then carries `perm narrate template` instead of `perm narrate model`,
# so the fallback is checkable on a machine that HAS the model:
#   NATTER_NO_NARRATOR=1 NATTER_HOLD=10 scripts/verify-permission.sh y
# Exit:  0 = the ask/answer round trip was observed; 1 = otherwise.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# Own the recorder outright: the default one is shared with the running GUI
# app and every other CLI session, and it DELETES itself past ~2MB — byte-offset
# isolation silently returns a foreign or truncated slice when either happens.
export NATTER_DEBUG_LOG=$(mktemp -t natter-enginelog).log
LOG="$NATTER_DEBUG_LOG"
ANSWER=${1:-y}
shift || true
# A WRITE, deliberately: read-only shell commands (echo, ls) are auto-approved
# by the CLI's own safety classifier and never reach the approval flow.
MSG=${NATTER_PROBE_MSG:-"Use the Bash tool to run exactly: touch permission-probe.tmp"}
OUT=$(mktemp -t natter-perm)

cd "$ROOT" || exit 1
[ -x .build/debug/natter ] || { echo "FAIL: run swift build first"; exit 1; }

MODE=typed
case "$ANSWER" in
  y) WANT_DECISION='perm allowOnce' ;;
  a) WANT_DECISION='perm allowAlways' ;;
  n) WANT_DECISION='perm deny ' ;;
  voice)
    ANSWER=y; MODE=voice
    WANT_DECISION='perm allowOnce Bash via=voice'
    set -- --mic open --aec off "$@"
    ;;
  *) echo "FAIL: answer must be y, a, n or voice"; exit 1 ;;
esac
export NATTER_ANSWER_MODE="$MODE"

# Voice mode needs the microphone. A running Natter session holds the
# input device, and this probe then records total silence and reports a
# confusing "decision recorded MISSING" instead of the real cause.
if [ "$MODE" = voice ] && pgrep -f "(Natter|SpeechChat)\.app/Contents/MacOS/" > /dev/null; then
  echo "FAIL: the app is running and holds the microphone — quit it, or use 'y' instead."
  exit 1
fi

# Never touch the user's real rules.
export NATTER_PERMISSIONS_FILE=$(mktemp -t natter-perms).json
rm -f "$NATTER_PERMISSIONS_FILE"

rm -f permission-probe.tmp
BEFORE=0
[ -f "$LOG" ] && BEFORE=$(wc -c < "$LOG" | tr -d ' ')

echo "=== permission run: answer '$ANSWER' ==="
# Exported, not inline: the always-allow check runs the driver a SECOND time
# and needs the same message (an inline prefix reached only the first call,
# and the second session quit on the resulting empty line).
export NATTER_PROBE_MSG="$MSG"
export NATTER_PROBE_ANSWER="$ANSWER"
python3 "$ROOT/scripts/permission_driver.py" "$@" > "$OUT" 2>&1
RC=$?

sleep 1
SLICE=$(mktemp -t natter-permslice)
AFTER=$(wc -c < "$LOG" | tr -d ' ')
# The recorder DELETES itself past ~2MB on engine start (see openDebugLog).
# When that happens mid-run the byte offset points past the new, smaller file
# and the slice comes back empty or truncated — which reads as a failed run.
# A shrunken log means it rotated: take the whole thing instead.
[ "$AFTER" -lt "$BEFORE" ] && BEFORE=0
[ "$AFTER" -gt "$BEFORE" ] && tail -c +$((BEFORE + 1)) "$LOG" > "$SLICE"

echo
echo "=== stdout (driver exit $RC) ==="
cat "$OUT"
echo
echo "=== flight recorder, this run only ==="
grep -E 'perm |say |clde |SEND |=== engine' "$SLICE"

echo
echo "=== verdict ==="
V=0
check() {
  local n; n=$(grep -c "$2" "$SLICE")
  printf '%-24s %-4s' "$1" "$n"
  if [ "$n" -ge "$3" ]; then echo "ok"; else echo "MISSING (want >= $3)"; V=1; fi
}
check "permission ask"     'perm ASK'        1
check "decision recorded"  "$WANT_DECISION"  1
check "turn completed"     'clde turnDone'   1
check "engine stop"        '=== engine stop' 1

if grep -q '^\[approval\] ' "$OUT"; then
  echo "prompt rendered          ok"
else
  echo "prompt rendered          MISSING"; V=1
fi

# The tool actually ran (or didn't) — the end-to-end proof, not just the wire.
if [ "$ANSWER" = "n" ]; then
  [ -f permission-probe.tmp ] \
    && { echo "tool blocked             DENIED BUT RAN"; V=1; } \
    || echo "tool blocked             ok"
else
  [ -f permission-probe.tmp ] \
    && echo "tool ran after allow     ok" \
    || { echo "tool ran after allow     MISSING"; V=1; }
fi
rm -f permission-probe.tmp

for pat in 'EVENT LOOP STALL' 'clde FAILED' 'stt  FAILED' 'perm deny-all'; do
  n=$(grep -c "$pat" "$SLICE")
  printf '%-24s %-4s%s\n' "$pat" "$n" "$([ "$n" -eq 0 ] && echo 'ok' || { echo 'PRESENT'; V=1; })"
done

# "Always allow" only means anything if the NEXT session honors it.
if [ "$ANSWER" = "a" ]; then
  echo
  if grep -q '"'"$(printf 'Bash')"'"' "$NATTER_PERMISSIONS_FILE" 2>/dev/null; then
    echo "rule persisted           ok"
  else
    echo "rule persisted           MISSING"; V=1
  fi
  echo "=== second session: the same tool must not prompt ==="
  BEFORE2=$(wc -c < "$LOG" | tr -d ' ')
  NATTER_EXPECT_ASK=0 NATTER_SETTLE=30 \
    python3 "$ROOT/scripts/permission_driver.py" "$@" > "$OUT.2" 2>&1
  sleep 1
  SLICE2=$(mktemp -t natter-permslice2)
  tail -c +$((BEFORE2 + 1)) "$LOG" > "$SLICE2"
  grep -E 'perm |clde tool|SEND ' "$SLICE2"
  if grep -q 'perm auto-allow' "$SLICE2"; then
    echo "second run auto-allowed  ok"
  else
    echo "second run auto-allowed  MISSING"; V=1
  fi
  if grep -q '^\[approval\] ' "$OUT.2"; then
    echo "second run stayed quiet  PROMPTED AGAIN"; V=1
  else
    echo "second run stayed quiet  ok"
  fi
  [ -f permission-probe.tmp ] && echo "second run tool ran      ok" \
    || { echo "second run tool ran      MISSING"; V=1; }
  rm -f permission-probe.tmp
fi

[ "$V" -eq 0 ] && echo "PERMISSION LOOP OK" || echo "PERMISSION LOOP INCOMPLETE"
echo "(stdout: $OUT   slice: $SLICE   rules: $NATTER_PERMISSIONS_FILE)"
exit $V

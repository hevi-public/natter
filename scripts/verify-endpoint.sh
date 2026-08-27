#!/bin/bash
# Endpointing probe — the only one that actually exercises the mic/STT leg.
#
# verify-typed.sh drives the engine through typed text and verify-session.sh
# just watches an idle session, so neither one ever reaches endpointing,
# continuation repair, or the settle window. This one speaks to the mic with
# `say` over the machine's own speakers, which makes the whole leg testable
# without a human in the room — and, because the audio is byte-identical
# between runs, lets the same utterance be compared across config values.
#
# Echo cancellation is forced OFF: with it on the engine cancels its own
# loopback and the recognizer hears nothing. That also means barge-in is
# disabled during the probe, so this cannot test barge-in — use a real voice
# session for that.
#
# The verdict reads the claude session jsonl, not just the app's transcript.
# The app repairs its own transcript on a continuation, so it looks clean
# even when the agent's session is full of overlapping drafts — the session
# file is the only ground truth for what the agent actually saw.
#
# Usage: scripts/verify-endpoint.sh [scenario] [extra speechtest args...]
#   scenario: paused (default) — two phrases split by a mid-thought pause;
#             the whole point: this must reach the agent as ONE message.
#             single — one continuous utterance, the plain happy path.
#
#   scripts/verify-endpoint.sh paused                 # current config
#   scripts/verify-endpoint.sh paused --settle 0      # pre-settle behaviour
#
# Exit: 0 = one send, one user message in the session, no interrupt artifacts.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
LOG="$HOME/Library/Application Support/SpeechChat/engine-debug.log"
SCENARIO=${1:-paused}
shift 2>/dev/null || true

cd "$ROOT" || exit 1
[ -x .build/debug/speechtest ] || { echo "FAIL: run swift build first"; exit 1; }

# A second live engine invalidates this probe two ways, and both are silent:
# its reply audio goes into OUR microphone and gets transcribed as the user
# (observed — a whole conversation about the agent SDK arrived as finals),
# and its lines interleave into the shared flight recorder, so the slice
# attributes its stalls and sends to this run. Refuse rather than report a
# confident wrong answer.
OTHER=$(pgrep -f 'SpeechChat.app/Contents/MacOS/SpeechChat|speechtest chat' | tr '\n' ' ')
if [ -n "${OTHER// /}" ] && [ "${SPEECHCHAT_PROBE_FORCE:-0}" != "1" ]; then
  echo "FAIL: another engine is live (pid ${OTHER% }) — quit SpeechChat.app first."
  echo "      Its speech would be heard as the user, and its log lines land in this run's slice."
  echo "      Override with SPEECHCHAT_PROBE_FORCE=1 if you know it is idle and muted."
  exit 1
fi
# In a git worktree the kokoro venv lives only in the main checkout (gitignored).
[ -e .venv/bin/python ] || echo "note: .venv missing — symlink the main checkout's, or kokoro TTS will fail"

# The probe is a speaker-to-microphone loopback, so it is silently useless on
# a muted machine: say what was observed rather than reporting a false miss.
VOL=$(osascript -e 'output volume of (get volume settings)' 2>/dev/null || echo '?')
MUTED=$(osascript -e 'output muted of (get volume settings)' 2>/dev/null || echo '?')
[ "$MUTED" = "true" ] && echo "WARN: output is muted — the mic will hear nothing"
[ "$VOL" != "?" ] && [ "$VOL" -lt 15 ] 2>/dev/null && echo "WARN: output volume $VOL may be too low for the mic to hear"

case "$SCENARIO" in
  paused)
    # A gap longer than pauseSeconds, so the endpoint genuinely fires between
    # the halves. Recognizer lag is ~1-2s, so the resumed transcript lands
    # ~3s after the first final — inside a settle window, not a short one.
    PHRASES=("So I was thinking we should rename the button" 2 "actually also move it to the left side")
    RUN=26
    ;;
  single)
    PHRASES=("Okay so I was thinking about the settle window and whether it actually works")
    RUN=22
    ;;
  *)
    echo "FAIL: unknown scenario '$SCENARIO' (paused | single)"; exit 1 ;;
esac

OUT=$(mktemp -t speechchat-endpoint)
SLICE=$(mktemp -t speechchat-endpointslice)
BEFORE=0
[ -f "$LOG" ] && BEFORE=$(wc -c < "$LOG" | tr -d ' ')

echo "=== endpoint probe: $SCENARIO — speechtest chat --aec off $* (${RUN}s) ==="
(
  sleep 5
  for p in "${PHRASES[@]}"; do
    # A bare number in the phrase list is a pause between utterances.
    if [[ "$p" =~ ^[0-9.]+$ ]]; then sleep "$p"; else say -r 175 "$p"; fi
  done
) &
SAYPID=$!
{ sleep "$RUN"; printf '\n'; } | ./.build/debug/speechtest chat --aec off "$@" > "$OUT" 2>&1
RC=$?
wait $SAYPID 2>/dev/null

sleep 1
AFTER=$(wc -c < "$LOG" | tr -d ' ')
[ "$AFTER" -gt "$BEFORE" ] && tail -c +$((BEFORE + 1)) "$LOG" > "$SLICE"

echo
echo "=== stdout (exit $RC) ==="
cat "$OUT"
echo
# Volatile transcript lines are ~15 per utterance and say nothing the FINALs
# don't; the turn-taking decisions are what this probe is about.
echo "=== flight recorder, this run only (volatiles elided) ==="
grep -vE 'stt vol|tick alive' "$SLICE"

echo
echo "=== claude session ==="
SESSION=$(grep -o 'clde ready [0-9a-f-]*' "$SLICE" | tail -1 | awk '{print $3}')
JSONL=""
[ -n "$SESSION" ] && JSONL=$(find "$HOME/.claude/projects" -name "${SESSION}*.jsonl" 2>/dev/null | head -1)
if [ -z "$JSONL" ]; then
  echo "no session file found (session id: ${SESSION:-none})"
  USERMSGS=-1; BADINT=-1
else
  echo "$JSONL"
  # A trailing interrupt marker is this probe stopping the engine mid-turn,
  # not a defect. The pathology is an interrupt with ANOTHER user message
  # after it: draft, interrupt, draft-again — what the agent has to reconcile.
  read -r USERMSGS BADINT < <(python3 - "$JSONL" <<'PY'
import json, sys
texts = []
for line in open(sys.argv[1]):
    try: rec = json.loads(line)
    except ValueError: continue
    if rec.get("type") != "user": continue
    content = rec["message"]["content"]
    if isinstance(content, str):
        text = content
    else:
        text = " ".join(b.get("text", "") for b in content
                        if isinstance(b, dict) and b.get("type") == "text")
    if text.strip(): texts.append(text.strip())
real = [t for t in texts if "request interrupted" not in t.lower()]
bad = sum(1 for i, t in enumerate(texts)
          if "request interrupted" in t.lower()
          and any("request interrupted" not in u.lower() for u in texts[i + 1:]))
for t in texts: print("  *", t[:110], file=sys.stderr)
print(len(real), bad)
PY
)
fi

echo
echo "=== verdict ==="
V=0
SENDS=$(grep -c 'SEND ' "$SLICE")
CONTINUES=$(grep -c 'CONTINUE \[' "$SLICE")
ARMS=$(grep -c 'settle arm' "$SLICE")
DISARMS=$(grep -c 'settle disarm' "$SLICE")
FINALS=$(grep -c 'stt FINAL' "$SLICE")

printf '%-24s %s\n' "stt FINALs heard" "$FINALS"
printf '%-24s %s\n' "settle arm / disarm" "$ARMS / $DISARMS"
printf '%-24s %-4s%s\n' "SEND" "$SENDS" "$([ "$SENDS" -eq 1 ] && echo 'ok' || { echo "want exactly 1"; V=1; })"
printf '%-24s %-4s%s\n' "CONTINUE (repairs)" "$CONTINUES" "$([ "$CONTINUES" -eq 0 ] && echo 'ok' || echo 'present — an eager send was reclaimed')"

if [ "$FINALS" -eq 0 ]; then
  echo "  -> the mic heard nothing: check output volume, input device, and mic permission"
  V=1
fi
if [ "$USERMSGS" -ge 0 ]; then
  printf '%-24s %-4s%s\n' "session user messages" "$USERMSGS" "$([ "$USERMSGS" -eq 1 ] && echo 'ok' || { echo 'want exactly 1'; V=1; })"
  printf '%-24s %-4s%s\n' "interrupt artifacts" "$BADINT" "$([ "$BADINT" -eq 0 ] && echo 'ok' || { echo 'PRESENT — the agent saw overlapping drafts'; V=1; })"
else
  echo "session check skipped (no jsonl)"; V=1
fi

for pat in 'EVENT LOOP STALL' 'tick consumer lag' 'FAILED'; do
  n=$(grep -c "$pat" "$SLICE")
  printf '%-24s %-4s%s\n' "$pat" "$n" "$([ "$n" -eq 0 ] && echo 'ok' || { echo 'PRESENT'; V=1; })"
done

[ "$V" -eq 0 ] && echo "ENDPOINT OK" || echo "ENDPOINT PROBLEM"
echo "(stdout: $OUT   slice: $SLICE)"
exit $V

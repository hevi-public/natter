#!/bin/bash
# Thinking-cue probe — no microphone, no listening required.
#
# The agent going quiet mid-turn used to be silent, which eyes-free is
# indistinguishable from "finished", "never heard you" and "crashed"
# (natter#54). A soft `Blow` now repeats while it works, escalating once to
# `Sosumi` if the think runs unusually long. Two contracts pull against each
# other and both are checked here:
#
#   ladder  — a long think MUST sound, at a steady spacing, and MUST escalate
#             exactly once, after which the rhythm slows and never stops.
#   silence — an ordinary quick turn gets AT MOST ONE ping and never a repeat.
#             A metronome on every turn is the regression that would make the
#             app unbearable to live with, and it is what the split between the
#             first ping and the start of the rhythm exists to prevent.
#             (natter#54 asked for total silence here; natter#63 traded exactly
#             one early ping for it, because 9s of nothing still read as the
#             ambiguous gap the whole feature is about.)
#
# The ladder runs under NATTER_THINK_CUE_SCALE, which compresses every
# thinking-cue duration by one factor. That seam exists because the escalation
# is 45s into an UNBROKEN think and no probe can summon that from a live model:
# measured while building this, `sleep 60` gets backgrounded and the turn ENDS
# at 14.7s (correct behaviour, useless fixture), and pushing harder reaches for
# tools that need approval — which suppresses this cue by design. The silence
# contract runs UNSCALED, because that one is about the real numbers.
#
# Both runs drive the CLI through piped stdin (line-oriented, see Chat.swift)
# with `--mic toggle` so the mic starts gated shut and room audio cannot
# interfere, and `--capability full` so the reads are pre-allowed and no
# approval parks the turn.
#
# The verdict is read from a typed JSONL trace (scripts/lib/trace.sh,
# verification design §2.5), not grepped/awk'd off the prose flight recorder
# — PR 8.5 retired that byte-identical obligation along with
# scripts/check-log-vocabulary.sh. The timing arithmetic below reads the
# JSONL `t` field directly (via `trace_tsv`) instead of the rounded "%8.2f"
# prose column.
#
# Usage: scripts/verify-thinking.sh
# Exit:  0 = both contracts held; 1 = otherwise. A run the agent was simply too
#        fast to exercise reports INCONCLUSIVE and does not fail the probe —
#        agent latency is not the thing under test.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/trace.sh
source "$ROOT/scripts/lib/trace.sh"
trace_begin

# Mirrors CueTimings.production in Sources/NatterCues/CueTimings.swift, which is
# the single source of truth since PR 1.3 (the values moved there out of
# ChatEngine with their reasoning). Named here so each tolerance below says WHICH
# constant it is checking, and a retune is an edit in one place.
#
# Tests/NatterCuesTests/VerifyThinkingMirrorTests.swift parses the five
# assignments below out of THIS file and fails if any differs from
# CueTimings.production, so a retune in Swift can no longer leave this probe
# measuring the old numbers and reporting a confident, wrong PASS.
# 0.1, not something gentler: the escalation must actually be REACHED inside
# one unbroken pre-speech think, and those measure ~7s here. At x0.2 the ladder
# wanted 9s and reported INCONCLUSIVE every run. At x0.1 it needs 4.5s, which
# the shortest observed think clears. The tick is 250ms, so spacing below is
# checked with that much quantization allowed.
SCALE=0.1
FIRST_PING=5.0
FIRST_REPEAT_AT=11.0
INTERVAL=6.0
LATE_AFTER=45.0
LATE_INTERVAL=20.0

cd "$ROOT" || exit 1
[ -x .build/debug/natter ] || { echo "FAIL: run swift build first"; exit 1; }

V=0
OUT=$(mktemp -t natter-think)
# Per-run slice of $NATTER_EVENT_LOG (JSONL) — `run` below fills this with
# just the events its own call produced, the same way verify-permission.sh
# isolates its second session, since this script calls `run` twice against
# one shared, append-only trace file.
SLICE=$(mktemp -t natter-thinkslice).jsonl

run() {
  local secs=$1 msg=$2
  local before=0
  [ -f "$NATTER_EVENT_LOG" ] && before=$(wc -l < "$NATTER_EVENT_LOG" | tr -d ' ')
  ( { printf '%s\n' "$msg"; sleep "$secs"; printf '\n'; } \
      | ./.build/debug/natter chat --mic toggle --capability full \
      > "$OUT" 2>&1 )
  sleep 1
  : > "$SLICE"
  [ -f "$NATTER_EVENT_LOG" ] && tail -n +$((before + 1)) "$NATTER_EVENT_LOG" > "$SLICE"
}

check() {
  printf '%-30s %-13s' "$1" "$2"
  case "$3" in
    ok) echo "ok" ;;
    skip) echo "INCONCLUSIVE" ;;
    *) echo "FAIL ($3)"; V=1 ;;
  esac
}

near() { awk -v a="$1" -v b="$2" -v lo="$3" -v hi="$4" 'BEGIN{exit !(a>=b-lo && a<=b+hi)}'; }
scaled() { awk -v v="$1" -v s="$SCALE" 'BEGIN{printf "%.2f", v*s}'; }

# ------------------------------------------------------------- the ladder
# Two sequential file reads before the agent can say anything, which is the
# most reliable way to buy one long UNBROKEN quiet stretch — the shape the
# escalation needs. Compressed by SCALE so it fits in a bearable run.
echo "=== ladder: long think, timings scaled x$SCALE ==="
export NATTER_THINK_CUE_SCALE=$SCALE
run 45 "Using the Read tool, read Sources/NatterCues/Earcons.swift, then scripts/verify-session.sh, then Package.swift, then say done."
unset NATTER_THINK_CUE_SCALE

echo
echo "=== flight recorder, this run only ==="
trace_lines "$SLICE" | grep -E 'think cue|perm ASK|SEND |play |clde tool|clde turnDone|=== engine'

echo
echo "=== verdict: ladder ==="

# The seam's own record: engine.start's thinkCueScale field, not a prose
# suffix that only appears when the value isn't 1.0. Compared as "not 1",
# not "equals $SCALE exactly", so this is not hostage to float round-tripping
# through JSON.
SCALE_APPLIED=$(jq -s \
  '[.[] | select(.kind=="engine.start" and (.data.thinkCueScale != 1))] | length' \
  "$SLICE" 2>/dev/null)
[ "${SCALE_APPLIED:-0}" -ge 1 ] \
  && check "ran scaled" "x$SCALE" ok \
  || check "ran scaled" "-" "seam not applied"

ASKS=$(trace_count 'perm ASK' "$SLICE")
[ "$ASKS" -eq 0 ] && check "no approval interfered" "$ASKS" ok \
                  || check "no approval interfered" "$ASKS" "want 0"

CUES=$(trace_tsv "$SLICE" | awk -F'\t' '$2 ~ /^think cue [0-9]+$/' | wc -l | tr -d ' ')
[ "$CUES" -ge 3 ] && check "cue repeated" "$CUES" ok \
                  || check "cue repeated" "$CUES" "want >= 3"

# Median gap, so one deferred cue (the mid-utterance rule) cannot fail an
# otherwise correct rhythm. The tick is 250ms, so expect that much quantization.
WANT_GAP=$(scaled "$INTERVAL")
GAP=$(trace_tsv "$SLICE" | awk -F'\t' '$2 ~ /^think cue [0-9]+$/{if(p)print $1-p; p=$1}' \
        | sort -n | awk '{a[NR]=$1} END{if(NR)print a[int((NR+1)/2)]}')
if [ -n "$GAP" ]; then
  near "$GAP" "$WANT_GAP" 0.3 0.5 \
    && check "steady spacing" "$(printf '%.2fs' "$GAP")" ok \
    || check "steady spacing" "$(printf '%.2fs' "$GAP")" "want ~${WANT_GAP}s"
else
  check "steady spacing" "-" "too few cues"
fi

# The escalation reports its own quiet time, so this needs no arithmetic over
# timestamps. If the agent never went quiet for that long, say so rather than
# failing: agent latency is not what is under test.
WANT_LATE=$(scaled "$LATE_AFTER")
LATE=$(trace_count 'think cue late' "$SLICE")
QUIET=$(trace_tsv "$SLICE" | sed -n 's/.*think cue late (\([0-9.]*\)s quiet).*/\1/p' | head -1)
if [ "$LATE" -eq 1 ]; then
  check "escalated exactly once" "$LATE" ok
  near "$QUIET" "$WANT_LATE" 1.0 1.5 \
    && check "escalated on time" "${QUIET}s" ok \
    || check "escalated on time" "${QUIET}s" "want ~${WANT_LATE}s"
  # After escalating, the rhythm must slow — that is what stops a hang from
  # ticking like ordinary work, and what keeps it off the mic's calibration.
  WANT_SLOW=$(scaled "$LATE_INTERVAL")
  SLOW=$(trace_tsv "$SLICE" | awk -F'\t' '
    $2 ~ /think cue late/{f=1;t=$1;next}
    f && $2 ~ /^think cue [0-9]+$/{print $1-t; exit}')
  if [ -n "$SLOW" ]; then
    awk -v d="$SLOW" -v w="$WANT_SLOW" 'BEGIN{exit !(d >= w-1.0)}' \
      && check "rhythm slowed after" "$(printf '%.2fs' "$SLOW")" ok \
      || check "rhythm slowed after" "$(printf '%.2fs' "$SLOW")" "want >= ${WANT_SLOW}s"
  else
    check "rhythm slowed after" "-" skip
  fi
elif [ "$LATE" -eq 0 ]; then
  check "escalated exactly once" "0" skip
else
  check "escalated exactly once" "$LATE" "want 1 — escalation not one-shot"
fi

# Never over the agent's own voice. NSSound bypasses the engine's audio graph,
# so a cue landing mid-reply is both audible clutter and uncancelled echo into
# a live mic.
#
# Counts a cue as overlapping if it STARTS within its own duration before
# playback begins, not merely if it lands between the markers: `Blow` runs 1.4s
# and Earcons.play has no handle to stop it, so a cue fired in the synthesis gap
# is still sounding under the reply's first words. The weaker between-markers
# form of this check passed while that overlap was audible.
CUE_LEN=1.4
# A cue inside that window is only a fault if the engine neither cut it nor
# found it already finished. spokenStart calls Earcons.stopWorking() and traces
# whichever it was; only that call can see `isPlaying`, so a window heuristic
# alone cannot tell an audible overlap from a harmless one.
OVER=$(trace_tsv "$SLICE" | awk -F'\t' -v L="$CUE_LEN" '
  $2 ~ /^play start/{ps[++np]=$1}
  $2 ~ /^play end/{pe[++ne]=$1}
  $2 ~ /^think cue cut/ || $2 ~ /^think cue clear/{cut[++ncut]=$1}
  $2 ~ /^think cue [0-9]/ || $2 ~ /^think cue late/{ct[++nc]=$1}
  END{
    for(i=1;i<=nc;i++)
      for(j=1;j<=np;j++){
        end = (j<=ne ? pe[j] : ps[j])
        if(ct[i] > ps[j]-L && ct[i] < end){
          for(k=1;k<=ncut;k++) if(cut[k]>=ct[i] && cut[k]<=ps[j]+0.5) c=1
          if(!c)n++
          c=0
          break
        }
      }
    print n+0
  }')
[ "$OVER" -eq 0 ] && check "never over speech" "$OVER" ok \
                  || check "never over speech" "$OVER" "want 0"

# Deferrals must be bounded. Holding off for queued-but-unplayed audio is a
# counter comparison, and counters can fail to converge — an unbounded hold
# there would be the same silent wedge the buffer-keyed version had.
DEFER=$(trace_tsv "$SLICE" | awk -F'\t' '
  $2 ~ /^think cue deferred/{c++; if(c>m)m=c; next} {c=0} END{print m+0}')
[ "$DEFER" -le 20 ] && check "deferrals bounded" "max $DEFER" ok \
                    || check "deferrals bounded" "max $DEFER" "want <= 20 — wedged"

# Nothing may still be ticking once the turn is over — that state is `listening`
# and it has its own cue (`replyDone`).
AFTER=$(trace_tsv "$SLICE" | awk -F'\t' '
  $2 ~ /^clde turnDone/{f=1} f && $2 ~ /^think cue/{n++} END{print n+0}')
[ "$AFTER" -eq 0 ] && check "silent after the turn" "$AFTER" ok \
                   || check "silent after the turn" "$AFTER" "want 0"

# ------------------------------------------------------------- the silence
# Real timings. A question answered straight from the model has no quiet
# stretch longer than the first grace, so it must produce nothing at all.
echo
echo "=== silence: ordinary turn, real timings ==="
run 30 "Say the word ready and nothing else."

echo
echo "=== flight recorder, this run only ==="
trace_lines "$SLICE" | grep -E 'think cue|SEND |play |clde turnDone|=== engine'

echo
echo "=== verdict: silence ==="
TURN=$(trace_count 'clde turnDone' "$SLICE")
[ "$TURN" -ge 1 ] && check "turn completed" "$TURN" ok \
                  || check "turn completed" "$TURN" "want >= 1"

# How long the agent actually made the user wait before saying anything. Past
# FIRST_REPEAT_AT a second ping is CORRECT, so such a run simply did not
# reproduce the ordinary case — a slow agent must not read as a code fault.
WAIT=$(trace_tsv "$SLICE" | awk -F'\t' '$2 ~ /^SEND /{t=$1} $2 ~ /^play start/{print $1-t; exit}')
# Only actual plays: `deferred`, `cut` and `clear` are the other think-cue lines.
PINGS=$(trace_tsv "$SLICE" | awk -F'\t' '$2 ~ /^think cue [0-9]/ || $2 ~ /^think cue late/' | wc -l | tr -d ' ')
if [ -z "$WAIT" ]; then
  check "no repeats on a short turn" "-" "the agent never spoke"
elif awk -v w="$WAIT" -v r="$FIRST_REPEAT_AT" 'BEGIN{exit !(w < r)}'; then
  [ "$PINGS" -le 1 ] \
    && check "no repeats on a short turn" "$PINGS ping/$(printf '%.1fs' "$WAIT")" ok \
    || check "no repeats on a short turn" "$PINGS ping/$(printf '%.1fs' "$WAIT")" "want <= 1 — rhythm started too early"
else
  check "no repeats on a short turn" "$(printf '%.1fs wait' "$WAIT")" skip
fi

# And when the ping does land, it must land early enough to be answering the
# question the user actually has ("did it hear me?"), which is the whole of
# natter#63. Cut cues count: the ping happened, the reply simply overtook it.
FIRST=$(trace_tsv "$SLICE" | awk -F'\t' '
  $2 ~ /^SEND /{t=$1} $2 ~ /^think cue [0-9]/ || $2 ~ /^think cue late/{print $1-t; exit}')
if [ -z "$FIRST" ]; then
  # Nothing sounded at all: correct whenever the reply beat the ping to it.
  check "ping lands early" "none" skip
else
  near "$FIRST" "$FIRST_PING" 1.0 1.5 \
    && check "ping lands early" "$(printf '%.1fs' "$FIRST")" ok \
    || check "ping lands early" "$(printf '%.1fs' "$FIRST")" "want ~${FIRST_PING}s"
fi

echo
[ "$V" -eq 0 ] && echo "PASS" || echo "FAIL"
exit $V

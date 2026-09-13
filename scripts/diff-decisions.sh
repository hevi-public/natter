#!/bin/bash
# Decision diff — compares what two sessions DECIDED, ignoring everything else.
#
# Why this exists (plan §3 "Rollback and regression detection"): field-tuned
# behaviour is pinned three ways. Replay goldens run in `swift test` on every
# PR; a per-phase human field checklist produces a capture on real hardware;
# and this script is what joins the two — it reduces a prose flight recorder or
# a JSONL trace to the same decision vocabulary `DecisionTrace` uses
# (Sources/NatterTestSupport/Replay/DecisionTrace.swift) and diffs two of them.
#
# So "the occluded-window recipe still behaves the same after PR 3.3" becomes a
# diff of a capture from before against a capture from after, on the machine
# that has a microphone, instead of a person reading two 300-line logs.
#
# Usage:
#   scripts/diff-decisions.sh [--stamps] [--vocabulary] a.log b.jsonl
#
#   --stamps      keep the timestamp column (default: drop it, because two
#                 sessions never start at the same moment and every line would
#                 differ)
#   --vocabulary  print the decision vocabulary and exit (what the Swift side's
#                 test compares against, so the two cannot drift apart)
#
# Either file may be a prose recorder log ("%8.2f <line>") or a JSONL trace
# (one RecordedEvent per line); the format is detected per file. This already
# covers PR 8.5's "probes read JSONL" move — a field prose capture converts to
# JSONL with `natter trace convert-legacy in.log out.jsonl`, and either form
# (or one of each, to diff a legacy capture against a fresh JSONL one) works
# here unchanged.
#
# Exit 0 when the decisions match, 1 when they differ, 2 on a usage error.

set -uo pipefail

# Keep in step with DecisionTrace.vocabulary — DecisionVocabularyTests compares
# `--vocabulary` against it and fails if they drift.
VOCABULARY=(
  "BARGE-IN"
  "CALIBRATE"
  "CONTINUE"
  "PROMOTE volatile"
  "SEND"
  "backchannel ignored"
  "endpoint fire"
  "endpoint hold"
  "gated flush"
  "gated tail duplicate dropped"
  "interrupt ack consumed"
  "mic CLOSED"
  "mic MUTED"
  "mic OPEN"
  "mic mode"
  "mic unmuted"
  "perm "
  "play end"
  "play start"
  "think cue "
)

STAMPS=0
while [ $# -gt 0 ]; do
  case "$1" in
    --stamps) STAMPS=1; shift ;;
    --vocabulary)
      printf '%s\n' "${VOCABULARY[@]}"
      exit 0
      ;;
    -h|--help)
      sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    --) shift; break ;;
    -*) echo "diff-decisions: unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done

if [ $# -ne 2 ]; then
  echo "usage: $(basename "$0") [--stamps] a.log b.log" >&2
  exit 2
fi

for f in "$1" "$2"; do
  if [ ! -f "$f" ]; then
    echo "diff-decisions: no such file: $f" >&2
    exit 2
  fi
done

# One alternation over the vocabulary, anchored at the start of the text column.
PATTERN=$(printf '%s\n' "${VOCABULARY[@]}" | paste -sd'|' - )

# stamp<TAB>text for every recorded line, whichever format the file is in.
normalize() {
  local file="$1"
  local first
  first=$(grep -m1 -v '^[[:space:]]*$' "$file" 2>/dev/null || true)
  if [ "${first:0:1}" = "{" ]; then
    # JSONL: only `raw` kinds carry a prose decision line today. Typed kinds
    # print their name so a future family is visible rather than silently gone.
    python3 - "$file" <<'PY'
import json, sys
for line in open(sys.argv[1], encoding="utf-8"):
    line = line.strip()
    if not line:
        continue
    try:
        event = json.loads(line)
    except ValueError:
        continue
    kind = event.get("kind", "")
    data = event.get("data", {}) or {}
    text = data.get("text", "") if kind == "raw" else kind
    print("%.2f\t%s" % (float(event.get("t", 0.0)), text))
PY
  else
    # Prose: "%8.2f <text>" — the stamp column is right-aligned to 8 and
    # followed by exactly one space (NatterTrace.FlightRecorder.legacyLine).
    sed -nE 's/^[[:space:]]*([0-9]+\.[0-9]+) (.*)$/\1\t\2/p' "$file"
  fi
}

decisions() {
  normalize "$1" | awk -F'\t' -v pattern="$PATTERN" -v stamps="$STAMPS" '
    {
      text = $2
      n = split(pattern, wanted, "|")
      for (i = 1; i <= n; i++) {
        if (index(text, wanted[i]) == 1) {
          if (stamps) printf "%8.2f %s\n", $1, text
          else print text
          next
        }
      }
    }'
}

LEFT=$(mktemp -t decisions-a)
RIGHT=$(mktemp -t decisions-b)
trap 'rm -f "$LEFT" "$RIGHT"' EXIT
decisions "$1" > "$LEFT"
decisions "$2" > "$RIGHT"

echo "decisions: $(wc -l < "$LEFT" | tr -d ' ') in $1, $(wc -l < "$RIGHT" | tr -d ' ') in $2"
if diff -u --label "$1" "$LEFT" --label "$2" "$RIGHT"; then
  echo "decisions identical"
  exit 0
fi
echo "decisions differ — a difference here is a behaviour change (CONVENTIONS.md §6)"
exit 1

#!/bin/bash
# Plays the earcon set at the volumes the app actually uses, so a cue can be
# judged by ear against the ones it has to be told apart from — which is the
# only way this set is ever really designed. Volumes mirror Earcons.swift; the
# rhythm mode's timings mirror CueTimings.production (NatterCues), pinned by
# Tests/NatterCuesTests/ThinkingCueLadderTests.swift.
#
# Usage: scripts/demo-cues.sh [tour|rhythm]
#   tour   — every cue, named, in family order (default)
#   rhythm — what a long think actually sounds like, at real spacing

set -uo pipefail
S=/System/Library/Sounds
play() { printf '  %-14s %-9s ' "$2" "$1"; afplay -v "$3" "$S/$1.aiff"; echo; }

case "${1:-tour}" in
tour)
  echo
  echo "session"
  play Bottle    ready       0.35; sleep 0.6
  play Basso     failure     0.7;  sleep 0.6
  play Purr      recovered   0.5;  sleep 1.0
  echo
  echo "turn"
  play Pop       sent        0.35; sleep 0.6
  play Blow      working     0.1;  sleep 0.6
  play Sosumi    workingLate 0.3;  sleep 0.6
  play Tink      replyDone   0.3;  sleep 1.0
  echo
  echo "approval"
  play Submarine requested   0.5;  sleep 0.6
  play Ping      waiting     0.2;  sleep 0.6
  play Glass     granted     0.4;  sleep 0.6
  play Funk      denied      0.4
  echo
  echo "the three that must never be confused — twice each, back to back:"
  for _ in 1 2; do
    play Blow "working"   0.1; sleep 0.5
    play Ping "waiting"   0.2; sleep 0.5
    play Tink "replyDone" 0.3; sleep 1.0
  done
  echo
  echo "rejected candidate, for comparison — Morse sits between Tink and Ping:"
  play Morse "(not used)" 0.15; sleep 0.5
  play Tink  replyDone    0.3
  ;;
rhythm)
  echo
  echo "a long think, at the real timings. ~70s."
  echo
  printf '  0s   sent\n'; afplay -v 0.35 "$S/Pop.aiff"
  sleep 5
  for i in 1 2 3 4 5 6 7; do
    printf '  %-4s working %s\n' "$((5 + (i-1)*6))s" "$i"
    afplay -v 0.1 "$S/Blow.aiff"; sleep 6
  done
  printf '  47s  workingLate — "this is taking a while"\n'
  afplay -v 0.3 "$S/Sosumi.aiff"; sleep 20
  printf '  67s  working (slow rhythm from here on)\n'
  afplay -v 0.1 "$S/Blow.aiff"; sleep 3
  printf '  ...  and if it finishes:\n'
  printf '       replyDone\n'; afplay -v 0.3 "$S/Tink.aiff"
  ;;
*) echo "usage: $0 [tour|rhythm]"; exit 1 ;;
esac
echo

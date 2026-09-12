#!/bin/bash
# Log-vocabulary check — makes the verify scripts' implicit API explicit.
#
# scripts/verify-typed.sh, verify-session.sh, verify-permission.sh and
# verify-thinking.sh grep the engine's flight recorder for prose fragments
# (`perm ASK`, `clde turnDone`, `tick alive`, …). Nothing else pins those
# fragments, so a harmless-looking rewording of a log line is a probe that
# silently stops seeing anything (ADR 0006). This script extracts every
# literal the probes grep/awk for and requires each to appear, verbatim, in
#   Tests/NatterTraceTests/Fixtures/legacy-log-vocabulary.txt
# which the formatter tests assert against as log families become typed. The
# fixture must also carry nothing the probes no longer use, so it stays an
# honest list rather than a growing one.
#
# Extraction is by shape, not by parsing bash: single-quoted arguments to
# grep, `check "<label>" '<pattern>'` rows, `for pat in '…'` lists,
# `WANT_DECISION='…'` assignments, and `/…/` regexes inside awk programs. A
# regex alternation (`a|b`) contributes each branch; a pattern is cut at its
# first regex metacharacter and the literal prefix is what must be in the
# vocabulary (`think cue [0-9]+$` pins `think cue`). Trailing whitespace is
# not significant in the comparison.
#
# Usage: scripts/check-log-vocabulary.sh          # exit 0 = vocabulary matches
#        scripts/check-log-vocabulary.sh --print  # list the extracted literals
# Retired in Phase 8 when the probes read JSONL (plan §3, 8.5).

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FIXTURE="$ROOT/Tests/NatterTraceTests/Fixtures/legacy-log-vocabulary.txt"

# The probes that read the flight recorder are exactly the ones that own a
# recorder file via SPEECHCHAT_DEBUG_LOG.
PROBES=$(grep -l 'SPEECHCHAT_DEBUG_LOG' "$ROOT"/scripts/verify-*.sh)

extract() {
  local f="$1"
  # 1. grep 'pattern' (any flags in between), skipping greps over the probe's
  #    own stdout capture ($OUT): those are CLI output, not recorder lines.
  grep -v '"\$OUT' "$f" | grep -oE "grep( -[a-zA-Z]+)* '[^']*'" | sed -E "s/^grep( -[a-zA-Z]+)* '//; s/'$//"
  # 2. check "label" 'pattern' rows.
  grep -oE "^ *check \"[^\"]*\" +'[^']*'" "$f" | sed -E "s/^.*\" +'//; s/'$//"
  # 3. for pat in 'a' 'b' …
  grep -E "^ *for [a-z]+ in '" "$f" | grep -oE "'[^']*'" | tr -d "'"
  # 4. WANT_DECISION='…'
  grep -oE "WANT_DECISION='[^']*'" "$f" | sed -E "s/^WANT_DECISION='//; s/'$//"
  # 5. /regex/ inside awk programs (lines that invoke awk, or continue one).
  grep -E "awk |^ +(/|[a-z&|!]*/)" "$f" | grep -oE "/[^/]+/\{|/[^/]+/\)|/[^/]+/ " \
    | sed -E 's#^/##; s#/[{) ]$##'
}

literals() {
  extract "$1" \
    | grep -v '\$[A-Za-z_{(]' \
    | tr '|' '\n' \
    | sed -E 's/^\^//; s/[][(){}.*+?^$\\].*$//; s/[[:space:]]+$//' \
    | awk 'length($0) >= 3'
}

WANT=$( for f in $PROBES; do literals "$f"; done | sort -u )

if [ "${1:-}" = "--print" ]; then
  printf '%s\n' "$WANT"
  exit 0
fi

if [ ! -f "$FIXTURE" ]; then
  echo "FAIL: $FIXTURE missing — create it from: $0 --print"
  exit 1
fi

HAVE=$( sed -E 's/[[:space:]]+$//' "$FIXTURE" | grep -v '^#' | awk 'NF' | sort -u )

V=0
MISSING=$(comm -23 <(printf '%s\n' "$WANT") <(printf '%s\n' "$HAVE"))
STALE=$(comm -13 <(printf '%s\n' "$WANT") <(printf '%s\n' "$HAVE"))
if [ -n "$MISSING" ]; then
  echo "VOCABULARY: probes grep for these, but the fixture lacks them:"
  printf '%s\n' "$MISSING" | sed 's/^/  /'
  V=1
fi
if [ -n "$STALE" ]; then
  echo "VOCABULARY: the fixture lists these, but no probe uses them any more:"
  printf '%s\n' "$STALE" | sed 's/^/  /'
  V=1
fi

N=$(printf '%s\n' "$WANT" | awk 'NF' | wc -l | tr -d ' ')
if [ "$V" -eq 0 ]; then
  echo "log vocabulary OK: $N literals from $(echo "$PROBES" | wc -l | tr -d ' ') probes all in $(basename "$FIXTURE")"
else
  echo "check-log-vocabulary: fixture out of step (regenerate with: $0 --print)"
fi
exit $V

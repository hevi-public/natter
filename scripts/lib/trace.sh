#!/bin/bash
# Shared trace helpers for the JSONL probes (scripts/verify-typed.sh,
# verify-session.sh, verify-permission.sh, verify-thinking.sh) — plan §3
# PR 8.5, verification design §2.5.
#
# The probes used to grep the legacy prose flight recorder directly, pinned
# byte-for-byte by scripts/check-log-vocabulary.sh (retired in the same PR
# that added this file). They now read the typed JSONL trace instead — the
# prose sink stays ON (NATTER_DEBUG_LOG), because a human still opens it, but
# no probe greps it for a verdict any more.
#
# Source this file, then:
#   trace_begin              start a fresh, private trace for one probe run —
#                             sets NATTER_EVENT_LOG (JSONL) *and*
#                             NATTER_DEBUG_LOG (prose), and exports both, and
#                             turns the speech-timing history off
#                             (NATTER_SPEECH_TIMING_LOG=""), so a probe's
#                             scripted run never lands in the user's averages.
#   trace_count <pattern>    count of matching events in $NATTER_EVENT_LOG.
#                             A dotted lower-case pattern ("engine.start",
#                             "engine.*") counts by EventKind name; anything
#                             else counts `.raw` events whose text CONTAINS it
#                             (the old `grep -c` semantics, minus the regex).
#   trace_lines               the trace rendered back through the legacy
#                             prose formatter (`natter trace timeline`) — for
#                             a probe's "what happened" printout, not its
#                             verdict.
#   trace_tsv                 "t<TAB>text" for every `.raw` event, in file
#                             order — what verify-thinking.sh's awk timing
#                             arithmetic runs over, reading `t` straight off
#                             the JSONL field instead of a rounded "%8.2f"
#                             prose column.
#
# Requires jq (present on this machine — see the verification design's
# 2026-09-12 toolchain note) and the built `natter` binary for trace_lines.
#
# NATTER_BIN may be overridden by a caller that built somewhere else
# (e.g. a release configuration); it defaults to the debug binary every
# probe already requires before it will run at all.

TRACE_LIB_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
NATTER_BIN="${NATTER_BIN:-$TRACE_LIB_ROOT/.build/debug/natter}"

# Starts a fresh, PRIVATE trace for one probe run. Both paths are unique
# temp files (mktemp), so unlike the days of one shared, self-deleting
# recorder, there is no other session's data to isolate by byte offset —
# the whole file already IS "this run only" (CONVENTIONS.md §4, the
# "untrustworthy while the GUI app is running" rule this retires).
trace_begin() {
    NATTER_EVENT_LOG=$(mktemp -t natter-events).jsonl
    rm -f "$NATTER_EVENT_LOG"
    export NATTER_EVENT_LOG
    NATTER_DEBUG_LOG=$(mktemp -t natter-enginelog).log
    export NATTER_DEBUG_LOG
    # The history file (natter#191) is shared by every live session and never
    # rotated. A live probe IS a live session, so without this it would append
    # its short scripted turns there (review of natter#200, 2026-09-26). Its
    # tts.* events still reach NATTER_EVENT_LOG above.
    export NATTER_SPEECH_TIMING_LOG=""
}

# True if $1 looks like an EventKind name ("engine.start") rather than a raw
# substring ("tick alive"): lower-case, dot-separated, no spaces. Every raw
# substring the probes search for contains a space, so this is unambiguous
# today; a future all-typed vocabulary only needs this heuristic to stay
# conservative, never wrong in the other direction.
_trace_is_kind_pattern() {
    [[ "$1" =~ ^[a-z]+(\.[a-z*]+)+$ ]]
}

# trace_count <kind-or-raw-substring> [file] — the JSONL replacement for
# `grep -c "$pattern" "$SLICE"`.
trace_count() {
    local pattern="$1" file="${2:-$NATTER_EVENT_LOG}"
    [ -s "$file" ] || { echo 0; return; }
    if _trace_is_kind_pattern "$pattern"; then
        jq -s --arg k "$pattern" '[.[] | select(.kind==$k)] | length' "$file"
    else
        jq -s --arg p "$pattern" \
            '[.[] | select(.kind=="raw" and ((.data.text // "") | contains($p)))] | length' \
            "$file"
    fi
}

# trace_lines [file] — the trace rendered back through the legacy prose
# formatter (byte-identical to what LegacyProseSink would have written: both
# call FlightRecorder.legacyLine). Display only; no probe's verdict depends
# on this.
trace_lines() {
    local file="${1:-$NATTER_EVENT_LOG}"
    [ -s "$file" ] || return 0
    "$NATTER_BIN" trace timeline "$file"
}

# trace_tsv [file] — "t<TAB>text" for every `.raw` event, in file order.
# `.raw` carries its legacy body verbatim (RecordedEvent.swift), so this
# reconstructs exactly the text half of the old "%8.2f <text>" prose line;
# only the stamp's rounding and column padding are gone, and no existing
# awk/grep pattern in the probes depends on either.
trace_tsv() {
    local file="${1:-$NATTER_EVENT_LOG}"
    [ -s "$file" ] || return 0
    jq -r 'select(.kind=="raw") | "\(.t)\t\(.data.text)"' "$file"
}

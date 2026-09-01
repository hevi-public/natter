#!/bin/bash
# Regression check for issue #31 — the runaway SwiftUI layout loop that crashed
# the app (EXC_BREAKPOINT / SIGTRAP) ~13 minutes into a conversation.
#
# Drives Sources/LayoutLoopProbe against a synthetic conversation and counts
# state writes per main-runloop iteration. Hundreds in a single pass means a
# rule is writing @State from inside NSHostingView.layout() again.
#
# THIS REPORTS NUMBERS, NOT A PASS/FAIL ON THE COUNTS. It fails only on things
# that are unambiguous — the harness not building, or a run of the CURRENT
# shape dying on a signal, which is the crash itself. The counts are printed
# for a human to read, because #31's own record is 7, 9, 14, 21, 49, 94, 267,
# 351, 386 and 424 re-entries across runs of the SAME unfixed code. A threshold
# should be chosen from collected numbers for the fixed shape, not guessed here.
#
# Usage: verify-layout-loop.sh [runs-per-config] [--control] [--quick]
#
#   --control   ALSO run the pre-#32 shape, to confirm the harness can still
#               see the bug it exists to catch. Do this after changing either
#               ChatView's transcript or the harness — a harness that has
#               quietly stopped reproducing passes everything forever.
#   --quick     one short run per config, for checking the harness still works.
#
# ⚠️ OPENS WINDOWS, so it needs a window server and cannot run headless. That
# is why it is NOT in the dev-loop gate — see docs/DEV-LOOP.md.
#
# ⚠️ "(BEHIND)" / a large gap in the "no approvals" config is a harness
# artifact, not a regression: that configuration shows a resting follow lag in
# BOTH the current and pre-#32 shapes, so it belongs to the config.
#
# ⚠️ STOCHASTIC. Measured on 2026-09-01, six seconds per run: the pre-#32 shape
# gave a hard SIGTRAP in one config, peak 66 in another, and peak 8 — barely
# above the current shape's 7 — in a third. One clean run proves nothing, in
# either direction.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

RUNS=2
CONTROL=0
QUICK=0
for arg in "$@"; do
    case "$arg" in
        --control) CONTROL=1 ;;
        --quick)   QUICK=1; RUNS=1 ;;
        [0-9]*)    RUNS="$arg" ;;
        *) echo "unknown argument: $arg" >&2; exit 1 ;;
    esac
done

SECS=${PROBE_SECONDS:-14}
[[ $QUICK -eq 1 ]] && SECS=${PROBE_SECONDS:-6}

echo "building…"
if ! swift build --product LayoutLoopProbe 2>&1 | tail -3; then
    echo "FAIL: harness does not build — it mirrors ChatView, so this usually"
    echo "      means ChatView changed and the harness was not kept in step."
    exit 1
fi
BIN=$(swift build --product LayoutLoopProbe --show-bin-path)/LayoutLoopProbe

# Each config isolates a different way into the loop.
#   label | env
CONFIGS=(
    "classic, approval churn      |"
    "classic, no approvals        |PROBE_APPROVALS=0"
    "classic, unpin path armed    |PROBE_SCROLL=force"
    "blocks (#112), approval churn|PROBE_SCENARIO=blocks"
    "blocks (#112), unpin armed   |PROBE_SCENARIO=blocks PROBE_SCROLL=force"
)

DIED=0        # a run of the current shape died on a signal — the crash itself
CONTROL_SAW=0 # the control reproduced something

# Runs the probe once. Prints "follow=N unpin=N" or a death note.
# Returns the probe's exit status.
run_one() {  # mode, env-string
    local mode="$1" extra="$2" out rc line
    out=$(env $extra PROBE_MODE="$mode" PROBE_SECONDS="$SECS" "$BIN" 2>&1)
    rc=$?
    line=$(printf '%s' "$out" | grep -o 'PROBE_RESULT.*')
    if [[ -z "$line" ]]; then
        # No result line: the process did not reach its own report.
        if [[ $rc -gt 128 ]]; then
            printf 'DIED on signal %d — this is #31 crashing' "$((rc - 128))"
        else
            printf 'no result line (exit %d)' "$rc"
        fi
        return 1
    fi
    printf 'follow_peak=%-4s unpin_peak=%-4s turns=%-4s %s' \
        "$(sed -n 's/.*follow_peak=\([0-9]*\).*/\1/p' <<<"$line")" \
        "$(sed -n 's/.*unpin_peak=\([0-9]*\).*/\1/p' <<<"$line")" \
        "$(sed -n 's/.*turns=\([0-9]*\).*/\1/p' <<<"$line")" \
        "$(grep -q 'latched=0 .*scroll=gesture' <<<"$line" && echo '(gesture did not latch)')"
    return 0
}

echo
echo "=== current shape — writes in a single layout pass, per config ==="
for cfg in "${CONFIGS[@]}"; do
    name="${cfg%%|*}"; extra="${cfg#*|}"
    for ((i = 1; i <= RUNS; i++)); do
        printf '  %-30s run%d : ' "$name" "$i"
        run_one fixed "$extra" || DIED=1
        echo
    done
done

if [[ $CONTROL -eq 1 ]]; then
    echo
    echo "=== control: pre-#32 shape (SHOULD loop or crash) ==="
    for cfg in "${CONFIGS[@]}"; do
        name="${cfg%%|*}"; extra="${cfg#*|}"
        printf '  %-30s      : ' "$name"
        # A death here is the harness working, not failing.
        run_one buggy "$extra" || CONTROL_SAW=1
        echo
    done
fi

echo
echo "Reference numbers, current shape, measured 2026-09-01 (#113):"
echo "  follow_peak 7, unpin_peak 5 in every config, 6s runs."
echo "  Pre-#32 control the same day: SIGTRAP, 66, 23, and one run at 8."
echo "  No threshold is set. Read the numbers; a run far above the reference"
echo "  is worth investigating, and one clean run proves nothing either way."

if [[ $DIED -ne 0 ]]; then
    echo
    echo "VERDICT: FAIL — a run of the CURRENT shape did not survive to report."
    echo "         That is #31's failure mode. See Sources/SpeechChatApp/ChatView.swift,"
    echo "         the FOLLOW and UNPIN rules."
    exit 1
fi
if [[ $CONTROL -eq 1 && $CONTROL_SAW -eq 0 ]]; then
    echo
    echo "NOTE: the control never crashed. Compare its counts against the current"
    echo "      shape's above — if they are not clearly higher, either you got"
    echo "      unlucky (it is stochastic — run it again), or the harness has"
    echo "      drifted from ChatView and is no longer testing the arrangement."
fi
echo
echo "done — counts above, no threshold applied."
exit 0

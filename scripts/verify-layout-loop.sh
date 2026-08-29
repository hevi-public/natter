#!/bin/bash
# Regression check for issue #31 — the runaway SwiftUI layout loop that crashed
# the app (EXC_BREAKPOINT / SIGTRAP) ~13 minutes into a conversation.
#
# Drives Sources/LayoutLoopProbe against a synthetic conversation and counts
# state writes per main-runloop iteration. Hundreds in a single pass means a
# rule is writing @State from inside NSHostingView.layout() again.
#
# Usage: verify-layout-loop.sh [runs-per-config]
#   e.g. verify-layout-loop.sh 3
#
#   --control   ALSO run the pre-#32 shape, to confirm the harness can still
#               see the bug it exists to catch. Do this after changing either
#               ChatView's transcript or the harness — a harness that has
#               quietly stopped reproducing passes everything forever.
#
# Exit status is the verdict: 0 = clean, 1 = runaway detected (or the harness
# could not run).
#
# ⚠️ OPENS WINDOWS. Each run puts a real window on screen for a few seconds;
# the bug does not occur without real AppKit layout, so this cannot be headless.
#
# ⚠️ "(BEHIND)" in the "no approvals" config is a harness artifact, not a
# regression. That configuration shows a resting follow lag of ~100pt in BOTH
# the current and pre-#32 shapes, so it belongs to the config rather than to
# any change. Only the runaway counts drive the verdict.
#
# ⚠️ STOCHASTIC. The unfixed shape has produced anywhere from 7 to 424 writes in
# one pass, and occasionally a clean run. That is why this runs each config
# several times, and why --control failing once is not conclusive.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

RUNS=2
CONTROL=0
for arg in "$@"; do
    case "$arg" in
        --control) CONTROL=1 ;;
        [0-9]*)    RUNS="$arg" ;;
        *) echo "unknown argument: $arg" >&2; exit 1 ;;
    esac
done

SECS=${PROBE_SECONDS:-14}

echo "building…"
if ! swift build --product LayoutLoopProbe 2>&1 | tail -3; then
    echo "FAIL: harness does not build — it mirrors ChatView, so this usually"
    echo "      means ChatView changed and the harness was not kept in step."
    exit 1
fi
BIN=$(swift build --product LayoutLoopProbe --show-bin-path)/LayoutLoopProbe

# Each config isolates a different way into the loop. All three must stay clean.
#   name | extra env
CONFIGS=(
    "follow, approval churn|"
    "follow, no approvals|PROBE_APPROVALS=0"
    "unpin path (guard forced)|PROBE_FORCE_USER=1"
)

crash_count() { ls "$HOME"/Library/Logs/DiagnosticReports/LayoutLoopProbe*.ips 2>/dev/null | wc -l | tr -d ' '; }
BEFORE=$(crash_count)
FAILED=0

run_one() {  # mode, env-string  -> prints verdict, returns probe exit status
    local mode="$1" extra="$2"
    local out
    out=$(env $extra PROBE_MODE="$mode" PROBE_SECONDS="$SECS" "$BIN" 2>&1)
    local rc=$?
    printf '%s' "$out" | grep -E 'MAX (follow|unpin)|RUNAWAY|SUSPICIOUS|clean|BEHIND' \
        | tr '\n' ' ' | sed 's/  */ /g'
    return $rc
}

echo
echo "=== current shape (must be clean) ==="
for cfg in "${CONFIGS[@]}"; do
    name="${cfg%%|*}"; extra="${cfg#*|}"
    for ((i = 1; i <= RUNS; i++)); do
        printf '  %-28s run%d : ' "$name" "$i"
        run_one fixed "$extra"; rc=$?
        if [[ $rc -ne 0 ]]; then
            echo " ← FAIL (exit $rc)"
            FAILED=1
        else
            echo
        fi
    done
done

if [[ $CONTROL -eq 1 ]]; then
    echo
    echo "=== control: pre-#32 shape (SHOULD loop or crash) ==="
    DETECTED=0
    for cfg in "${CONFIGS[@]}"; do
        name="${cfg%%|*}"; extra="${cfg#*|}"
        printf '  %-28s      : ' "$name"
        run_one buggy "$extra"; rc=$?
        # Non-zero means the probe reported a runaway; a signal death (>128)
        # means AppKit's guard trapped, which is the crash itself.
        if [[ $rc -ne 0 ]]; then DETECTED=1; echo " ← detected (exit $rc)"; else echo; fi
    done
    if [[ $DETECTED -eq 0 ]]; then
        echo
        echo "WARNING: the control never reproduced. Either you got unlucky (it is"
        echo "         stochastic — try again), or the harness has drifted from"
        echo "         ChatView and is no longer testing the real arrangement."
    fi
fi

AFTER=$(crash_count)
NEW_CRASHES=$((AFTER - BEFORE))

echo
if [[ $FAILED -ne 0 ]]; then
    echo "VERDICT: FAIL — a rule is writing state from inside the layout pass again."
    echo "         See Sources/SpeechChatApp/ChatView.swift, the FOLLOW and UNPIN"
    echo "         rules, and issue #31."
    exit 1
fi
if [[ $CONTROL -eq 0 && $NEW_CRASHES -gt 0 ]]; then
    echo "VERDICT: FAIL — $NEW_CRASHES new crash report(s) from the harness."
    exit 1
fi
echo "VERDICT: clean — no runaway re-entry in any configuration."
exit 0

#!/bin/bash
# `swift test`, failing unless every test target's process finished its run.
#
# Why: SwiftPM runs each test target as its own process and treats exit
# status 0 as success, whether or not swift-testing ever printed its
# summary. A test process that ends with exit(0) mid-run is therefore
# reported as passing. Measured 2026-10-03 with a scratch package (Swift 6.4,
# swiftlang-6.4.0.34.1; Xcode 27.0 27A266a; Testing library 2084; macOS
# 27.0.1): SIGKILL, SIGPIPE, SIGTERM, abort() and exit(1) mid-run each made
# `swift test` exit 1, but exit(0) made it exit 0 with no failure printed.
# The incident: WebKit's DOM-paste menu ended the NatterCanvasTests process
# that way in most runs under load, and `swift test` still exited 0
# (Sources/NatterCanvas/README.md, "Open hazards"; natter#222).
#
# So this runs `swift test` and also counts swift-testing's
# `Test run with N tests in M suites passed` line: one per test target in
# Package.swift, or it fails.
#
# Full runs only. A `--filter`/`--skip` run prints no summary for a target
# whose tests are all filtered out, so the count cannot be checked; use
# plain `swift test` for those and read the summary yourself.
#
# Usage: scripts/swift-test-checked.sh [other swift test arguments]
# Exit:  0 = `swift test` exited 0 and every target printed a passing
#        summary; 1 otherwise (the reason is printed last).

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

for arg in "$@"; do
    case "$arg" in
        --filter|--filter=*|--skip|--skip=*)
            echo "swift-test-checked: $arg breaks the per-target summary count; run plain swift test" >&2
            exit 1 ;;
    esac
done

expected=$(swift package describe --type json 2>/dev/null \
    | python3 -c 'import json,sys; print(sum(t["type"] == "test" for t in json.load(sys.stdin)["targets"]))') \
    || { echo "swift-test-checked: could not count the package's test targets" >&2; exit 1; }

log=$(mktemp -t swift-test-checked)
trap 'rm -f "$log"' EXIT
swift test "$@" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}
passed=$(grep -aEc 'Test run with [0-9]+ tests? in [0-9]+ suites? passed after' "$log")

echo
if [ "$status" -ne 0 ]; then
    echo "swift-test-checked: FAIL: swift test exited $status ($passed of $expected targets printed a passing summary)"
    exit 1
fi
if [ "$passed" -ne "$expected" ]; then
    echo "swift-test-checked: FAIL: swift test exited 0, but only $passed of $expected test targets printed a passing" \
        "summary; a test process ended mid-run without reporting it"
    exit 1
fi
echo "swift-test-checked: OK: $passed of $expected test targets ran to a passing summary"

#!/bin/bash
# Display-canvas containment probe (ADR 0019 item 9, natter#206 phase A).
#
# Runs `natter canvas-check`, the containment checks that cannot live in
# `swift test` as cleanly as the rest (ADR 0019 "Where the tests live"):
#
#   listener — the canvas page makes ONE plain `fetch` and ONE plain `<img>`
#              request to a 127.0.0.1 listener the check opens itself. Both
#              must be blocked: the listener records zero connections from
#              the page. A native connect from natter is made first, so
#              "zero" is only reported once the listener is shown to be
#              reachable. Nothing else is attempted: every other request
#              kind, WebRTC and workers are natter#220's, which gates
#              `show_html` and waits on an owner decision.
#   media    — natter#220: `<audio src>` and `<video src>` aimed at a 127.0.0.1
#              listener, as markup and as page script with `.load()` and
#              `.play()`, in the shipped panel inside a REAL borderless window
#              (320x240, bottom-right corner, `.accessory` app: no Dock icon).
#              The listener must record zero connections from the page. The
#              `swift test` corpus cannot decide this: media elements issue no
#              request at all in a window-less panel, contained or not, and an
#              NSWindow inside `swift test` killed the test process. So the
#              check also needs controls: the same elements given a
#              `natter-canvas:` kit URL must fire `loadstart`, and an
#              uncontained plain WKWebView in the same window must reach the
#              listener. If either does not, the result is UNPROVEN and the
#              run exits 1; a zero is never reported as a pass without them.
#              A small window stays on screen for the length of the check, ~9 s (measured 2026-10-09). `media
#              --offscreen` (passed through: `verify-canvas.sh media
#              --offscreen`) puts the window outside every display instead.
#   runaway  — a `while(true){}` page is caught by the panel's heartbeat,
#              its WebContent process is killed with the private
#              `_killWebContentProcessAndResetState` (SIGKILL of the pid as
#              fallback), and the reloaded page answers again on a new pid.
#
# The swift-testing suites cover the same runaway case (CanvasRunawayTests)
# and everything else in ADR 0019 item 2 that runs headless.
#
# No window except `media`'s, no microphone, no network beyond 127.0.0.1.
# Measured on a Mac with Xcode 27.0 only; the Neo (no Xcode) is not measured.
#
# Usage: scripts/verify-canvas.sh [listener|runaway|media|all] [--offscreen]
# Exit:  0 = every check passed; 1 = a check failed, the build failed, or the
#        run hung past its bound.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

WHICH=${1:-all}
case "$WHICH" in
    listener|runaway|media|all) ;;
    *) echo "unknown check: $WHICH (listener|runaway|media|all)" >&2; exit 1 ;;
esac

echo "building natter…"
if ! swift build --product natter 2>&1 | tail -1; then
    echo "FAIL: natter does not build"
    exit 1
fi
BIN=$(swift build --product natter --show-bin-path)/natter

# No coreutils `timeout` on a stock Mac: perl's alarm bounds the run, so a
# hang is a failure rather than a stuck probe. 120 s is far above the ~3 s a
# passing run takes (measured 2026-10-03); `media` adds about 9 s (measured
# 2026-10-09), still far below the bound.
perl -e 'alarm 120; exec @ARGV' "$BIN" canvas-check "$WHICH" "${@:2}"
STATUS=$?

echo
if [[ $STATUS -eq 0 ]]; then
    echo "verify-canvas: PASS"
    exit 0
fi
if [[ $STATUS -eq 142 ]]; then
    echo "verify-canvas: FAIL — natter canvas-check hung for 120 s (killed by SIGALRM)"
else
    echo "verify-canvas: FAIL — natter canvas-check exited $STATUS"
fi
exit 1

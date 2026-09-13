#!/bin/bash
# Regenerates docs/generated/ (verification design §5, plan §3 PR 8.4).
#
# Currently one view: docs/generated/modules.mmd, the Mermaid module graph
# `scripts/gen-module-graph.py` derives from `swift package dump-package` +
# architecture/modules.json. The second view the design names, a
# what-the-probes-exercise coverage map (`gen-coverage-map.py`), is
# deliberately DEFERRED — it needs `natter trace kinds` to enumerate a
# meaningful column set, and today only two kinds exist
# (`EventKind.allKindNames`); it is worth building once more log families
# are typed (plan §3, one family per PR) and the columns say something.
#
# Usage:
#   scripts/gen-views.sh            regenerate docs/generated/ in place
#   scripts/gen-views.sh --check    regenerate into a temp dir and diff
#                                   against docs/generated/; exit 1 on any
#                                   difference (dev loop, before committing;
#                                   CI's architecture job)
# Exit: 0 = up to date (or successfully regenerated); 1 = stale (--check only).

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT" || exit 1

generate_into() {
  local dir="$1"
  mkdir -p "$dir"
  swift package dump-package | python3 scripts/gen-module-graph.py architecture/modules.json > "$dir/modules.mmd"
}

if [ "${1:-}" = "--check" ]; then
  TMP=$(mktemp -d -t natter-gen-views)
  trap 'rm -rf "$TMP"' EXIT
  generate_into "$TMP" || { echo "FAIL: generation failed"; exit 1; }
  if [ ! -d docs/generated ] || ! diff -r docs/generated "$TMP" > /tmp/gen-views-diff.$$ 2>&1; then
    echo "STALE: docs/generated/ does not match what scripts/gen-views.sh produces:"
    cat /tmp/gen-views-diff.$$ 2>/dev/null
    rm -f /tmp/gen-views-diff.$$
    echo "regenerate with: scripts/gen-views.sh"
    exit 1
  fi
  rm -f /tmp/gen-views-diff.$$
  echo "generated views OK: docs/generated/ matches"
  exit 0
fi

generate_into docs/generated
echo "wrote docs/generated/modules.mmd"

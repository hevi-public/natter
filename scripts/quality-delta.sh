#!/bin/bash
# The quality-delta report (ADR 0007, verification design §3.3): per-function
# NLOC/CCN before→after for the Swift and Python files a change touched, file
# lengths, diff size, and the whole-tree ratchet counts. Facts, never a
# verdict: always exits 0 unless it cannot run at all.
#
# Usage: scripts/quality-delta.sh [--json] [base] [head]
#        base defaults to origin/main, head to HEAD; base is replaced by its
#        merge base with head, so only the branch's own changes are measured.
# Needs lizard (pip install lizard; the quality workflow pins 1.24.0).
# The logic is in scripts/lib/quality_delta.py.

set -euo pipefail
exec python3 "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/quality_delta.py" "$@"

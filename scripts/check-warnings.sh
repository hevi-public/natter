#!/bin/bash
# Fail when a change adds a compiler warning that its base does not have.
#
# Usage: scripts/check-warnings.sh [--base-log FILE] [--save-logs DIR] <base> [head]
#
#   base, head     revisions git resolves; head defaults to HEAD. Both are COMMITS:
#                  each is exported with `git archive` into a temporary directory and
#                  built there, so the caller's tree, .build and worktree list are
#                  never touched, and uncommitted or untracked changes are not built (a
#                  note says so when head is HEAD and the tree has any — commit them
#                  first, a WIP commit will do). Base is replaced by its MERGE BASE
#                  with head, as quality-delta.sh does (a note says so), so that only
#                  the branch's own changes are measured: a main that has moved on has
#                  fixed or added warnings of its own, and neither is this change's.
#   --base-log F   compare against a log an earlier run saved, instead of building base
#   --save-logs D  keep base.log and head.log in D, for --base-log next time
#
# Exit:  0 = head has no warning that base lacks (warnings that went away are listed)
#        1 = head has a warning that base lacks (listed, with where to find it)
#        2 = this script could not run: bad arguments, a revision that does not
#            resolve, base and head with no common ancestor or no commit between
#            them, a missing tool, a saved log that is not a log of base, or a build
#            that failed — there is no comparison, so there is no verdict
#        (the repo-wide contract — docs/DEV-LOOP.md, scripts/update-app.sh)
#
# WHY THIS EXISTS (natter#268, 2026-10-11). NatterStyle builds with
# .treatAllWarnings(as: .error), and an actor-isolation diagnostic still came out of
# it as a WARNING: `ConceptIcon.init`, main-actor isolated because a View is, called
# from the `icon:` closure of a `Label`. `swift build` exited 0, and only diffing the
# warning lines against a clean build of the base found it. A green build is therefore
# not "no new warnings", and every agent had been making that diff by hand. Which
# diagnostics the setting leaves as warnings, and how that was established, is in
# CONVENTIONS.md §4. This script is the diff.
#
# WHAT IT DOES. Builds base and head, each CLEAN (`swift build --build-tests`, debug,
# in a fresh --scratch-path: an incremental build prints no warning for a file it did
# not recompile — an unchanged rebuild printed none of the warning its first build
# had, measured 2026-10-11 — so only a clean one has the whole set), collects the
# warnings of each, and fails on any in head that base does not have. Tests are built
# because most of the warnings today are in Tests/. The logic that reads the logs is
# scripts/lib/warning_diff.py, and scripts/test-check-warnings.py asserts it against
# lines from a real log.
#
# WHEN TWO WARNINGS ARE THE SAME. Each is reduced to (file, diagnostic text, group),
# and head's warning is new when base has no warning with that key.
#   - The file is relative to the checkout. The absolute path is removed, because base
#     and head are built in different directories, and so is the package name SwiftPM
#     quotes in some warnings, which is the checkout's directory name.
#   - Line and column are NOT part of the key, so an unrelated edit that moves a
#     warning is not a new warning. They are printed for the new ones, to find them.
#   - The group is the `[#Name]` the compiler appends. Some warnings have none.
#   - Colour escapes and hyperlinks are removed. A diagnostic prints its message again
#     under the source excerpt, in notes and in a footer; only the headline counts.
#   - A warning inside a macro expansion (every `#require`) names no file on its
#     headline, so it is filed under the file on the note after it.
#   - SwiftPM's "found N file(s) which are unhandled" is one warning per file listed
#     under it, with N left out: a README added to a target and not excluded in
#     Package.swift is exactly one new warning.
#
# WHAT IT CAN MISS. Read this before trusting an OK.
#   - Two identical warnings in one file are one key. Un-isolating ConceptIcon.init
#     warns at both of its call sites in NatterStyleModifier.swift (lines 79 and 87,
#     measured 2026-10-11) and is reported once; a third one added to a file that
#     already has two is not reported at all.
#     Counting lines instead is no answer: NatterApp's warnings are each printed
#     twice in one clean build (measured 2026-10-11), so a count would call a
#     rebuild a regression.
#   - A warning that moves is the same warning. Fixing one and adding another with
#     the same text in the same file is a wash.
#   - A warning whose text changes (it names a symbol that was renamed) is one gone
#     and one new.
#   - It sees what a DEBUG `swift build --build-tests` prints with this machine's
#     compiler: not an optimiser diagnostic that only a release build makes, not
#     another platform's, and not a warning that a changed build setting adds
#     elsewhere. A headline of a shape the reader has no rule for is kept whole
#     instead of dropped, which makes a comparison noisy, not blind.
#   - It accepts the warnings base already has. A tree with warnings is not a tree
#     without them; this only says a change did not add to them.
#
# COST. Two clean builds. Measured 2026-10-11 on an 8-core Mac (Swift 6.4, Xcode 27.0,
# macOS 27.0.1) with other agents' builds holding the load average at 28 to 160: a whole
# run, 72a1d02 against 32901b8, took 397 s (157 s and 234 s for the two builds), and a
# lone clean `swift build --build-tests` of 32901b8 took 142 s (1,527 build steps). Less
# on a quiet machine. Base is the merge base, which moves only when the branch is rebased
# or merged with main, so its half is reusable across the runs of one branch:
#
#     scripts/check-warnings.sh --save-logs /tmp/cw origin/main
#     scripts/check-warnings.sh --base-log /tmp/cw/base.log origin/main
#
# A saved log starts with a header naming its commit, the compiler and the directories
# it was built in. It is REFUSED (exit 2) for any other commit or compiler, and a log
# without the header is refused: a stale base log hides warnings, so it would be a
# false pass. Reusing one is safe only because of that.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PY="$ROOT/scripts/lib/warning_diff.py"

# ---------------------------------------------------------------- arguments

fail() { echo "check-warnings: $*" >&2; exit 2; }

# The header comment is the documentation, so --help prints it. It stops at the first
# line that is not a comment, rather than at a line number that rots as it grows.
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"; }

BASE_LOG=""
SAVE_DIR=""
BASE_REV=""
HEAD_REV=""

while [ $# -gt 0 ]; do
    case "$1" in
        --base-log)  [ $# -ge 2 ] || fail "--base-log needs a file"
                     BASE_LOG=$2; shift ;;
        --save-logs) [ $# -ge 2 ] || fail "--save-logs needs a directory"
                     SAVE_DIR=$2; shift ;;
        -h|--help)   usage; exit 0 ;;
        -*)          echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
        *)           if [ -z "$BASE_REV" ]; then BASE_REV=$1
                     elif [ -z "$HEAD_REV" ]; then HEAD_REV=$1
                     else fail "too many arguments (a base and optionally a head): $1"
                     fi ;;
    esac
    shift
done

[ -n "$BASE_REV" ] || fail "needs a base revision (try --help)"
HEAD_REV=${HEAD_REV:-HEAD}

# ---------------------------------------------------------------- preflight
# Everything that can stop the run is checked before the first build, which is the
# part that costs minutes.

for tool in git swift python3 tar; do
    command -v "$tool" >/dev/null 2>&1 || fail "$tool is not on PATH"
done
[ -r "$PY" ] || fail "$PY is missing"

short() { git -C "$ROOT" rev-parse --short "$1"; }

BASE_SHA=$(git -C "$ROOT" rev-parse --verify --quiet "${BASE_REV}^{commit}") \
    || fail "base '$BASE_REV' does not resolve to a commit"
HEAD_SHA=$(git -C "$ROOT" rev-parse --verify --quiet "${HEAD_REV}^{commit}") \
    || fail "head '$HEAD_REV' does not resolve to a commit"

# Only the branch's own changes count, the way scripts/quality-delta.sh measures them.
# A main that has moved on since the branch was cut has fixed or added warnings of its
# own; compared with the main tip, a warning it fixed would be reported as head's new
# one. Everything below, the saved-log check included, uses the merge base.
MERGE_BASE=$(git -C "$ROOT" merge-base "$BASE_SHA" "$HEAD_SHA" 2>/dev/null) \
    || fail "base '$BASE_REV' and head '$HEAD_REV' have no common ancestor, so there is no base to compare with"
if [ "$MERGE_BASE" != "$BASE_SHA" ]; then
    echo "check-warnings: NOTE: base $BASE_REV is not an ancestor of head, so base is the merge base" \
         "$(short "$MERGE_BASE"): only the branch's own changes are compared."
    BASE_SHA=$MERGE_BASE
fi

# The compiler and the target: two compilers disagree about warnings, so a base log
# from another one is not a base for this head.
SWIFT_ID=$(swift --version 2>&1 | tr '\n' ' ' | sed 's/ *$//')
[ -n "$SWIFT_ID" ] || fail "swift --version printed nothing"

if [ -n "$BASE_LOG" ]; then
    [ -r "$BASE_LOG" ] || fail "--base-log: cannot read $BASE_LOG"
    python3 "$PY" verify "$BASE_LOG" --commit "$BASE_SHA" --swift "$SWIFT_ID" || exit 2
fi
if [ -n "$SAVE_DIR" ]; then
    mkdir -p "$SAVE_DIR" || fail "--save-logs: cannot make $SAVE_DIR"
fi

# Untracked files count: a new source file that was never `git add`ed is missing from
# the exported head just as an unsaved edit is, and is the likelier of the two.
if [ "$HEAD_SHA" = "$(git -C "$ROOT" rev-parse HEAD 2>/dev/null)" ] \
   && [ -n "$(git -C "$ROOT" status --porcelain 2>/dev/null)" ]; then
    echo "check-warnings: NOTE: head is HEAD ($(short "$HEAD_SHA")) and the working tree has uncommitted or" \
         "untracked changes. They are NOT built; commit them first (a WIP commit will do)."
fi

# Two builds of one commit would end in "no new warnings" for a head that was never
# built: the usual cause is uncommitted work on a branch that is still at main's tip,
# and the note above is why.
[ "$BASE_SHA" != "$HEAD_SHA" ] \
    || fail "head $(short "$HEAD_SHA") adds no commit to base (the same commit, or already in it), so there is nothing to compare"

# ------------------------------------------------------------------- builds

# The exported copies and their build directories live here and nowhere else. A run
# that is killed leaves it behind in $TMPDIR; nothing is registered with git.
TMP=$(mktemp -d -t natter-check-warnings) || fail "cannot make a temporary directory"
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
trap 'exit 2' INT TERM HUP

# build_side <label> <sha> <log>: export the commit, build it cleanly, write the log
# (header first, then swift build's own output). A build that fails ends the run,
# because the warning set of a build that stopped partway is not the set.
build_side() {
    local label=$1 sha=$2 out=$3 tree scratch raw status started
    tree="$TMP/$label/natter"
    scratch="$TMP/$label-scratch"
    raw="$TMP/$label.raw"
    mkdir -p "$tree" "$scratch" || fail "cannot make $tree"
    git -C "$ROOT" archive "$sha" | tar -x -C "$tree" || fail "cannot export $sha"

    echo "check-warnings: $label $(short "$sha"): clean build of an exported copy..."
    started=$(date +%s)
    # cd, not --package-path: the natter target's linker flags name Resources/Info.plist
    # relative to the working directory. --no-color-diagnostics because a redirected
    # SwiftPM 6.4 build prints colour and hyperlinks anyway (the reader strips them too,
    # for a log somebody saved from a terminal).
    ( cd "$tree" && swift build --build-tests --scratch-path "$scratch" --no-color-diagnostics ) > "$raw" 2>&1
    status=$?
    echo "check-warnings: $label built in $(( $(date +%s) - started )) s (swift build exited $status)"
    if [ "$status" -ne 0 ]; then
        echo "check-warnings: the $label build failed, so there is no warning set to compare. Errors:" >&2
        grep -a -E ': error: |^error: ' "$raw" | head -n 20 >&2
        echo "check-warnings: last lines of its output:" >&2
        tail -n 15 "$raw" >&2
        fail "the $label build failed ($(short "$sha"))"
    fi
    { python3 "$PY" header --commit "$sha" --swift "$SWIFT_ID" --root "$tree" --scratch "$scratch" \
        && cat "$raw"; } > "$out" || fail "cannot write the $label log"
    rm -rf "$scratch" "$tree" "$raw"
}

echo "check-warnings: base $(short "$BASE_SHA"), head $(short "$HEAD_SHA")"
echo "check-warnings: $SWIFT_ID"

if [ -n "$BASE_LOG" ]; then
    BASE_OUT=$BASE_LOG
    echo "check-warnings: base $(short "$BASE_SHA"): not built, reusing $BASE_LOG (its header names this commit and this compiler)"
else
    BASE_OUT="$TMP/base.log"
    build_side base "$BASE_SHA" "$BASE_OUT"
fi
HEAD_OUT="$TMP/head.log"
build_side head "$HEAD_SHA" "$HEAD_OUT"

if [ -n "$SAVE_DIR" ]; then
    # -ef: --base-log may already be $SAVE_DIR/base.log, and cp refuses to copy a
    # file onto itself.
    { [ "$BASE_OUT" -ef "$SAVE_DIR/base.log" ] || cp "$BASE_OUT" "$SAVE_DIR/base.log"; } \
        && cp "$HEAD_OUT" "$SAVE_DIR/head.log" || fail "--save-logs: cannot write to $SAVE_DIR"
    echo "check-warnings: logs saved: $SAVE_DIR/base.log, $SAVE_DIR/head.log"
fi

echo
python3 "$PY" compare "$BASE_OUT" "$HEAD_OUT"
exit $?

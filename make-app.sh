#!/bin/zsh
# Assembles Natter.app from the SwiftPM build — no Xcode project, no
# developer licence. See docs/BUNDLING.md for signing/TCC/MDM notes.
#
# PR 8.2 renamed the product: the bundle, its binary and its keychain identity
# are all "Natter" now, and the bundle id is local.natter.app. A bundle id is a
# TCC identity, so the microphone and Files & Folders prompts come back once on
# the first launch of the renamed app — see docs/BUNDLING.md.
#
# Usage:
#   ./make-app.sh                 # debug build: stage, sign, quit, swap
#   ./make-app.sh -c release      # release build, same four steps
#   ./make-app.sh --stage [-c X]  # build, stamp and sign into dist/.next/ only
#                                 #   — touches nothing under dist/Natter.app
#                                 #   and quits nothing
#   ./make-app.sh --install       # quit any running instance and swap the
#                                 #   staged bundle into place
# Exit: 0 = done; 1 = a step failed; 2 = bad arguments, or --install with
#       nothing staged.
#
# STAGE, SIGN, QUIT, SWAP — and why that is not the order this script had
# (issue #127, 2026-09-18):
#
#   Until now the first thing it did after `swift build` was `rm -rf
#   dist/Natter.app`. It then assembled into the hole that left, signed, and
#   only afterwards quit whatever was running. Two things were wrong with
#   that, and neither could be fixed from outside this file:
#
#   - A codesign failure left NO app at all. The bundle being dogfooded was
#     already deleted by the time the signature was attempted, so a red
#     codesign — or a Ctrl-C, or a full disk — cost the working app that was
#     there a minute ago. Issue #127 requirement 3 forbids precisely that:
#     "a red build must leave the working app exactly where it was". The
#     worst outcome here is being left with nothing while wanting to test
#     something.
#   - The graceful quit landed on an already-deleted bundle. `osascript …
#     quit` is the Cmd+Q path, and Cmd+Q on an app whose bundle has been
#     removed underneath it is not a path anyone has ever tested.
#
# So the build now assembles into dist/.next/Natter.app and signs THERE.
# Nothing touches the installed bundle until a verified, signed replacement
# exists on disk: quit first, then `rm -rf` + `mv`, with INT and TERM ignored
# across those two commands so a Ctrl-C cannot land between them and leave
# neither bundle.
#
#   `.next` is a dot-directory so Spotlight and LaunchServices never offer the
#   staged copy, and it still ends in `.app` so codesign treats it as a bundle
#   rather than as a folder. Never launch the staged copy: the venv/Resources
#   walk-up below expects dist/Natter.app's depth, not dist/.next/Natter.app's.
#   The bundle being replaced is NOT kept as `.prev` — rollback is out of scope
#   (#127 says so), and a second Natter.app on disk is how Spotlight ends up
#   launching the wrong one.
#
# The phases are separable because scripts/update-app.sh has to put a question
# to the owner in between — "this quits your live session, ok?" — and that
# question is only worth asking once there is something to install. The split
# is a flag, not a library: make-app.sh is zsh and scripts/*.sh are bash, and
# sourcing across the two is a trap not worth setting. This script still does
# NOT relaunch, so hand-run and dev-loop semantics are unchanged.
#
# BUILD STAMP (#127 §1). Immediately before signing, the COPIED Info.plist
# gets NatterBuildCommit, NatterBuildDirty, NatterBuildBranch,
# NatterBuildConfig and NatterBuildDate. Resources/AppBundle-Info.plist stays
# static in git; only the copy inside the bundle is stamped. The write has to
# precede codesign because the seal covers Info.plist — which is also why the
# stamp survives the `mv` below: a signature is content-based, not
# path-based. Read it back with no build and no jq:
#
#   /usr/libexec/PlistBuddy -c 'Print :NatterBuildCommit' dist/Natter.app/Contents/Info.plist
#
# A stamp in the bundle cannot lie after someone runs this script by hand,
# which is the argument against recording the install in Application Support
# instead. TCC grants key on bundle id plus signing certificate, not on plist
# contents, so a per-build plist change costs no microphone prompt
# (docs/BUNDLING.md). CFBundleVersion and CFBundleShortVersionString are
# deliberately left alone: nothing reads them.
#
# The bundle belongs inside the project (dist/): the app resolves the
# Python venv (.venv/) and Resources/ by walking up from its own binary
# path, and dist/Natter.app/Contents/MacOS is exactly within reach of
# that walk. Building in a worktree is fine: .venv is gitignored and so
# missing there, but the venv lookup follows the worktree's .git file back
# to the main clone's .venv.
#
# There is deliberately NO venv setup here. A bundle handed to someone else
# never sees this script, so the app provisions its own venv at runtime
# (VenvSetup) into Application Support — that path is what a copy outside
# the checkout uses too. See docs/BUNDLING.md.
set -e
SELF=${0:A}           # absolute, captured before the cd below moves the ground
cd "$(dirname "$0")"

CONFIG=debug
PHASE=both            # both | stage | install
while [[ $# -gt 0 ]]; do
  case "$1" in
    -c)        CONFIG=${2:-}; [[ -n "$CONFIG" ]] || { echo "-c needs a configuration (debug or release)" >&2; exit 2; }; shift ;;
    --stage)   PHASE=stage ;;
    --install) PHASE=install ;;
    -h|--help) sed -n '2,88p' "$SELF" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)         echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
  esac
  shift
done

APP=dist/Natter.app
STAGE=dist/.next/Natter.app

# ------------------------------------------------------------------ stage
if [[ "$PHASE" != "install" ]]; then
  swift build -c "$CONFIG"

  rm -rf dist/.next
  mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"

  # The TARGET is NatterApp and the bundle's executable is Natter: there is
  # deliberately no SwiftPM product called `Natter`, because `.build/<config>/Natter`
  # and `.build/<config>/natter` (the CLI) are the same file on a case-insensitive
  # APFS volume — see the comment in Package.swift. The capitalised name exists
  # only here, inside the bundle.
  cp ".build/$CONFIG/NatterApp" "$STAGE/Contents/MacOS/Natter"
  # The display-channel helper (ADR 0018, natter#202): a plain executable,
  # not a nested bundle, sitting beside the main binary in Contents/MacOS/ —
  # exactly where `AppModel.defaultDisplayOptions()` looks for it
  # (`Bundle.main.executableURL`'s sibling). `claude` launches it directly
  # over `--mcp-config`, never through the app, so it needs no Info.plist of
  # its own and asks for no TCC permission — it only speaks a Unix socket
  # `AppModel` already set up. Optional: an app built before this binary
  # existed, or a `-c release` build that skipped it, still runs — the
  # display channel is disabled for that session (`AppModel
  # .defaultDisplayOptions()` returns nil when the file is missing or not
  # executable), never a launch failure.
  if [[ -f ".build/$CONFIG/natter-display-mcp" ]]; then
    cp ".build/$CONFIG/natter-display-mcp" "$STAGE/Contents/MacOS/natter-display-mcp"
  fi
  cp Resources/AppBundle-Info.plist "$STAGE/Contents/Info.plist"
  # The TTS worker rides inside the bundle; the walk-up locator's "Contents"
  # candidate plus the relative path "Resources/tts_worker.py" resolves to
  # exactly Contents/Resources/tts_worker.py.
  cp Resources/tts_worker.py "$STAGE/Contents/Resources/tts_worker.py"
  # The display canvas's kit (ADR 0019 item 4, natter#206 phase A): templates
  # and vendored libraries, served only through the `natter-canvas:` scheme
  # handler. Copied from the source tree rather than from SwiftPM's
  # `natter_NatterCanvas.bundle`, whose generated `Bundle.module` looks for it
  # at the .app root, where a nested bundle breaks the signature.
  # `DisplayKit.bundled()` (Sources/NatterCanvas/DisplayKit.swift) checks
  # Contents/Resources/DisplayKit first for exactly this reason. Before the
  # stamp and codesign below, so the seal covers the kit.
  cp -R Sources/NatterCanvas/Resources/DisplayKit "$STAGE/Contents/Resources/DisplayKit"

  # Build stamp — see the header. Must be BEFORE codesign: the seal covers
  # Info.plist. Outside a checkout (a tarball, a copy on someone else's Mac)
  # every git call fails and the stamp honestly says "unknown" rather than
  # silently recording the last machine that had a repository.
  PLIST="$STAGE/Contents/Info.plist"
  COMMIT=$(git rev-parse HEAD 2>/dev/null || echo unknown)
  BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)
  DIRTY=false
  if [[ -n "$(git status --porcelain --untracked-files=no 2>/dev/null)" ]]; then DIRTY=true; fi
  plutil -replace NatterBuildCommit -string "$COMMIT" "$PLIST"
  plutil -replace NatterBuildDirty  -bool   "$DIRTY"  "$PLIST"
  plutil -replace NatterBuildBranch -string "$BRANCH" "$PLIST"
  plutil -replace NatterBuildConfig -string "$CONFIG" "$PLIST"
  plutil -replace NatterBuildDate   -string "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$PLIST"

  # Signing: a stable identity keeps TCC (mic) grants across rebuilds.
  # Create one (free, no Apple account) in Keychain Access: Certificate
  # Assistant > Create a Certificate > name "Natter Dev", type
  # "Code Signing" — then it is picked up here automatically.
  # Fallback: ad-hoc ("-") — works, but macOS may re-ask for the mic
  # after rebuilds because the signature changes every time.
  # NATTER_SIGN_ID since PR 8.2; SPEECHCHAT_SIGN_ID honoured for one release, the
  # same compatibility window NatterSupport.ProcessEnvironment.renamed gives every
  # other variable (ADR 0004).
  SIGN_ID="${NATTER_SIGN_ID:-${SPEECHCHAT_SIGN_ID:-}}"
  # Detect by CERTIFICATE, not by `find-identity -p codesigning`. That filter
  # additionally requires trust-policy evaluation, which a self-signed root fails
  # — so a correctly created "Natter Dev" certificate that codesign accepts
  # happily was silently skipped, and the build fell back to ad-hoc. Ad-hoc
  # signatures change on every rebuild, which throws away the microphone and
  # Files & Folders TCC grants each time, so that fallback is expensive and must
  # never happen by accident.
  if [[ -z "$SIGN_ID" ]] && security find-certificate -c "Natter Dev" >/dev/null 2>&1; then
    SIGN_ID="Natter Dev"
  fi
  # Fall back to the pre-8.2 certificate name. Not for convenience: an ad-hoc
  # signature changes on every rebuild and throws the microphone and Files &
  # Folders grants away each time, and on the owner's machine "SpeechChat Dev" is
  # the identity those grants were made against. Signing the renamed bundle with
  # it keeps the grants that survive the rename — the bundle id changes, so the
  # prompts come back once regardless, but they come back ONCE rather than on
  # every build. Remove this branch once a "Natter Dev" certificate exists.
  if [[ -z "$SIGN_ID" ]] && security find-certificate -c "SpeechChat Dev" >/dev/null 2>&1; then
    SIGN_ID="SpeechChat Dev"
    echo "note: signing with the pre-rename \"SpeechChat Dev\" certificate."
    echo "      Create \"Natter Dev\" in Keychain Access to retire it (docs/BUNDLING.md)."
  fi
  if [[ -z "$SIGN_ID" ]]; then SIGN_ID="-"; fi

  # The helper needs ITS OWN code signature before the bundle-wide sign
  # below: codesign, signing a bundle WITHOUT --deep, only seals a loose
  # executable sitting in Contents/MacOS/ by hash as an ordinary resource
  # (CodeResources) — it does not give it its own LC_CODE_SIGNATURE the way
  # a nested framework or XPC service gets. A subprocess `claude` spawns
  # directly (not through the app) needs a real signature of its own, same
  # identity as the bundle, so it is signed here, explicitly, first.
  if [[ -f "$STAGE/Contents/MacOS/natter-display-mcp" ]]; then
    codesign --force --sign "$SIGN_ID" "$STAGE/Contents/MacOS/natter-display-mcp"
  fi

  # No --options runtime: hardened runtime without entitlements would block
  # the microphone. Plain signing is correct for a local dev app.
  if ! codesign --force --sign "$SIGN_ID" "$STAGE" 2>/tmp/natter-codesign.err; then
    cat /tmp/natter-codesign.err >&2
    if [[ "$SIGN_ID" != "-" ]]; then
      echo "warning: signing as \"$SIGN_ID\" failed — falling back to ad-hoc." >&2
      echo "         TCC grants (mic, Files & Folders) will reset on every rebuild." >&2
      SIGN_ID="-"
      # Re-sign the helper too: it was already signed with the identity
      # that just failed on the bundle, and a nested executable's identity
      # mismatching its bundle's is exactly the kind of thing
      # `codesign --verify --deep` below would flag.
      if [[ -f "$STAGE/Contents/MacOS/natter-display-mcp" ]]; then
        codesign --force --sign "$SIGN_ID" "$STAGE/Contents/MacOS/natter-display-mcp"
      fi
      codesign --force --sign "$SIGN_ID" "$STAGE"
    else
      exit 1
    fi
  fi
  codesign --verify --deep "$STAGE"
  # Say what actually signed it: an ad-hoc fallback is easy to miss in scrollback
  # and only shows up later as a surprise permission prompt.
  ACTUAL=$(codesign -dv "$STAGE" 2>&1 | grep -c 'Signature=adhoc' || true)
  if [[ "$SIGN_ID" != "-" && "$ACTUAL" != "0" ]]; then
    echo "warning: expected \"$SIGN_ID\" but the bundle is ad-hoc signed." >&2
  fi

  echo "staged $STAGE (commit=${COMMIT:0:7}, config=$CONFIG, sign=$SIGN_ID)"
  if [[ "$PHASE" == "stage" ]]; then
    echo "install: ./make-app.sh --install   (nothing under $APP has been touched)"
    exit 0
  fi
fi

# ---------------------------------------------------------------- install
if [[ ! -d "$STAGE" ]]; then
  echo "nothing staged: $STAGE does not exist." >&2
  echo "       run: ./make-app.sh --stage" >&2
  exit 2
fi

# `open` on an already-running app only FOREGROUNDS the old instance — it
# does not relaunch. (Field trap: three consecutive fix builds sat unused
# while a 20-minute-old process kept being "reopened".) Quit any running
# instance gracefully (Cmd+Q path — cleans up the claude/TTS subprocesses),
# with a kill fallback.
#
# This `pgrep` is NOT the retired probe guard. PR 8.5 retired the rule that
# verify-*.sh must check for a running app before trusting the flight recorder
# (CONVENTIONS.md §4/§5); it did not retire this, which is live-quit detection
# and has to stay. Do not "tidy" it away.
#
# Both names for one release: a machine that was dogfooding before PR 8.2 still
# has dist/SpeechChat.app and may well have it running, and the old bundle is a
# different app to launchd — so quitting only "Natter" would leave the old
# instance holding the microphone and writing to the same flight recorder.
#
# The 3 s graceful window is comfortably longer than JSONFileStore's 1 s save
# debounce (Sources/NatterPersistence/JSONFileStore.swift), so a conversation
# edited a moment before the quit still reaches disk.
for NAME in Natter SpeechChat; do
  BIN_PATTERN="dist/$NAME.app/Contents/MacOS/$NAME"
  pgrep -f "$BIN_PATTERN" >/dev/null || continue
  echo "quitting the running $NAME instance…"
  osascript -e "tell application \"$NAME\" to quit" 2>/dev/null || true
  for _ in {1..15}; do
    pgrep -f "$BIN_PATTERN" >/dev/null || break
    sleep 0.2
  done
  if pgrep -f "$BIN_PATTERN" >/dev/null; then
    pkill -f "$BIN_PATTERN" || true
    sleep 0.5
  fi
done

# The swap. INT and TERM are ignored across these two commands on purpose: the
# window between the `rm -rf` and the `mv` is the only moment in this script
# where there is no app on disk, and a Ctrl-C landing in it is exactly the
# "left with nothing" outcome the reorder above exists to prevent.
trap '' INT TERM
rm -rf "$APP"
mv "$STAGE" "$APP"
rmdir dist/.next 2>/dev/null || true
trap - INT TERM

INSTALLED=$(/usr/libexec/PlistBuddy -c 'Print :NatterBuildCommit' "$APP/Contents/Info.plist" 2>/dev/null || echo unknown)
echo "installed $APP (commit=${INSTALLED:0:7})"
echo "launch: open $APP   (this will now really be this build)"

#!/bin/zsh
# Assembles Natter.app from the SwiftPM build — no Xcode project, no
# developer licence. See docs/BUNDLING.md for signing/TCC/MDM notes.
#
# PR 8.2 renamed the product: the bundle, its binary and its keychain identity
# are all "Natter" now, and the bundle id is local.natter.app. A bundle id is a
# TCC identity, so the microphone and Files & Folders prompts come back once on
# the first launch of the renamed app — see docs/BUNDLING.md.
#
#   ./make-app.sh              # debug build
#   ./make-app.sh -c release   # release build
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
cd "$(dirname "$0")"

CONFIG=debug
if [[ "$1" == "-c" && -n "$2" ]]; then CONFIG="$2"; fi

swift build -c "$CONFIG"

APP=dist/Natter.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# The TARGET is NatterApp and the bundle's executable is Natter: there is
# deliberately no SwiftPM product called `Natter`, because `.build/<config>/Natter`
# and `.build/<config>/natter` (the CLI) are the same file on a case-insensitive
# APFS volume — see the comment in Package.swift. The capitalised name exists
# only here, inside the bundle.
cp ".build/$CONFIG/NatterApp" "$APP/Contents/MacOS/Natter"
cp Resources/AppBundle-Info.plist "$APP/Contents/Info.plist"
# The TTS worker rides inside the bundle; the walk-up locator's "Contents"
# candidate plus the relative path "Resources/tts_worker.py" resolves to
# exactly Contents/Resources/tts_worker.py.
cp Resources/tts_worker.py "$APP/Contents/Resources/tts_worker.py"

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

# No --options runtime: hardened runtime without entitlements would block
# the microphone. Plain signing is correct for a local dev app.
if ! codesign --force --sign "$SIGN_ID" "$APP" 2>/tmp/natter-codesign.err; then
  cat /tmp/natter-codesign.err >&2
  if [[ "$SIGN_ID" != "-" ]]; then
    echo "warning: signing as \"$SIGN_ID\" failed — falling back to ad-hoc." >&2
    echo "         TCC grants (mic, Files & Folders) will reset on every rebuild." >&2
    SIGN_ID="-"
    codesign --force --sign "$SIGN_ID" "$APP"
  else
    exit 1
  fi
fi
codesign --verify --deep "$APP"
# Say what actually signed it: an ad-hoc fallback is easy to miss in scrollback
# and only shows up later as a surprise permission prompt.
ACTUAL=$(codesign -dv "$APP" 2>&1 | grep -c 'Signature=adhoc' || true)
if [[ "$SIGN_ID" != "-" && "$ACTUAL" != "0" ]]; then
  echo "warning: expected \"$SIGN_ID\" but the bundle is ad-hoc signed." >&2
fi

# `open` on an already-running app only FOREGROUNDS the old instance — it
# does not relaunch. (Field trap: three consecutive fix builds sat unused
# while a 20-minute-old process kept being "reopened".) Quit any running
# instance gracefully (Cmd+Q path — cleans up the claude/TTS subprocesses),
# with a kill fallback.
#
# Both names for one release: a machine that was dogfooding before PR 8.2 still
# has dist/SpeechChat.app and may well have it running, and the old bundle is a
# different app to launchd — so quitting only "Natter" would leave the old
# instance holding the microphone and writing to the same flight recorder.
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

echo "built $APP (config=$CONFIG, sign=$SIGN_ID)"
echo "launch: open $APP   (this will now really be this build)"

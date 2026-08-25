#!/bin/zsh
# Assembles SpeechChat.app from the SwiftPM build — no Xcode project, no
# developer licence. See docs/BUNDLING.md for signing/TCC/MDM notes.
#
#   ./make-app.sh              # debug build
#   ./make-app.sh -c release   # release build
#
# The bundle MUST live inside the project (dist/): the app resolves the
# Python venv (.venv/) and Resources/ by walking up from its own binary
# path, and dist/SpeechChat.app/Contents/MacOS is exactly within reach of
# that walk. Copying the .app elsewhere breaks TTS (venv lookup).
set -e
cd "$(dirname "$0")"

CONFIG=debug
if [[ "$1" == "-c" && -n "$2" ]]; then CONFIG="$2"; fi

swift build -c "$CONFIG"

APP=dist/SpeechChat.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp ".build/$CONFIG/SpeechChatApp" "$APP/Contents/MacOS/SpeechChat"
cp Resources/AppBundle-Info.plist "$APP/Contents/Info.plist"
# The TTS worker rides inside the bundle; the walk-up locator's "Contents"
# candidate plus the relative path "Resources/tts_worker.py" resolves to
# exactly Contents/Resources/tts_worker.py.
cp Resources/tts_worker.py "$APP/Contents/Resources/tts_worker.py"

# Signing: a stable identity keeps TCC (mic) grants across rebuilds.
# Create one (free, no Apple account) in Keychain Access: Certificate
# Assistant > Create a Certificate > name "SpeechChat Dev", type
# "Code Signing" — then it is picked up here automatically.
# Fallback: ad-hoc ("-") — works, but macOS may re-ask for the mic
# after rebuilds because the signature changes every time.
SIGN_ID="${SPEECHCHAT_SIGN_ID:-}"
if [[ -z "$SIGN_ID" ]] && security find-identity -p codesigning -v 2>/dev/null | grep -q "SpeechChat Dev"; then
  SIGN_ID="SpeechChat Dev"
fi
if [[ -z "$SIGN_ID" ]]; then SIGN_ID="-"; fi

# No --options runtime: hardened runtime without entitlements would block
# the microphone. Plain signing is correct for a local dev app.
codesign --force --sign "$SIGN_ID" "$APP"
codesign --verify --deep "$APP"

# `open` on an already-running app only FOREGROUNDS the old instance — it
# does not relaunch. (Field trap: three consecutive fix builds sat unused
# while a 20-minute-old process kept being "reopened".) Quit any running
# instance gracefully (Cmd+Q path — cleans up the claude/TTS subprocesses),
# with a kill fallback.
BIN_PATTERN="dist/SpeechChat.app/Contents/MacOS/SpeechChat"
if pgrep -f "$BIN_PATTERN" >/dev/null; then
  echo "quitting the running SpeechChat instance…"
  osascript -e 'tell application "SpeechChat" to quit' 2>/dev/null || true
  for _ in {1..15}; do
    pgrep -f "$BIN_PATTERN" >/dev/null || break
    sleep 0.2
  done
  if pgrep -f "$BIN_PATTERN" >/dev/null; then
    pkill -f "$BIN_PATTERN" || true
    sleep 0.5
  fi
fi

echo "built $APP (config=$CONFIG, sign=$SIGN_ID)"
echo "launch: open $APP   (this will now really be this build)"

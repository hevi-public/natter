# speechtest

A macOS command-line playground for Apple's speech APIs — text-to-speech and two
generations of speech recognition, side by side — that grew into a voice-driven
Claude Code client (`SpeechChatApp`) with a sandboxed coding mode. History and
roadmap: [docs/PROJECT_LOG.md](docs/PROJECT_LOG.md).

Requires macOS 26 (Tahoe) and Xcode 26.

## Build

```sh
swift build
```

The binary lands at `.build/debug/speechtest`.

## The app (SpeechChat.app)

Run the GUI app as a real bundle — **not** via `swift run` for real
sessions (macOS throttles unbundled GUI binaries; that caused multi-second
freezes — the story and the fix live in
[docs/BUNDLING.md](docs/BUNDLING.md)):

```sh
./make-app.sh && open dist/SpeechChat.app
```

No Xcode project or Apple developer licence needed; signing, TCC/mic
permission behavior across rebuilds, and managed-laptop (MDM) caveats are
documented in [docs/BUNDLING.md](docs/BUNDLING.md).

## Commands

```sh
# Text-to-speech
speechtest speak "Hello there"                    # Kokoro (local MLX model, default)
speechtest speak "Hello" --voice bf_emma          # Kokoro's British voice
speechtest speak "Hello" --engine qwen            # Qwen3-TTS (expressive; --instruct for style)
speechtest speak "Hello" --engine apple           # AVSpeechSynthesizer (best female system voice)
speechtest voices --lang en                       # list Apple system voices
speechtest speak "Round trip" --out /tmp/tts.caf --engine apple  # render to a file

# Speech recognition — audio file
speechtest transcribe /tmp/tts.caf                # modern API (default)
speechtest transcribe /tmp/tts.caf --api classic  # classic API

# Speech recognition — live microphone (press Return to stop)
speechtest listen                                 # modern API
speechtest listen --api classic --locale en-US

# Voice conversation with Claude (needs the claude CLI on PATH)
speechtest chat                                   # speak, pause, Claude answers aloud
speechtest chat --engine qwen --voice serena      # different TTS voice

# Voice coding: full agent pinned to a workspace (edits + Seatbelt-sandboxed shell)
speechtest chat --capability full --workspace ~/Projects/myapp
#   --capability read-only|edit|full, --private-folders "~/Documents,…"|none
```

## The APIs being compared

| | Classic | Modern |
|---|---|---|
| Types | `SFSpeechRecognizer`, `SFSpeechURLRecognitionRequest`, `SFSpeechAudioBufferRecognitionRequest` | `SpeechAnalyzer`, `SpeechTranscriber`, `AnalyzerInput` |
| Availability | iOS 10+ / macOS 10.15+ | iOS 26 / macOS 26 |
| Style | Delegate/closure callbacks | async/await, `AsyncSequence` of results |
| On-device | Optional (`requiresOnDeviceRecognition`) | Always; model auto-downloaded via `AssetInventory` |
| Permission | Requires Speech Recognition authorization | No speech authorization needed (mic only, for live use) |

## Text-to-speech engines

- **kokoro** (default) — Kokoro-82M on Apple's MLX via `mlx-audio` in `.venv`.
  Small (~350 MB), fast, very smooth narrator prosody. Voices are prefixed by
  accent/gender: `af_heart`, `af_bella` (American female), `bf_emma`,
  `bf_isabella` (British female), `am_adam` (American male), …
- **qwen** — Qwen3-TTS 1.7B (CustomVoice, 6-bit) on MLX. More expressive;
  speakers include `vivian`, `serena`; `--instruct "..."` steers emotion/style
  (a calm-narrator instruction is applied by default).
- **apple** — `AVSpeechSynthesizer` / `AVSpeechUtterance` from AVFoundation.
  Defaults to the best installed female system voice (premium > enhanced >
  compact; download better ones in System Settings → Accessibility → Spoken
  Content). `speak --out` uses `synthesizer.write(_:toBufferCallback:)` to
  capture the PCM buffers into a file instead of playing them.

Local-engine setup (one-time):

```sh
uv venv .venv
uv pip install -p .venv/bin/python mlx-audio 'misaki[en]'
```

Models download from Hugging Face into `~/.cache/huggingface` on first use.

## Voice chat architecture

`chat` wires the pieces into an interruptible loop:

```
mic ─→ AVAudioEngine (voice processing = echo cancellation)
          ─→ SpeechAnalyzer (volatile + final results, always listening)
              ─ pause detected → utterance → claude -p --resume <session>
                  ─→ reply → TTS engine → wav → AVAudioPlayerNode (same engine)
```

Because playback goes through the same engine that captures the mic, the
system echo canceller strips the bot's own voice from the input — so the
recognizer keeps running while Claude talks, and speech from you cuts the
playback off (barge-in). Claude keeps conversation context via
`claude -p --output-format json --resume <session_id>`.

## Permissions (important for CLI tools)

Because this is an unbundled command-line tool, the usage-description strings
(`NSSpeechRecognitionUsageDescription`, `NSMicrophoneUsageDescription`) are
embedded into the binary's `__TEXT,__info_plist` section via linker flags — see
`Package.swift` and `Resources/Info.plist`.

- **Run from Terminal.app** (or iTerm). macOS attributes the permission prompts
  to the terminal; the first `listen` or `--api classic` run will ask for
  Microphone and/or Speech Recognition access.
- The **classic** API crashes with SIGABRT if the responsible process can't
  present the Speech Recognition prompt (e.g. when launched from some host
  apps). The **modern** API has no such requirement for file transcription.
- Grants live under System Settings → Privacy & Security → Microphone /
  Speech Recognition.

## Quick round-trip test

```sh
swift build
.build/debug/speechtest speak "The quick brown fox jumps over the lazy dog" --out /tmp/tts.caf
.build/debug/speechtest transcribe /tmp/tts.caf
# → The quick brown fox jumps over the lazy dog.
```

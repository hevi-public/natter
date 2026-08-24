# speechtest

A macOS command-line playground for Apple's speech APIs — text-to-speech and two
generations of speech recognition, side by side.

Requires macOS 26 (Tahoe) and Xcode 26.

## Build

```sh
swift build
```

The binary lands at `.build/debug/speechtest`.

## Commands

```sh
# Text-to-speech (AVSpeechSynthesizer)
speechtest voices --lang en                       # list voices
speechtest speak "Hello there" --rate 0.5         # speak through the speakers
speechtest speak "Round trip" --out /tmp/tts.caf  # render to an audio file instead

# Speech recognition — audio file
speechtest transcribe /tmp/tts.caf                # modern API (default)
speechtest transcribe /tmp/tts.caf --api classic  # classic API

# Speech recognition — live microphone (press Return to stop)
speechtest listen                                 # modern API
speechtest listen --api classic --locale en-US
```

## The APIs being compared

| | Classic | Modern |
|---|---|---|
| Types | `SFSpeechRecognizer`, `SFSpeechURLRecognitionRequest`, `SFSpeechAudioBufferRecognitionRequest` | `SpeechAnalyzer`, `SpeechTranscriber`, `AnalyzerInput` |
| Availability | iOS 10+ / macOS 10.15+ | iOS 26 / macOS 26 |
| Style | Delegate/closure callbacks | async/await, `AsyncSequence` of results |
| On-device | Optional (`requiresOnDeviceRecognition`) | Always; model auto-downloaded via `AssetInventory` |
| Permission | Requires Speech Recognition authorization | No speech authorization needed (mic only, for live use) |

Text-to-speech uses `AVSpeechSynthesizer` / `AVSpeechUtterance` /
`AVSpeechSynthesisVoice` from AVFoundation. `speak --out` uses
`synthesizer.write(_:toBufferCallback:)` to capture the rendered PCM buffers
into a file instead of playing them.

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

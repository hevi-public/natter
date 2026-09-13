# Natter

A voice-driven Claude Code client for macOS with a sandboxed coding mode (the
app target `NatterApp`), grown out of a command-line playground for Apple's
speech APIs — text-to-speech and two generations of speech recognition, side by
side — which is still the `natter` CLI. History and roadmap:
[docs/PROJECT_LOG.md](docs/PROJECT_LOG.md).

The app, the CLI, the bundle id and the environment variables were all called
`SpeechChat*`/`speechtest`/`SPEECHCHAT_*` until PR 8.2 (2026-09-13). The old
environment-variable names still work for one release, and `scripts/speechtest`
is a shim onto `.build/debug/natter`; nothing else of the old names remains.

State lives in `~/Library/Application Support/Natter/` since PR 8.3. The first
launch copies `conversations.json`, `preferences.json`, `tool-permissions.json`,
`engine-debug.log` and `traces/` out of the old `…/SpeechChat/` folder, MOVES the
~1 GB `venv/` (regenerable, so a second copy would only cost a gigabyte), writes
`migrated-from.json`, and leaves the old folder in place for one release —
nothing is ever deleted. `NATTER_NO_MIGRATE=1` switches the whole thing off.
Because the bundle id changed with the name, the microphone and Files & Folders
prompts come back once; see [docs/BUNDLING.md](docs/BUNDLING.md).

Requires macOS 26 (Tahoe) and Xcode 26.

## Build

```sh
swift build
```

The CLI lands at `.build/debug/natter` and the app binary at `.build/debug/NatterApp`
(there is deliberately no `.build/debug/Natter`: on a case-insensitive APFS volume
that would be the same file as `natter` — see the comment in `Package.swift`).

## The app (Natter.app)

Run the GUI app as a real bundle — **not** via `swift run` for real
sessions (macOS throttles unbundled GUI binaries; that caused multi-second
freezes — the story and the fix live in
[docs/BUNDLING.md](docs/BUNDLING.md)).

### First run

```sh
./make-app.sh && open dist/Natter.app
```

That is the whole install. The local neural voices (kokoro/qwen) need a
Python environment, and **the app builds its own on the first conversation**
— it needs `uv` or a Python 3.10–3.12 on the machine and does the rest
itself, showing progress in the status capsule. Expect a one-time download
of about a gigabyte; the conversation starts when it finishes. The `apple`
engine needs no Python at all.

Working in a checkout, you can still make the venv yourself — it is found
first, so nothing is downloaded twice:

```sh
uv venv --seed .venv \
  && uv pip install -p .venv/bin/python mlx-audio 'misaki[en]' soundfile \
  && .venv/bin/python -m spacy download en_core_web_sm
```

### Rebuild after pulling changes

```sh
git checkout main && git pull && ./make-app.sh && open dist/Natter.app
```

For everyday use, build optimized instead — noticeably snappier:

```sh
./make-app.sh -c release && open dist/Natter.app
```

Three things that surprise people:

- **`make-app.sh` quits any running Natter first.** That is deliberate:
  otherwise you keep looking at the previous build and conclude your change
  did nothing.
- **The bundle is best kept in `dist/`.** The app locates a checkout's
  `.venv/` by walking up from its own binary, so a copy in `/Applications`
  does not see the one you already built — it falls back to the venv it
  manages in Application Support, and builds that on first use if it has to.
  `NATTER_VENV` skips the search entirely and wins over both.
- **The build you launch is the build in *that* checkout.** Running
  `make-app.sh` from a worktree and then opening `dist/Natter.app` from
  the main clone (or the reverse) is the easiest way to spend an hour
  debugging a feature that is not in the binary you are running. `pgrep -fl
  Natter` prints the path of what is actually running.

No Xcode project or Apple developer licence needed; signing, TCC/mic
permission behavior across rebuilds, and managed-laptop (MDM) caveats are
documented in [docs/BUNDLING.md](docs/BUNDLING.md).

### Working on a branch in a worktree

Each worktree is its own directory with its own `dist/`, so build and run
from inside it:

```sh
cd .claude/worktrees/<name> && ./make-app.sh && open dist/Natter.app
```

A fresh worktree has no `.venv` — it is gitignored, so it is not copied —
but you do not need to make one. The venv lookup reads the worktree's `.git`
file, finds the main clone behind it, and uses the `.venv` there. Everything
else (`Resources/`, the sources) *is* tracked, so the worktree has its own.

To use some other venv, set `NATTER_VENV` to its directory (the one
containing `bin/python`); it wins over the search. A venv the app does not
own is never written to — if it is missing packages the app says so and
prints the command, rather than installing into it.

After the branch is merged, remove the worktree — it does not go away on its
own:

```sh
git worktree remove .claude/worktrees/<name> && git branch -d <branch>
```

## Commands

```sh
# Text-to-speech
natter speak "Hello there"                    # Kokoro (local MLX model, default)
natter speak "Hello" --voice bf_emma          # Kokoro's British voice
natter speak "Hello" --engine qwen            # Qwen3-TTS (expressive; --instruct for style)
natter speak "Hello" --engine apple           # AVSpeechSynthesizer (best female system voice)
natter voices --lang en                       # list Apple system voices
natter speak "Round trip" --out /tmp/tts.caf --engine apple  # render to a file

# Speech recognition — audio file
natter transcribe /tmp/tts.caf                # modern API (default)
natter transcribe /tmp/tts.caf --api classic  # classic API

# Speech recognition — live microphone (press Return to stop)
natter listen                                 # modern API
natter listen --api classic --locale en-US

# Voice conversation with Claude (needs the claude CLI on PATH)
natter chat                                   # speak, pause, Claude answers aloud
natter chat --engine qwen --voice serena      # different TTS voice

# Voice coding: full agent pinned to a workspace (edits + Seatbelt-sandboxed shell)
natter chat --capability full --workspace ~/Projects/myapp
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

- **kokoro** (default) — Kokoro-82M on Apple's MLX via `mlx-audio` in the venv.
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

Local-engine setup is one-time and the app does it for you (see
[First run](#first-run)); `VenvSetup` is the code that does it. Two of those
packages are easy to leave out by hand and both fail late:

- `soundfile` — `tts_worker.py` imports it, so without it the worker dies at
  startup rather than at first use.
- `en_core_web_sm` — misaki's English G2P calls `spacy.load` on it, and no
  package above pulls it in. Without it kokoro raises `E050` on **every**
  sentence. misaki offers to download it at runtime and reports success, but
  it shells out to a `pip` that a `uv venv` does not have unless it was
  created with `--seed` — so the report is false and the model never appears.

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

In a noisy room that backfires: the noise keeps cutting Claude off. The
**Barge-in** control in the chat's button row (also `⌘B`, or `--barge-in` on
the CLI) turns that down without restarting the session — **On** is the
default, **Speech only** ignores noise but still reacts to words, and **Off**
means nothing you say interrupts and the mic is paused outright while Claude
speaks. The Interrupt button, typing, and the talk key still cut in at every
setting.

## Auditory cues

Eyes-free — phone in a pocket, walking around the flat — the sound set *is* the
interface and the screen is the fallback. So silence has to mean exactly one
thing: nothing is happening and it's your turn. Every state you can be blocked
by has its own cue, and they are only ever designed relative to each other
(`Sources/NatterCues/Earcons.swift`). Turn the lot off with **Auditory
cues** in settings.

| | cue | sound | means |
|---|---|---|---|
| session | `ready` | Bottle | mic live — "I'm listening now" |
| | `failure` | Basso | the engine broke; the red status has details |
| | `recovered` | Purr | mic came back after an audio device change |
| turn | `sent` | Pop | your words went to claude — "I heard you" |
| | `working` | Blow | thinking, nothing to say yet. Repeats softly |
| | `workingLate` | Sosumi | still thinking, far longer than usual. Once |
| | `replyDone` | Tink | the reply played to the end — "your turn" |
| approval | `requested` | Submarine | a tool is parked on your answer |
| | `waiting` | Ping | still parked. Repeats until answered |
| | `granted` | Glass | allowed |
| | `denied` | Funk | refused — a normal outcome, not a failure |

The two repeating cues are the pair most worth learning apart, because they
mean opposite things: **Ping is waiting on you, Blow is you waiting on it.**
They are deliberately far apart in character — Ping is a bright sonar blip,
Blow is a dark slow-attack tone.

`working` pings once about five seconds in — early enough to answer *"did it
hear me?"* while that is still the open question — and then holds off: repeats
don't begin until around eleven. So an ordinary reply gets one soft blip at
most, never a metronome, and often not even the blip, since it is cut the
instant the reply starts. Once a think is genuinely long the rhythm takes over
and keeps sounding for as long as it lasts — a hang should never be
indistinguishable from work. Nothing sounds while a tool approval is parked;
that state has its own cue.

```sh
scripts/verify-thinking.sh
```

## Tool approvals

When Claude reaches for a tool the conversation hasn't granted — a shell
command, an edit, a GitHub MCP call — the session no longer dead-ends on a
silent auto-denial. The subprocess runs with `--permission-prompt-tool stdio`,
so the request comes back to the app and its turn **parks** until answered:

- The app shows a pinned approval card (**Allow once / Always allow / Deny**),
  plays the `approvalNeeded` cue, and speaks the request **in a different
  voice** from Claude's replies, so "the app needs something" is audible
  before you've parsed the words. The CLI prints an `[approval]` line and
  takes `y` / `a` / `n`.
- **The spoken request says what the tool will do**, not just its name — "the
  agent wants to run force push to main" rather than "wants to use Bash", so
  approving eyes-free is an informed decision. Only the *wording* of the
  argument is a paraphrase, made **on-device** by Apple's `FoundationModels`,
  so a file path or a file's contents never leaves the machine. Everything
  load-bearing is decided by rule, not by the model: the verb comes from the
  tool name, the program a command runs is always named, and the risk words
  (`sudo`, deletion, force, a remote host, piping into a shell) are put back
  if the paraphrase drops them. That split is deliberate — the argument is
  written by the very agent being gated, so a paraphrase of it can be steered,
  and "run **dd**, check disk usage" still tells you which binary runs.
  Without Apple Intelligence — or if the paraphrase is slow or unusable — a
  deterministic line says the same thing more plainly.
  Preview any line without starting a session:

  ```sh
  natter narrate Bash '{"command":"git push --force origin main"}'
  ```

  The phrasing rules are pinned by `scripts/verify-narration.sh` — the
  deterministic layer asserted exactly, plus the invariants that must hold
  whichever layer speaks (no paths, no flags, the program named).
- **You can answer out loud.** A short "yes", "no" or "always" while a prompt
  is pending answers it instead of being sent to Claude.
- **Deny is a normal outcome**: Claude is told the tool was refused and carries
  on; nothing wedges.
- **Always allow** is remembered globally per tool name in
  `~/Library/Application Support/Natter/tool-permissions.json`, and is
  listed (and revocable) under Settings → Tool permissions. Rules are never
  written into your project's `.claude/` settings.

This applies at every capability level — read-only pre-grants nothing, so
everything asks. Private folders stay hard-denied with no prompt.

Headless check, no microphone or clicking needed:

```sh
scripts/verify-permission.sh y        # allow once
scripts/verify-permission.sh n        # deny, conversation continues
scripts/verify-permission.sh a        # always allow + a second session that must not ask
scripts/verify-permission.sh voice    # answers by speaking (needs audible speakers)
```

## Transcript scroll regression check

The transcript's scroll rules once crashed the app (issue #31): two
`onScrollGeometryChange` actions wrote `@State` from inside
`NSHostingView.layout()`, which re-dirties the layout pass that is running,
until AppKit's runaway-layout guard trapped the process. It took ~13 minutes of
live conversation to hit, so it is worth a harness rather than a memory.

```sh
scripts/verify-layout-loop.sh                # counts for every configuration
scripts/verify-layout-loop.sh 3              # 3 runs per configuration
scripts/verify-layout-loop.sh --control      # also run the pre-#32 shape
scripts/verify-layout-loop.sh --quick        # one short run each, ~1 minute
```

**It reports counts, not a verdict.** Exit status is non-zero only when the
harness will not build or a run of the current shape dies on a signal — which
is the crash itself. No threshold is applied to the counts, because #31's own
record is 7, 9, 14, 21, 49, 94, 267, 351, 386 and 424 re-entries across runs of
the *same* unfixed code. Reference numbers for the current shape, measured
2026-09-01: **follow_peak 7, unpin_peak 5**, in every configuration.

Three things to know before trusting a run:

- **It opens real windows.** The bug needs real AppKit layout, so it cannot be
  headless — which is why it is a hand-run check and not part of the dev-loop
  gate (`docs/DEV-LOOP.md`).
- **It is stochastic.** On 2026-09-01 the pre-#32 control crashed outright in
  two configurations and came back indistinguishable from the fixed shape in
  three others, in the same minute. One clean run proves nothing.
- **The unpin path is armed by a flag, not a gesture.** `PROBE_SCROLL=gesture`
  posts a synthetic scroll-wheel event, and as of 2026-09-01 SwiftUI does not
  latch `isPositionedByUser` from it; the probe says so in its report rather
  than reporting coverage it does not have. `PROBE_SCROLL=force` opens that
  guard directly and is what actually exercises #31's second crash path.

`Sources/LayoutLoopProbe` deliberately duplicates ChatView's modifier stack
**and the VStack siblings around it** — the bug is a property of the whole
arrangement, and two earlier harnesses returned false all-clears by omitting
those. If you change the transcript's scroll rules, the animations near them, or
what sits beside the transcript, update the harness and re-run with `--control`.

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
.build/debug/natter speak "The quick brown fox jumps over the lazy dog" --out /tmp/tts.caf
.build/debug/natter transcribe /tmp/tts.caf
# → The quick brown fox jumps over the lazy dog.
```

## The dev loop

`scripts/dev-loop.sh` does one unit of work without supervision, later stages
first: if a PR it opened earlier is waiting for review, it reviews that — a
**fresh** session that did not write the code posts one comment — and
otherwise it picks the oldest issue labelled `ready`, runs Claude Code
headless on a branch off `origin/main`, gates the result on a build, and
opens the PR. Run it by hand — there is no timer.

```sh
scripts/dev-loop.sh --dry-run   # what it would pick, writes nothing
scripts/dev-loop.sh             # for real
scripts/dev-loop-watch.sh       # keep it running in a terminal you can see
```

It needs a `hevi-claudebot` token in `GITHUB_CLAUDEBOT_TOKEN`; setup, the
labels that stand in for a project board, the leash, and what a run leaves
behind are in [docs/DEV-LOOP.md](docs/DEV-LOOP.md).

It never touches your checkout — the work happens in a worktree cut from
`origin/main`, so the loop runs fine while yours is dirty or on another branch.

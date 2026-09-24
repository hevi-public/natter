# Natter

A voice-driven Claude Code client for macOS with a sandboxed coding mode (the
app target `NatterApp`, bundled as `dist/Natter.app`), grown out of a
command-line playground for Apple's speech APIs — text-to-speech and two
generations of speech recognition — which is still the `natter` CLI.

Requires macOS 26 (Tahoe) and Xcode 26. State lives in
`~/Library/Application Support/Natter/`; `docs/BUNDLING.md` covers signing,
TCC/mic permissions and the one-time `SpeechChat` → `Natter` migration.

## Quick start

```sh
swift build                 # CLI at .build/debug/natter, app at .build/debug/NatterApp
swift test                  # the whole suite — no microphone, no window server needed
.build/debug/natter chat --headless   # a text-only conversation with Claude, no audio hardware
./make-app.sh && open dist/Natter.app # first build: assemble and launch the real bundle (never `swift run` it — see docs/BUNDLING.md)
scripts/update-app.sh update          # already running it? fetch main, build, report what landed, relaunch
```

`natter help` lists every CLI subcommand (`speak`, `transcribe`, `listen`,
`chat`, `narrate`, `trace`); `natter <subcommand> help` where that exists.

## Where things are

The dependency graph is the single source of truth
(`architecture/modules.json`, enforced by `scripts/check-architecture.py`);
`docs/generated/modules.mmd` is generated from it (`scripts/gen-views.sh`)
so the picture cannot drift from the check. Every module also has its own
`Sources/<Module>/README.md` with its public surface, what it must never
depend on, and what tests cover it.

| Module | What it is |
|---|---|
| `NatterSupport` | Foundation-only leaf: env reads, clock/tick seams, `AppSupportLocator` |
| `NatterProtocol` | The client/server wire contract and every identity newtype |
| `NatterTrace` | The typed flight recorder, JSONL sinks, and `natter trace`'s logic |
| `NatterAgent` | Runs `claude -p` as a subprocess and parses its stream-json output |
| `NatterApprovals` | Tool-permission approval path: phrasing, decisions, the rule store |
| `NatterPersistence` | `JSONFileStore<T>` and the persisted conversation record |
| `NatterConversation` | The conversation state machine, as a pure reducer (ADR 0009) |
| `NatterServer` | Hosts the reducer; leases, idempotency, replay-from-cursor |
| `NatterAudio` | The `AVAudioEngine` wrapper and its headless (`Null`) stand-in |
| `NatterVoiceGate` | Energy/text endpoint arbiter and the mic-gate policy |
| `NatterUtterance` | Recognizer-text accumulation, dedup, backchannel classification |
| `NatterSpeech` | TTS/STT backends and the two-stage synthesis-then-playback pipeline |
| `NatterCues` | Every non-speech sound the app makes, and the two cue schedulers |
| `NatterClient` | The client-side fold, view model, and the recognizer interception chain |
| `NatterComposition` | The one place a server object and a client object coexist (`VoiceSession`) |
| `NatterTestSupport` | Fakes and replay machinery shared by test targets only |
| `NatterHostProtocol` | The device-local protocol a frontend in another process speaks to `NatterHost` (ADR 0015) |
| `NatterAppModel` | The app's state machine (`AppModel`, stores, model catalog), no UI framework (ADR 0016) |
| `NatterApp` | The SwiftUI app |
| `natter` | The CLI executable |
| `NatterHost` | The engine, headless, driven over pipes by a second frontend (ADR 0015) |

Outside the Swift package, `gpui/` is a second frontend in Rust + GPUI that drives
`NatterHost` (ADR 0015); `gpui/README.md` has how to run and test it.

## Running the probes

Four drive a real `claude` subprocess end to end and read their verdict off
a private JSONL trace (`scripts/lib/trace.sh`, PR 8.5); one drives a real
window server; each script's own header has the full usage and what it
checks.

```sh
scripts/verify-typed.sh --headless 40   # a full typed-text turn, no audio hardware
scripts/verify-session.sh 25            # a session stays clean: no stalls, no lag
scripts/verify-permission.sh y          # the tool-approval ask/answer round trip
scripts/verify-thinking.sh              # the "still working" cue ladder and its silence contract
scripts/verify-narration.sh             # the deterministic approval phrasing, no subprocess at all
scripts/verify-host.sh                  # NatterHost over its pipes: a typed turn, and an ask refused when the frontend goes away
scripts/verify-layout-loop.sh --quick   # issue #31's layout-loop regression harness (opens real windows)
```

`natter trace validate|query|timeline|stats|kinds|convert-legacy` inspects
any JSONL trace directly — `natter trace help` for the subcommands.
`scripts/diff-decisions.sh` reduces two traces (prose or JSONL, in any
combination) to their decision vocabulary and diffs them, for comparing a
field capture against a scripted one.

## Auditory cues

> Verified against source: 2026-09-13, commit cf544c7 (`Sources/NatterCues/Earcons.swift`).

Eyes-free — phone in a pocket, walking around the flat — the sound set *is*
the interface. Every state you can be blocked by has its own cue, designed
relative to the others; **Ping is waiting on you, Blow is you waiting on
it.** Turn the lot off with **Auditory cues** in settings.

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

`working` pings once about five seconds in, then holds off until a think is
genuinely long, at which point the rhythm takes over and keeps sounding for
as long as it lasts — a hang should never be indistinguishable from work.
`scripts/verify-thinking.sh` is the live check for both halves of that rule.

## Tool approvals

> Verified against source: 2026-09-13, commit cf544c7
> (`Sources/NatterApprovals/`; see `Sources/NatterApprovals/README.md` for
> the module-level detail and `docs/invariants/` for the security properties
> — `INV-S46-anchor-unconditional`, `INV-S46-clause-undisarmable`,
> `INV-S81-no-decision-without-input`).

When Claude reaches for a tool the conversation hasn't granted, the turn
**parks** instead of dead-ending: the app shows a pinned approval card
(**Allow once / Always allow / Deny**) and speaks the request in a different
voice from Claude's replies (the CLI prints an `[approval]` line and takes
`y`/`a`/`n`). The spoken line names what the tool will do, not just its
name; only the *wording* is an on-device paraphrase (Apple's
`FoundationModels`) — the program named, the operand, and any risk words
(`sudo`, deletion, force, a remote host, piping into a shell) are always
supplied deterministically, so a paraphrase the gated agent's own argument
steers cannot drop them. Preview any line without starting a session:

```sh
natter narrate Bash '{"command":"git push --force origin main"}'
```

You can also answer out loud ("yes"/"no"/"always" while a prompt is
pending); "always allow" persists per tool name in
`~/Library/Application Support/Natter/tool-permissions.json`, listed and
revocable under Settings → Tool permissions.

## Design and decisions

`docs/design/` holds the re-architecture plan and the verification/CI
design it was built against; `docs/adr/` holds the individual decisions
with their reasoning; `docs/invariants/` holds the properties that must
hold, with their enforcing code and test; `docs/archive/` holds the
pre-refactor specs, superseded but kept for their investigation detail.
`CONVENTIONS.md` is the rulebook for working in this repository at all.

The autonomous dev loop (`scripts/dev-loop.sh`) and everyday bundle-building
(`make-app.sh`, worktrees, the local-voice venv) are covered in
`docs/DEV-LOOP.md` and `docs/BUNDLING.md`.

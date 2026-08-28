# SpeechChat as a .app bundle

Why, how, and the sharp edges — including everything learned solving the
freeze that forced this. No Xcode project and **no paid Apple developer
licence** are involved at any step.

## Build & run

```sh
./make-app.sh              # debug build → dist/SpeechChat.app
./make-app.sh -c release   # release build
open dist/SpeechChat.app
```

The bundle **must stay at `dist/` inside the project**: the app finds the
Python venv (`.venv/`) and `Resources/` by walking up five directories
from its own binary, and `dist/SpeechChat.app/Contents/MacOS/` is exactly
within reach of that walk. Copy the .app elsewhere and local TTS breaks (the
venv lookup fails). `tts_worker.py` also rides inside the bundle at
`Contents/Resources/`, which the same walk resolves.

Two things extend that search, both for the venv only:

- **Git worktrees.** `.venv` is gitignored, so a worktree under
  `.claude/worktrees/<name>/` does not have one, and the main clone is three
  levels above the walk's reach. So if a directory along the walk is a
  worktree — its `.git` is a *file* reading `gitdir: <main>/.git/worktrees/<name>`
  — the main clone it names is searched last, after the worktree itself.
  A worktree-local `.venv` still wins if you make one.
- **`SPEECHCHAT_VENV`.** Set it to a venv directory (the one containing
  `bin/python`) and the search is skipped. A value with no executable
  `bin/python` is an error, not a silent fall-through to the walk.

`Resources/` needs neither: it is tracked, so every worktree has its own
copy, and the bundle carries `tts_worker.py` internally besides.

First launch of the bundle will prompt for microphone (and speech
recognition) access again — the bundle is a new identity to TCC. Expected,
one-time (see signing, below, for the "per rebuild" caveat).

`swift run SpeechChatApp` still works for quick dev checks — the
`EventLoopWaker` workaround (below) arms itself automatically there and
no-ops inside the bundle.

## Why the bundle exists: the freeze, and how it was solved

The app used to freeze for 12–54 s at a time — transcription stuck, sends
not firing — and the investigation burned through five wrong theories
(cooperative-pool starvation, App Nap, a Darwin background-priority clamp,
GCD timer coalescing, `CFRunLoopWakeUp` poking; full blow-by-blow in
[DEBUGGING-HANDOFF.md](DEBUGGING-HANDOFF.md), rounds 4–8). What finally
cracked it was two observations:

1. Mid-freeze process samples (`sample` triggered by an external watcher
   the moment the engine log went quiet while CPU stayed warm) showed
   **every thread parked** — no deadlock, no work anywhere, the process
   simply asleep.
2. The freeze **ended exactly at user input**, one queued main-actor job
   per event: the user watched transcription advance *one word per press*
   of the Send button.

Conclusion: macOS suppresses the runloop wakeups of an **unbundled GUI
binary** (a bare SwiftPM executable given a window via
`setActivationPolicy`). Timers fire into the void and queued MainActor
jobs wait, because the app is parked in `nextEventMatchingMask` on the
*event port*, which only a real input event wakes. `CFRunLoopWakeUp`
demonstrably does not reach it.

The proof and the interim cure: `EventLoopWaker` posts a synthetic
application-defined `NSEvent` 4×/s while a conversation runs — the same
wake a keypress delivers. This is an established pattern (Firefox wakes
the native macOS loop the same way — Mozilla bug 1690687). It eliminated
the freezes immediately, user-verified.

**Update — the bundle did NOT fix the suppression.** The first bundled
sessions showed the identical signature, now precisely measured by the
tick instrumentation: `tick consumer lag 6.8s (produced but not handled)`,
burst-drained on a keypress. The "bundled apps get normal event-loop
treatment" assumption was falsified, so the waker is **unconditional** —
it runs in every mode while a conversation is active and IS the standing
fix, capping suppression windows at 250ms. Why macOS suppresses even a
bundled, latency-asserted app remains an open question (suspects:
occluded-window App Nap overriding the assertion; the macOS 26 AppKit
UpdateCycle) — academic while the waker runs. The bundle remains
worthwhile anyway: stable TCC identity, sane activation, a real app.

## Signing, TCC, and rebuilds

The script signs the bundle automatically, choosing in order:

1. `$SPEECHCHAT_SIGN_ID` if set;
2. a keychain identity named **"SpeechChat Dev"** if one exists;
3. ad-hoc (`codesign --sign -`) as fallback.

**TCC re-prompts**: mic permission is keyed to the code signature, and an
ad-hoc signature changes on every rebuild — so macOS may re-ask for
microphone access after rebuilds. Fixable without Apple by creating a free
self-signed signing certificate: Keychain Access → Certificate Assistant →
Create a Certificate → name it `SpeechChat Dev`, certificate type **Code
Signing**. The script picks it up by name automatically and the signature
(and TCC grant) then stays stable across rebuilds.

Hardened runtime is deliberately NOT enabled (`--options runtime` would
require entitlements for microphone access; plain signing is correct for a
local dev app). Notarization is only needed for distributing to other
Macs, which this is not.

## Company / managed (MDM) machines

Developed and verified on a personal laptop; a managed company laptop is
**unverified** and may differ:

- **MDM policy** can restrict unsigned/ad-hoc apps or gate microphone
  access via PPPC (Privacy Preferences Policy Control) profiles.
- First checks on such a machine: does the *unbundled* binary
  (`swift run SpeechChatApp`) run and get a mic prompt at all? If yes, the
  bundle almost certainly works too (same trust level, better identity).
  If the mic prompt never appears or is denied without a prompt, it's an
  MDM profile — talk to IT; nothing in this repo can override it.
- A self-signed "SpeechChat Dev" identity (above) is still fine on managed
  machines unless policy explicitly requires notarized/Developer-ID apps.
- The Python venv, MLX models (downloaded to `~/.cache/huggingface`), and
  the `claude` CLI must all exist on that machine too — the app is
  dev-tooling tied to this project checkout, not a portable .app.

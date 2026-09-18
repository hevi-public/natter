# Natter as a .app bundle

> Verified against source: 2026-09-18, commit 6d62112, by Claude (issue #127).

Why, how, and the sharp edges — including everything learned solving the
freeze that forced this. No Xcode project and **no paid Apple developer
licence** are involved at any step.

**`make-app.sh` builds and signs the new bundle before it touches anything
running.** It stages into `dist/.next/Natter.app`, stamps and signs it there,
and only then quits any running Natter (`osascript … quit`, then a `pkill`
fallback) and swaps the staged bundle into place — a failed build or a failed
codesign leaves the working app exactly where it was, and a live dogfooding
session is force-closed only in the seconds right before the swap, never
before (verified in make-app.sh's stage/quit/swap order, 2026-09-18). Never
run it by hand on a machine where the app is being actively used;
`scripts/update-app.sh update` is the sanctioned path there — it confirms
before the quit, reports what landed, and relaunches (CONVENTIONS.md §4,
ADR 0013).

Renamed by PR 8.2 (2026-09-13): the bundle is `dist/Natter.app`, its binary and
`CFBundleExecutable` are `Natter`, the bundle id is `local.natter.app` and the
keychain identity is `Natter Dev`. **A bundle id is a TCC identity**, so the
first launch of the renamed app asks for the microphone, speech recognition and
the Files & Folders permissions again — once. The grants made against
`local.speechtest.app` are not transferable and the old entries stay in System
Settings until removed by hand. `$SPEECHCHAT_SIGN_ID` and the `SpeechChat Dev`
certificate are still honoured for one release (below).

## Build & run

```sh
./make-app.sh              # debug build, stage, sign, quit, swap → dist/Natter.app
./make-app.sh -c release   # release build
./make-app.sh --stage      # build, stamp and sign into dist/.next/Natter.app only — touches nothing under dist/Natter.app
./make-app.sh --install    # quit any running instance, then swap dist/.next/Natter.app into place; refuses if --stage hasn't run
open dist/Natter.app
```

`--stage`/`--install` exist so a caller can put a confirmation between the
build and the quit — `scripts/update-app.sh` is that caller, and is what a
dogfooding machine should run instead of either flag by hand (CONVENTIONS.md
§4, ADR 0013). Plain `./make-app.sh` still runs both phases back to back with
no pause, which is what a fresh clone's first build wants, and it still does
not relaunch the app itself either way — hand-run and loop semantics are
unchanged from before this split.

The bundle **belongs at `dist/` inside the project**: the app finds the
Python venv (`.venv/`) and `Resources/` by walking up five directories
from its own binary, and `dist/Natter.app/Contents/MacOS/` is exactly
within reach of that walk. `tts_worker.py` also rides inside the bundle at
`Contents/Resources/`, which the same walk resolves.

Copying the .app elsewhere no longer breaks local TTS — it stops finding the
checkout's `.venv` and falls back to the one the app manages (below) — but
it does mean a second copy of ~1.1 GB of torch/mlx on disk.

Three things extend that search, all for the venv only:

- **Git worktrees.** `.venv` is gitignored, so a worktree under
  `.claude/worktrees/<name>/` does not have one, and the main clone is three
  levels above the walk's reach. So if a directory along the walk is a
  worktree — its `.git` is a *file* reading `gitdir: <main>/.git/worktrees/<name>`
  — the main clone it names is searched last, after the worktree itself.
  A worktree-local `.venv` still wins if you make one.
- **The app-managed venv** at `~/Library/Application Support/Natter/venv`,
  searched last. This is the one a delivered bundle uses, and the only one
  the app ever writes to — see [Provisioning the venv](#provisioning-the-venv).
- **`NATTER_VENV`** (`SPEECHCHAT_VENV` for one release). Set it to a venv directory (the one containing
  `bin/python`) and the search is skipped. A value with no executable
  `bin/python` is an error, not a silent fall-through to the walk.

`Resources/` needs neither: it is tracked, so every worktree has its own
copy, and the bundle carries `tts_worker.py` internally besides.

First launch of the bundle will prompt for microphone (and speech
recognition) access again — the bundle is a new identity to TCC. Expected,
one-time (see signing, below, for the "per rebuild" caveat).

`swift run NatterApp` still works for quick dev checks — the
`EventLoopWaker` workaround (below) arms itself automatically there and
no-ops inside the bundle.

## Build stamp

Every build writes five custom keys into the *copied* plist at
`dist/.next/Natter.app/Contents/Info.plist`, via `plutil -replace`,
immediately before codesign. `Resources/AppBundle-Info.plist` — the one
tracked in git — stays static; nothing here changes what's committed.

| Key | Value |
|---|---|
| `NatterBuildCommit` | `git rev-parse HEAD`, or `unknown` outside a checkout |
| `NatterBuildDirty` | bool, from `git status --porcelain --untracked-files=no` |
| `NatterBuildBranch` | `git rev-parse --abbrev-ref HEAD` |
| `NatterBuildConfig` | `debug` / `release` |
| `NatterBuildDate` | ISO-8601 UTC |

Read one back with no build and no `jq`:

```sh
/usr/libexec/PlistBuddy -c 'Print :NatterBuildCommit' dist/Natter.app/Contents/Info.plist
```

The write has to land before codesign: the codesign seal covers Info.plist,
so stamping after signing would either fail verification or silently
invalidate the seal. Once signed, the stamp survives the `--install` swap
for free, because a signature is content-based, not path-based.

**This costs no new microphone prompt.** TCC keys its grant to the bundle id
(`local.natter.app`) plus the signing certificate, not to Info.plist's
contents — that is how the designated requirement is built, and it is why
PR 8.2's bundle-id change re-prompted once while a rebuild with the same id
and certificate does not (reasoned from the rename, 2026-09-18; not
separately tested, and the first stamped build on the Air is the check) — so
a plist that changes on every build is
invisible to TCC, *provided* a stable `Natter Dev` certificate exists (see
Signing, below); an ad-hoc signature still re-prompts on every rebuild, for
the reason already given, regardless of the stamp.

`CFBundleVersion` and `CFBundleShortVersionString` are deliberately left
alone — nothing reads either today, and scope discipline (CONVENTIONS.md,
"Scope discipline") says not to touch what the change in front of you
doesn't need. See ADR 0013 for why build identity lives here rather than in
a record kept elsewhere.

## Staying current: `scripts/update-app.sh`

`scripts/update-app.sh` is the sanctioned wrapper around `make-app.sh --stage`
and `make-app.sh --install` (above, and CONVENTIONS.md §4). No arguments
prints status — the installed build's commit, branch and dirty flag read back
from the stamp, and how far it is from `origin/main` — never touching
anything; `update` runs the full fetch/build/confirm/swap/relaunch flow.

**It defaults to `main`, but it does not require it.** Plain `update`
fast-forwards local `main` from `origin/main`, refusing (rather than
resolving anything) if the two have diverged. Two escape hatches, for
dogfooding a feature branch instead:

- `--branch` with no value updates and builds whatever branch is currently
  checked out.
- `--branch <name>` targets that branch by name, but only if it is already
  the one checked out — the script prints the `git switch <name>` command and
  refuses rather than switching a branch on your behalf, the same rule it
  already applies to `main`.

Either way, fast-forward-only still applies, now against that branch's own
upstream rather than `origin/main`. A local-only branch with no upstream
skips the fetch entirely, builds the branch as it sits, and says so — there
is nothing to fast-forward against. `--status` names the branch the
*installed* build came from, so a bundle built off a feature branch is never
misreported as current with `main`.

**The parsing half is Python, and it is tested.** `scripts/update-app.sh` keeps
only the imperative work — git, `make-app.sh`, `pgrep`, `open`, the
confirmation. Everything that could silently lie lives in
`scripts/lib/update_report.py`: classifying merge commits into the landed
PR/issue report, turning a `git rev-list --left-right --count` into a
fast-forward verdict, reading the stamp back, and naming the most recent
conversation. It takes git's *output* as input and never shells out, so
`scripts/test-update-app.py` needs no repository, no network and no build —
which is why CI runs it in the one-second architecture job rather than after
`swift build`. Standard library only, like the other `scripts/*.py`.

**Self-update is refused, for now.** Asking Natter's own Claude to run
`scripts/update-app.sh update` is declined: the script would be a descendant
of the running app's process, so the quit step it performs would kill that
process mid-swap, taking the very session that asked with it. The workaround
is to run it from a Terminal window instead of through the app. This is a
deliberate, revisited-if-it-gets-annoying refusal, not a permanent design
constraint — making it work needs a detached process and somewhere for the
report to land once the asking session is gone, which is its own piece of
work if it's ever wanted. Issue #146 holds that question, including whether
"run it from Terminal" is simply the right permanent answer.

## Provisioning the venv

The setup deliberately does **not** live in `make-app.sh`: whoever receives
the bundle never runs that script, so a build-time install would leave every
copy but the developer's broken. `VenvSetup` (NatterSpeech, since PR 4.1) does it at
runtime instead, the first time a conversation starts on a local voice:

1. `LocalTTS.findPython()` finds nothing → the engine reports
   `.installing(progress)` instead of `.starting`, and blocks the session
   start. It does not quietly substitute the `apple` voice — a voice that
   changes on its own reads as a bug.
2. A toolchain is chosen: `uv` first (from `/opt/homebrew/bin`,
   `/usr/local/bin`, `~/.local/bin`, `~/.cargo/bin`, `~/.pyenv/shims`, then
   `PATH`), otherwise a Python **3.10–3.12**. Candidates are validated by
   *running* them, because a GUI app launched from Finder inherits only
   `/usr/bin:/bin:/usr/sbin:/sbin` and some of what lives in those
   directories is a shim that does not survive that.
3. `uv venv --seed`, then the packages, then `spacy download en_core_web_sm`.
   Progress lines stream into the status capsule; pressing Stop terminates
   the child.

Sharp edges the implementation exists to handle:

- **`/usr/bin/python3` is useless here.** It is 3.9.6 on macOS 26; mlx-audio
  and soundfile need ≥ 3.10 and misaki caps at < 3.13. "There is a python3 on
  the machine" is never sufficient — which is why `uv`, which downloads its
  own CPython, is preferred over any interpreter that happens to be present.
- **`--seed` is load-bearing.** `spacy download` is a pip front end, and
  `uv venv` creates no pip. Without the seed the model never installs, and
  misaki's runtime fallback prints "Download and installation successful"
  while installing nothing — kokoro then raises `E050` on every sentence.
- **Nothing half-built survives.** A failed or cancelled install deletes the
  venv, because a directory with `bin/python` and no packages would be found
  on the next start, skip setup, and fail deep inside the TTS worker instead.
  For the same reason readiness is an import check (`find_spec`), not a
  file-exists check.
- **Only the managed venv is written to.** A checkout's `.venv` or a
  `NATTER_VENV` that is missing packages produces a message with the
  command to run, never a silent mutation of someone else's environment.

### The alternative: shipping the venv inside the bundle

`make-app.sh` could instead build the venv into `Contents/Resources/venv` and
sign it in, making the .app self-contained — no first-run download, no
toolchain needed on the receiving Mac, and TTS that works wherever the bundle
is dragged. It was not taken, and the trade is worth knowing before revisiting:

- The bundle grows from a few MB to **~1.1 GB** (torch and mlx dominate), and
  every rebuild re-copies it.
- venvs are not relocatable by default — `pyvenv.cfg`'s `home`, the shebangs
  in `bin/`, and absolute paths baked into console scripts all point at the
  interpreter that created them. `uv venv --relocatable` plus invoking
  `bin/python` by path (which the app already does) covers most of it, but
  the bundled interpreter itself must also come from somewhere relocatable.
- Signing has to cover thousands of nested Mach-O files. `codesign --deep`
  over that much is slow, and on another Mac an unnotarized bundle carrying
  them is far more likely to be stopped by Gatekeeper than a lone binary is.

Worth doing if the app is ever handed to people who do not have (and should
not have to install) a Python toolchain; the runtime path stays the better
default while the audience is developers.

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

1. `$NATTER_SIGN_ID` if set, else `$SPEECHCHAT_SIGN_ID` (honoured one release);
2. a keychain identity named **"Natter Dev"** if one exists;
3. a keychain identity named **"SpeechChat Dev"** if one exists — the pre-8.2
   name, kept one release and announced when used. Not for convenience: the
   alternative is step 4, and an ad-hoc signature is re-made on every build, so
   every build would cost a fresh round of permission prompts;
4. ad-hoc (`codesign --sign -`) as fallback.

**TCC re-prompts**: mic permission is keyed to the code signature, and an
ad-hoc signature changes on every rebuild — so macOS may re-ask for
microphone access after rebuilds. Fixable without Apple by creating a free
self-signed signing certificate: Keychain Access → Certificate Assistant →
Create a Certificate → name it `Natter Dev`, certificate type **Code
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
  (`swift run NatterApp`) run and get a mic prompt at all? If yes, the
  bundle almost certainly works too (same trust level, better identity).
  If the mic prompt never appears or is denied without a prompt, it's an
  MDM profile — talk to IT; nothing in this repo can override it.
- A self-signed "Natter Dev" identity (above) is still fine on managed
  machines unless policy explicitly requires notarized/Developer-ID apps.
- The Python venv, MLX models (downloaded to `~/.cache/huggingface`), and
  the `claude` CLI must all exist on that machine too — the app is
  dev-tooling tied to this project checkout, not a portable .app.

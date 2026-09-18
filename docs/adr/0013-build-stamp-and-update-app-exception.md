---
status: accepted
date: 2026-09-18
deciders: Hevi, with Claude
---
# 0013. Build identity lives in the bundle's Info.plist; `scripts/update-app.sh` is the sanctioned exception to hand-running `make-app.sh`

## Context

Issue #127 asks for one script to update the dogfooding app, and requirement
5 is that it can say the installed app's commit. Planning it surfaced a fact
that changes the shape of the work: nothing stamps a build with anything.
`Resources/AppBundle-Info.plist` is static, `CFBundleVersion` has been the
literal `1` forever, no build step calls `git rev-parse`, and no Swift reads
`Bundle.main.infoDictionary`. Saying what commit is running means adding that
mechanism, not reading an existing one.

The second question planning raised is who gets to run `make-app.sh` on a
machine where the app is being dogfooded. CONVENTIONS.md has forbidden it
outright since before this issue, because it force-quits any running Natter
to replace the bundle (`osascript … quit`, then `pkill`) — on the owner's
machine that running process is a live session, not a stale one. `update-app.sh`
exists specifically to run that same force-quit-and-replace sequence for the
owner, so the blanket rule and the new script's reason for existing are in
direct tension unless the rule is amended to say which callers are exempt and
why.

A fact that would otherwise complicate both halves is already retired: the
issue's flight-recorder hazard (`verify-typed.sh`/`verify-session.sh` byte-
slicing a recorder a running app also writes to) was closed by PR 8.5's
`scripts/lib/trace.sh`, which gives every probe its own private trace
(CONVENTIONS.md §4/§5). `update-app.sh` runs no probes, so neither the old
hazard nor its fix binds it either way.

## Decision

Two decisions, bundled because one PR delivers both and each justifies the
other:

1. **Build identity is five custom keys in the bundle's own Info.plist**
   (`NatterBuildCommit`, `NatterBuildDirty`, `NatterBuildBranch`,
   `NatterBuildConfig`, `NatterBuildDate`), written by `make-app.sh` into the
   *staged copy* at `dist/.next/Natter.app/Contents/Info.plist` via
   `plutil -replace`, immediately before codesign so the write is covered by
   the seal rather than invalidating it. `Resources/AppBundle-Info.plist`, the
   version tracked in git, stays static. `docs/BUNDLING.md`'s "Build stamp"
   section documents the keys and the `PlistBuddy` read-back.
2. **`scripts/update-app.sh update` is declared the sanctioned exception** to
   "never run `make-app.sh` on a dogfooding machine." It may run
   `make-app.sh --stage` and, after confirming with a human at a terminal,
   `make-app.sh --install` — because it does three things a hand-run
   `make-app.sh` does none of: it confirms before the quit and says what will
   be lost, it reports what PRs and issues landed since the installed stamp,
   and it relaunches. Running `make-app.sh` by hand on such a machine remains
   prohibited; CONVENTIONS.md §4 is amended in this PR to say so explicitly
   rather than leaving the exception implicit. The dev-loop agent is barred
   from running either script, unchanged — `docs/DEV-LOOP.md` and
   `scripts/dev-loop-prompt.md` say so — because issue #87 (the loop's own
   stale-checkout problem) is a different failure on a different machine and
   is explicitly out of scope for #127.

## Alternatives rejected

- **Record the install in Application Support instead of stamping the
  plist** — a small JSON file `update-app.sh` writes naming what it just
  installed. Rejected: such a record describes the *update action*, not the
  artifact, so it goes stale the moment anyone builds by hand — which is
  exactly the case the rule in decision 2 still has to cover. A record that
  cannot describe a hand-run build is useless for the one case that needs
  policing.
- **Bump `CFBundleVersion`/`CFBundleShortVersionString` instead of adding
  custom keys.** Rejected on scope discipline: nothing reads either field
  today, and changing what they mean is a separate decision with its own
  consequences for anything that might later assume they're a release
  version rather than a build counter.
- **Fold `update-app.sh`'s confirm-and-quit into `make-app.sh` itself**,
  removing the need for a separate sanctioned caller. Rejected: `make-app.sh`
  is also what a fresh clone's first build runs (`README.md`'s Quick start),
  where there is nothing running to confirm about and no PR/issue history to
  report — the confirmation, the fetch-and-report, and the relaunch are
  `update-app.sh`'s job precisely because they need a git history and a
  running-process check `make-app.sh` has no reason to carry on every build.
  The two-phase `--stage`/`--install` split is what lets `update-app.sh` sit
  between build and quit without either script re-implementing the other's
  half.
- **Leave the blanket prohibition as it stood and treat `update-app.sh` as an
  unwritten, informally-understood exception.** Rejected per CONVENTIONS.md's
  own rule that a change invalidating a document corrects it in the same
  change: shipping a script whose entire purpose is to do the forbidden thing,
  without amending the rule that forbids it, leaves the rulebook wrong the
  moment the script lands.

## Consequences

- Every build after this PR carries its own provenance, readable with
  `PlistBuddy` and no toolchain. A follow-up issue (filed, not done here) is
  `RecordedEvent.engineStart` carrying the stamp too, so traces become
  self-identifying — that touches Swift, tests and a golden, which this PR
  does not.
- CONVENTIONS.md §4's `make-app.sh` rule is now "never by hand," not a
  blanket ban, and names its one exception; the stale `make-app.sh` line
  reference it used to carry (already wrong before this PR) is dropped in
  favour of naming the phase.
- Rollback to a previous build stays out of scope, as issue #127 says: the
  stamp only ever describes what is currently staged or installed, never a
  history of past installs.
- A machine with no `Natter Dev` certificate still re-prompts for the
  microphone on every ad-hoc rebuild, stamp or no stamp — the stamp changes
  nothing about signing identity, only about what the plist says once signed.

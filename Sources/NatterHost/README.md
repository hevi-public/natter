# NatterHost

> Verified against source: 2026-09-24, branch `claude/gpui-sidebar` (ADR 0015, ADR 0016), by Claude

## Purpose

The engine process a second frontend drives. `.build/debug/NatterHost` runs
headless (no window, no NSApplication) and speaks `NatterHostProtocol` over
anonymous pipes. It hosts the SwiftUI app's own `AppModel` (`NatterAppModel`,
ADR 0016): the conversation list, preferences, titling, the engine swap on
select, and "always allow" rules from the same `PermissionRuleStore`. Where
the app has views, this has a frame writer, and the model's stem and waker
hooks are left at their no-ops. ADR 0015 is the reasoning.

*History:* v0 (the first commit of ADR 0015) hosted one bare `VoiceSession`,
composed the way `natter chat` does, with no conversation list. v1 hosts
`AppModel` and speaks protocol version 2.

What leaves the host:

- A `view` from the selected conversation's view model: its `lastAppliedSeq`,
  `lastAppliedEmittedAt` and published fields, plus the selected
  conversation's id.
- A `sidebar` from `sortedConversations` and the selection.

Both are rebuilt one main-queue turn after anything they read announces a
change, because `@Published` fires in `willSet`. `engineGen` bumps whenever
the model publishes a new view model, i.e. a new engine.

A selection or membership change sends the sidebar at once. A title or
time change is throttled to one every 0.5 s: the transcript sink bumps
`updatedAt` on every streamed word.

One host per data directory: `DataDirectoryLock` holds an `flock` on
`.natter-host.lock` beside `conversations.json`, and a second host exits 75.

Startup, in order:

1. **`ProtocolChannel.claim()`** moves the protocol off fds 0 and 1 to
   close-on-exec copies, then points fd 0 at `/dev/null` and fd 1 at stderr.
   Library prints and child processes can then never corrupt the stream.
2. **`SIGPIPE` is ignored**, so a dead frontend surfaces as a failed write,
   which shuts down cleanly.
3. **The data-directory lock is taken** (above).
4. **`hello` goes out first**, then the sidebar and a seed view (H9: the
   seeded view model already holds the restored transcript), then views and
   sidebars as they change. Views are newest-wins, at most one every 1/60 s.
   The writer runs on its own thread (`FrameWriter`), so a frontend that
   stops reading blocks only that thread.
5. **Commands** are read on another thread and handled in arrival order.
   They are the model's methods (`start`, `stop`, `newConversation`,
   `select`, `setBargeIn`) or the current engine's control calls.

**Shutdown** is the app's quit, minus AppKit. Stdin EOF, a failed write or
`shutdown` all run it:

1. flush the store and stop the side machinery;
2. race `shutdownForTermination` against 3 s (it stops the engine, which
   refuses every parked ask);
3. flush again, write `exited`, and exit.

**Flags**, with `natter chat`'s spellings and values:

- `--workspace`, `--model`, `--capability` are the base new conversations
  start from.
- `--mic`, `--barge-in`, `--engine`, `--voice`, `--cues` are applied to the
  host's preferences at startup, the way the settings sheet's Apply would
  (ADR 0011).
- `--headless` runs over null devices.

There is no `--resume`: each conversation carries its own session id. A frontend points the stores and traces elsewhere
with `NATTER_CONVERSATIONS_FILE`, `NATTER_PREFERENCES_FILE`,
`NATTER_PERMISSIONS_FILE`, `NATTER_DEBUG_LOG` and `NATTER_EVENT_LOG`.

## Public surface

Not a library; nothing here is `public`. Internally: `HostMain`,
`HostOptions`, `HostSession`, `ProtocolChannel`, `CommandReader`,
`FrameWriter`.

## What it must never depend on

Its edges are listed in `architecture/modules.json`: `NatterComposition`,
`NatterHostProtocol`, `NatterProtocol`, `NatterClient`, `NatterApprovals`,
`NatterSpeech`, `NatterSupport`, `NatterAppModel`. That is a subset of
`natter`'s, plus the host protocol and the app model. No UI framework, which
is the point. It is one of the targets
allowed `unsafeFlags`, for the same Info.plist embedding as the CLI.

## Events it emits

None of its own. The engine records exactly what it records under
`natter chat`. The host adds no `.raw` lines; its diagnostics go to stderr.

## Tests that cover it

- `scripts/verify-host.sh`, headless with a real `claude`:
  - a typed turn to a completed reply and `exited(shutdown)`;
  - an approval ask left unanswered when the command pipe closes, which must
    reach `engine.stop` with no decision given, no tool run, and
    `exited(inputClosed)`;
  - since v1, a new conversation, switching back, and a relaunch on the same
    stores listing both.
- The refusal that `stop()` performs is pinned by
  `NatterCompositionTests/StopRefusesParkedAskTests`. The trace cannot show it
  (see Open hazards).
- The protocol itself is `NatterHostProtocolTests`.

## Open hazards

- `VoiceSession.stopInternal()` closes the flight recorder before
  `denyPendingApprovals`, so a teardown refusal never reaches a trace
  (verified 2026-09-24). Pre-existing; noted in ADR 0015, not changed.
- The process is not an app bundle. Microphone, speech-recognition and
  Files & Folders permission is attributed to whichever app launched the
  process chain: the terminal under `cargo run`, the frontend's bundle once
  there is one. Not yet verified live with a microphone.

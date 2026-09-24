# NatterHost

> Verified against source: 2026-09-24, branch `claude/teardown-deny-all-recorded` on `claude/gpui-host-protocol` @ e22fa27 (natter#181), by Claude

## Purpose

The engine process a second frontend drives. `.build/debug/NatterHost` hosts
one `VoiceSession` headless (no window, no NSApplication) and speaks
`NatterHostProtocol` over anonymous pipes. It composes what `natter chat`
composes: the real engine, the real `claude`, and "always allow" rules from
the same `PermissionRuleStore`. Where the CLI has a terminal renderer, this
has a frame writer. ADR 0015 is the reasoning.

v0 serves one conversation for the life of the process: no list, no settings.
Hosting `AppModel` instead comes later and needs `AppModel` out of the
`NatterApp` executable first.

Startup, in order:

1. **`ProtocolChannel.claim()`** moves the protocol off fds 0 and 1 to
   close-on-exec copies, then points fd 0 at `/dev/null` and fd 1 at stderr.
   Library prints and child processes can then never corrupt the stream.
2. **`SIGPIPE` is ignored**, so a dead frontend surfaces as a failed write,
   which shuts down cleanly.
3. **`hello` goes out first**, then a seed view (H9), then one view per
   engine snapshot, newest-wins, at most one every 1/60 s. The writer runs on
   its own thread (`FrameWriter`), so a frontend that stops reading blocks
   only that thread.
4. **Commands** are read on another thread and handled in arrival order.

Shutdown: stdin EOF, a failed write or `shutdown` all run `VoiceSession.stop()`,
which refuses every parked ask. The host then writes `exited` and exits, all
within 3 s.

Flags: `--workspace`, `--model`, `--resume`, `--mic`, `--barge-in`, `--engine`,
`--voice`, `--capability`, `--cues`, `--headless`. The spellings and values
are `natter chat`'s. A frontend points the stores and traces elsewhere
with `NATTER_CONVERSATIONS_FILE`, `NATTER_PREFERENCES_FILE`,
`NATTER_PERMISSIONS_FILE`, `NATTER_DEBUG_LOG` and `NATTER_EVENT_LOG`.

## Public surface

Not a library; nothing here is `public`. Internally: `HostMain`,
`HostOptions`, `HostSession`, `ProtocolChannel`, `CommandReader`,
`FrameWriter`.

## What it must never depend on

Its edges are listed in `architecture/modules.json`: `NatterComposition`,
`NatterHostProtocol`, `NatterProtocol`, `NatterClient`, `NatterApprovals`,
`NatterSpeech`, `NatterSupport`. They are a subset of `natter`'s plus the
host protocol. No UI framework, which is the point. It is one of the targets
allowed `unsafeFlags`, for the same Info.plist embedding as the CLI.

## Events it emits

None of its own. The engine records exactly what it records under
`natter chat`. The host adds no `.raw` lines; its diagnostics go to stderr.

## Tests that cover it

- `scripts/verify-host.sh`, headless with a real `claude`:
  - a typed turn to a completed reply and `exited(shutdown)`;
  - an approval ask left unanswered when the command pipe closes, which must
    reach `engine.stop`, record `perm deny-all (engine stop) n=1`, and end in
    `exited(inputClosed)` with no decision given and no tool run.
- The refusal that `stop()` performs, and that it is recorded, is pinned by
  `NatterCompositionTests/StopRefusesParkedAskTests`.
- The protocol itself is `NatterHostProtocolTests`.

## Open hazards

- (Resolved 2026-09-24, natter#181.) `VoiceSession.stopInternal()` used to
  close the flight recorder before `denyPendingApprovals`, so a teardown
  refusal never reached a trace. It now closes the recorder last, and
  `verify-host.sh eof` checks the line.
- The process is not an app bundle. Microphone, speech-recognition and
  Files & Folders permission is attributed to whichever app launched the
  process chain: the terminal under `cargo run`, the frontend's bundle once
  there is one. Not yet verified live with a microphone.

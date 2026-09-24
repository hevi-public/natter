# NatterHostProtocol

> Verified against source: 2026-09-24, branch `claude/gpui-sidebar` (ADR 0015, ADR 0016), by Claude

## Purpose

The device-local protocol between `NatterHost` and a frontend in another
process: the Rust/GPUI app under `gpui/`, and `scripts/host_driver.py`. It is
one JSON value per line over the host's stdin and stdout pipes.
`HostMessage` goes out (`hello`, `view`, `sidebar`, `exited`); `HostCommand`
comes in (the SwiftUI app's controls, `newConversation`, `select`, `resync`
and `shutdown`). ADR 0015 is the reasoning.

`HostProtocolVersion` is 2 since the host began serving `AppModel`. Version 2
added `sidebar`, `newConversation`/`select` and `ViewFrame.conversationID`. A
version-1 frontend cannot decode `sidebar`.

This is **not** the wire. It carries audio-holder facts (mic open, partial
transcript) that ADR 0001 keeps off `NatterProtocol`, so it never goes on a
network socket.

`ViewFrameComposer` fills in each frame's transcript as a tail patch against
the transcript last *written*, not the last produced. That keeps
newest-wins dropping of frames safe.

## Public surface

- `HostMessage`, `HostHello`, `ViewFrame`, `ApprovalCard`, `TranscriptPatch`,
  `Sidebar`, `ConversationSummary`, `HostExit`
- `HostCommand`
- `HostCodec` (`WireCodec`'s settings, line-framed)
- `ViewFrameComposer`
- `HostProtocolVersion`

## What it must never depend on

Anything but `NatterProtocol` (`architecture/modules.json`). Payloads reuse
NatterProtocol's value types (`ChatStatus`, `ChatTurn`, `MicMode`,
`BargeInMode`, `PermissionDecision`), so both protocols speak one JSON
dialect.

Anything that needs a server or client module arrives here as plain values
that the host computes: the approval card's wording, the view state. No server
or client module may import this one.

## Events it emits

None; it holds no recorder.

## Tests that cover it

`Tests/NatterHostProtocolTests`:

- `HostProtocolFixtureTests`: one JSON fixture per message and command case,
  and every `ChatStatus`, in `Fixtures/host-protocol/`. It checks that each
  file is byte-exact, round-trips through `HostCodec`, and that the compact
  line form matches. The suite fails when a case has no fixture or a fixture
  file has no case. Regenerate with `NATTER_UPDATE_GOLDENS=1`.
- `ViewFrameComposerTests`: the patch rules, and the property that patches
  applied in order reproduce the newest transcript however many states were
  skipped. That is checked over every order-preserving subset of a scripted
  conversation.

`gpui/natter-host-proto`'s cargo tests decode the same fixture files.

## Open hazards

None carded. A frontend that orders frames by `seq` alone would misorder them
across engines, because `seq` restarts for every engine. `ViewFrame.engineGen`
exists for this, and ADR 0015 §6 states the rule.

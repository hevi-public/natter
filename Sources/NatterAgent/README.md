# NatterAgent

> Verified against source: 2026-09-13, commit cf544c7, by Claude (PR 8.4)

## Purpose

Everything about running `claude -p` as a subprocess and turning its
`stream-json` output into typed events: `ClaudeCLIHarness` (the launch spec →
argv construction, the process lifecycle, `parse(line:into:)` as a pure static
function over one stream-json line), `HarnessEvent`/`HarnessKind`/
`HarnessCapabilities`/`HarnessLaunchSpec`, `LineSplitter` (buffering partial
lines off a pipe), `ClaudePermissionRequest` (the `can_use_tool` payload the
harness reports), `ChatTitler` (asking the model for a short conversation
title) and `ClaudeOneShot`/`OneShotModel` (single-turn, non-streaming calls —
`natter narrate`'s on-device-narrator fallback path). This is the module that
owns the one `restrictionArguments`-style security surface tested outside the
approval path proper: the launch-spec → argv golden.

## Public surface

`AgentHarness`/`AgentHarnessFactory`, `ClaudeCLIHarness`/
`ClaudeCLIHarnessFactory`, `HarnessEvent`, `HarnessKind`, `HarnessCapabilities`,
`HarnessLaunchSpec`, `ClaudePermissionRequest`, `LineSplitter`, `ChatTitler`,
`ClaudeOneShot`, `OneShotModel`.

## What it must never depend on

Only the three shared leaves (`NatterSupport`, `NatterProtocol`, `NatterTrace`)
— `architecture/modules.json`'s `shared` group. It must not depend on
`NatterApprovals` or `NatterConversation`, even though both sit "beside" it in
the server layer: the harness only reports what the subprocess said, it does
not decide what to do about a tool ask or a conversation transition.

## Events it emits

No typed `EventKind`; the `clde ready`/`clde blockDone`/`clde tool`/
`clde turnDone`/`clde FAILED` prose family is written by the *caller*
(`NatterComposition/VoiceSession.swift`) from `HarnessEvent` values this
module produces, not by this module itself.

## Tests that cover it

`Tests/NatterAgentTests`: `ClaudeCLIHarnessParseTests` (the moved `parse(line:)`
fixtures), `RestrictionArgumentsTests` (the security goldens),
`LaunchArgumentsTests` (launch-spec → argv), `LineSplitterTests`,
`HarnessLifecycleTests` (process lifecycle against a stand-in subprocess),
`ChatTitlerTests`.

## Open hazards

None carded yet against this module. `RestrictionArgumentsTests` is the
nearest candidate for a future card (a security-relevant golden), but it is
already `.security`-tagged and gate-blocking on its own terms
(CONVENTIONS.md §6), so a card would restate rather than add information.

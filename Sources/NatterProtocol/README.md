# NatterProtocol

> Verified against source: 2026-09-13, commit cf544c7, by Claude (PR 8.4)

## Purpose

The wire contract between server and client, plus every identity newtype and
persisted-decision enum both sides need. This is the module ADR 0001 exists
for: the protocol carries text and events, never audio, and both `NatterServer`
and `NatterClient` build their vocabulary on top of what is declared here —
`ServerMessage`/`ClientMessage` (each case with a pinned JSON fixture),
`ClientEnvelope`/`ServerEnvelope`/`Ack` (idempotency), `Lease`-family types
(one holder, refuse-without-takeover, takeover, expiry, renew), `Projection`
(the fold both a live session and a replay-from-snapshot must agree on), and
`ConversationConfig`/`ChatTurn`/`ChatStatus`. Since PR 6.3 it also owns the
`InProcessLink`/`InProcessListener` transport (ADR 0003: in-process first,
network later) and, since the same PR, depends on `NatterSupport` for
`ApprovalVoiceAnswer` so the mapping onto `PermissionDecision` sits next to
the type it produces.

## Public surface

Wire envelopes/transport: `ClientEnvelope`, `ServerEnvelope`, `Ack`,
`ClientMessage`, `ServerMessage`, `ClientTransport`/`ServerConnection`/
`ServerListener`, `InProcessLink`/`InProcessListener`/`InProcessClientTransport`/
`InProcessServerConnection`/`SynchronousInProcessLink`, `WireCodec`.
Identity newtypes: `ClientID`, `ConversationID`, `ConnectionID`, `ExchangeID`,
`MessageID`, `Seq`/`SessionSeq`, `ApprovalID`, `ArtifactID`, `LeaseToken`.
Domain types: `ConversationConfig`, `ChatTurn`, `ChatStatus`/`ConversationPhase`,
`ConversationSnapshot`/`TranscriptEntry`, `Projection`, `PermissionAsk`,
`PermissionDecision`/`DecisionVia`, `ApprovalRequest`/`ApprovalDecision`/
`ApprovalResolved`, `EngineFailure`/`FailureReason`, `CapabilityLevel`,
`BargeInMode`, `MicMode`, `SpeechType`, `Utterance`, `ReplyDelta`, `Notice`,
`ToolActivity`, `TurnOutcome`/`TurnState`/`TurnStateChange`, `Interrupt`/
`WithdrawReason`, `HarnessInfo`, `InstallProgress`, `Artifact`,
`ExchangeAccepted`, `PromptOverrides`, `Subscribe`, `LeaseClaim`/`LeaseGrant`/
`LeaseRevoked`/`LeaseHolder`, `ClientRole`, `ConnectionState`, `StateCore`.

## What it must never depend on

Only `NatterSupport` (`architecture/modules.json`). In particular it may not
depend on `NatterAgent`, `NatterApprovals`, `NatterConversation` or any
client-side module — the protocol is the thing both a server module and a
client module import, so it cannot itself take a side.

## Events it emits

None directly — it defines the message and decision *types* other modules'
trace lines are built from, but does not hold a recorder.

## Tests that cover it

`Tests/NatterProtocolTests`: Codable round trips for every wire type and
identity newtype (`IdentityNewtypeTests`, `ChatTurnCodableTests`,
`PermissionAskCodableTests`, `PermissionDecisionCodableTests`,
`EngineFailureCodableTests`, `ChatStatusCodableTests`/`ChatStatusPredicateTests`,
`BargeInModeCodableTests`, `CapabilityLevelCodableTests`, `MicModeCodableTests`,
`SpeechTypeCodableTests`, `InstallProgressCodableTests`,
`ConversationMessagesCodableTests`), `SeqOrderingTests`, plus the wire-golden
tests in `NatterServerTests`/`NatterClientTests` that round-trip every
envelope through `InProcessLink`.

## Open hazards

None carded against this module directly; `PermissionDecision`'s persisted
raw values are pinned by the Codable tests above rather than an invariant
card, since a wrong raw value is a decode failure, not a subtler property.

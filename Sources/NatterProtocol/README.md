# NatterProtocol

> Verified against source: 2026-09-24, commit a3944ba, by Claude (natter#167; rebased 2026-09-26 onto natter#178's `Ack.Result.duplicate` removal); ADR 0017 file-edit notes re-verified 2026-09-27 against f2c469f by Claude; display-channel notes added 2026-09-28 over 343abb9 by Claude (natter#202 phase A); restamped 2026-09-28 over bac1aae by Claude (phase B: DisplayCommandResult, unused, removed; DisplayRequest is what ServerMessage.display actually carries); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); natter#206 phase B notes added and restamped 2026-10-03 over a295276 by Claude (`JSONValue`, the canvas `show`); natter#214 note added and restamped 2026-10-03 over 3a7f0e3 by Claude (`CanvasTemplateName.diff`, `isAgentSelectable`); natter#205 notes added and restamped 2026-10-03 over 81ae0e1 by Claude (`ReadScope`, `showFile`, `step`, `code`); natter#215 notes added and restamped 2026-10-03 over 208e9d8 by Claude (`CanvasTemplateName` gains `graph`, `chart`, `timeline`; `CanvasDataLimits`); natter#223 notes added and restamped 2026-10-03 over 864e000 by Claude (`ReadScope.DenyList`); natter#243/#245 notes added and restamped 2026-10-09 over 72a1d02 by Claude (`TurnOrigin`, `ChatTurn.origin`/`createdAt`, the same two fields on `TranscriptEntry`, `ExchangeAccepted.origin`); ADR 0023 notes added and restamped 2026-12-02 over 1a10302 by Claude (GitHub Copilot CLI as a second harness); per-agent rules, the `rm` refusal and no Full agent for Copilot added and restamped 2026-12-02 over 524d0fc by Claude (ADR 0023 decisions 5 and 8, owner decisions of that day); agent-wording notes added and restamped 2026-12-02 over e75a7ef by Claude (user-visible text names the agent that is answering; `swift build`, the new tests and a mutation check of them ran, nothing was rendered and the app was not launched)

## Purpose

The wire contract between server and client, plus every identity newtype and
persisted-decision enum both sides need. This is the module ADR 0001 exists
for: the protocol carries text and events, never audio, and both `NatterServer`
and `NatterClient` build their vocabulary on top of what is declared here —
`ServerMessage`/`ClientMessage` (each case with a pinned JSON fixture),
`ClientEnvelope`/`ServerEnvelope`/`Ack`, `Lease`-family types (one holder,
refuse-without-takeover, takeover, expiry), `Projection` (the fold both a live
session and a replay-from-snapshot must agree on), and
`ConversationConfig`/`ChatTurn`/`ChatStatus`. It depends on `NatterSupport` for
`ApprovalVoiceAnswer` so the mapping onto `PermissionDecision` sits next to
the type it produces.

*As implemented 2026-09-17:* the async `ClientTransport`/`ServerConnection`/
`ServerListener` transport family PR 6.2 added is gone — it never had a second
conformer and nothing outside its own tests reached it through the protocol
type. `SynchronousInProcessLink` (PR 6.3) is what the in-process app actually
runs; see ADR 0003's "As implemented" entry and `Transport.swift`'s header.
Idempotency (`IdempotencyCache`, `Ack.Result.duplicate`) is also gone — see
`NatterServer/README.md`.

*Corrected 2026-09-24:* the sentence above was only half true until now.
Commit 1bd13cf removed the cache and the server's guard, but never touched
`Envelopes.swift`, so `Ack.Result.duplicate` stayed declared with a doc
comment promising "nothing is executed again" — which the server no longer
does. Nothing produced it (verified with `grep -rn`, 2026-09-24). The case
is now removed, finishing the owner's 2026-09-17 decision recorded in #137.
Strictly this is a wire change: a peer that decodes `{"duplicate":{}}` would
now fail. But no peer ever sent it, and no fixture pinned it — the only
`Ack` fixture in `ConversationMessagesCodableTests` is `.rejected` — so no
fixture bytes changed.

*As implemented 2026-09-19 (natter#136):* `PermissionAsk.mcpParts(of:)` — the
one place the `mcp__<server>__<tool>` name shape is asserted — moved here from
the phrasing extension in `NatterApprovals`. Both a server module that reads
Claude's control protocol (`NatterAgent`) and one that phrases the
announcement (`NatterApprovals`) have to ask the same question, and they may
not import each other.

*As implemented 2026-09-22 (natter#103, ADR 0014):* `Projection` folds one
assistant row per content block — opened by the first non-empty `replyDelta`,
sealed by `replyBlockDone`/`toolActivity`/`notice`/`turnState(.done)`/
`exchangeAccepted`; `turnState(.streaming)` opens nothing — and derives the
open row and the exchange in flight from a snapshot's rows. No message, field
or fixture changed; `replyBlockDone` gained that meaning and is emitted only
inside the reducer's speech-epoch guard.

*As implemented 2026-09-24 (natter#167):* `ToolActivity` gained `summary`, the
approval describer's words for the call, computed by the server's reducer. This
module cannot see the describer (it lives in `NatterApprovals`), so the fold
copies the text and never derives it. `ToolActivity.transcriptText` is the one
spelling of the row (`[<summary>…]`) for both sides. The field is a wire
change: `ConversationMessagesCodableTests` pins the new JSON and
`wire-transitions.golden` gained the one line.

*As implemented 2026-09-27 (ADR 0017, natter#190):* `FileEdit` is the wire form of a file change the agent asked for: the tool_use id, the path, and one `old → new` replacement per edit, with a Write as a replacement from empty text. `ToolActivity.fileEdit` carries it, and it is nil for every other tool. When it is nil the message encodes exactly as before, because the optional key is omitted. `Projection.fileEdits` folds the edits, oldest first and once per id, and deliberately keeps them outside `State`. `ConversationSnapshot` does not carry them, so a client that caught up by snapshot has none of the earlier ones, and the snapshot-fallback equivalence is unaffected. `Projection.Change.fileEdits` reports an addition.

*As implemented 2026-09-28 (ADR 0018, natter#202 phase A):* `DisplayCommand.swift` adds the agent-driven display channel's wire vocabulary — `PanelID`, `DisplayCommand` (one case, `showDiff`, this phase), and the `DisplayMCP` server/tool-name constants — and `ServerMessage` gains a `display(PanelID, DisplayCommand)` case. No producer builds one yet: this phase wires the channel from the agent to `NatterDisplay`'s socket server only, not into the conversation reducer, so `Projection.apply` folds the case as a no-op (`// natter#202 phase B` marks the spot) and every codec/transport test that must handle every `ServerMessage` case gained a fixture. Every other message's encoding is unchanged.

*As implemented 2026-09-28 (ADR 0018, natter#202 phase B):* `DisplayRequest`
(panel + command) is `Projection.displayRequest`'s payload — the fold's own
name for what `ServerMessage.display` carries. `SessionServer.showDisplay`
(`NatterServer`) is the case's one producer. The phase-A type
`DisplayCommandResult` was speculative and never used by anything; removed
rather than kept as an unused public type (the socket's own
success/failure shape, `NatterDisplay.DisplayResponse`, was already a
better fit and existed since phase A).

*As implemented 2026-09-28 (natter#204):* `DisplayCommand.showDiff` gains an
optional `lines: LineRange?` — a presentation step's new-file range, with
its file, as one command, because the client keeps only the latest
display request. An absent range encodes exactly as before and an old
message decodes with nil. `LineRange` is 1-based and valid by construction
(`init?(parsing:)` accepts only `"12"` or `"12-18"`, and decoding refuses
what the parser would). `DisplayMCP` gains `presentToolName` and
`qualifiedName(_:)` (`mcp__natter-display__<tool>`, the form the system
prompt names the tools by). `SpeechType.swift` gains `SpeechID`, the
identity of one TTS request: here rather than in NatterSpeech because the
presentation scheduler in NatterDisplay matches on it. It is not on the
wire.

*As implemented 2026-10-03 (natter#206 phase B, ADR 0019 items 6 and 8):*
`JSONValue` is the one JSON type on the display wire and the canvas bridge;
it moved here from NatterCanvas (`CanvasJSON`) so the MCP helper, the
socket, the replay ring and the canvas share it. `DisplayCanvas.swift` holds
what NatterDisplay must check before a `show` reaches the app and cannot get
from NatterCanvas: `CanvasTemplateName` (closed; `markdown` only, each case
with its data description and required string keys), `DisplayLimits` (240
KiB data, 80-character title, 8 panels) and the canvas panel-name alphabet
(1–64 of `[A-Za-z0-9_.-]`, no leading dot; `changes` is not a canvas panel).
`DisplayCommand.show(template:data:title:)` renders data with a template in a
panel of its own; `showElided(template:title:)` is what the replay ring
leaves when it drops a show's data. Both are pinned in
`DisplayShowCodableTests`. Every older message encodes as before.

*Added 2026-10-03 (natter#214):* `CanvasTemplateName` gains `diff`, the
Workspace tab's template, and `isAgentSelectable` (an exhaustive switch, so
each new case decides). `diff` is not selectable: it renders natter's own
git read (ADR 0019 item 8), so NatterDisplay's `ShowCall.validate` refuses
it and the `show` tool lists only `agentSelectable`. Its `requiredStringKeys`
is `["json"]` and its data description says it is not available to show.
The "`markdown` only" above was true until this change.

*As implemented 2026-10-03 (natter#205, ADR 0018 item 8):* `ReadScope.swift`
holds what a conversation may read, for both sides that enforce it.
`ReadScope.denyPaths` is the private-folder computation, moved unchanged
from `ClaudeCLIHarness.restrictionArguments`, which calls it. `resolve` is
natter's read for the display: `realpath`, strictly inside the resolved
workspace, neither the requested nor the resolved path at or under a deny
path (in its own spelling or resolved), and a regular file.
`permitsResolved` is the same rule for an already-resolved path, used to
re-check the opened file. Every refusal is one value with one message
(`refusalMessage`), so a refusal never says whether a file exists. It lives
here, beside `ConversationConfig.privateFolders`, because NatterAgent and
every module that serves the display reach this module and may not import
each other; NatterSupport, the other leaf, holds primitives with no notion
of a conversation. Carded as `INV-DISPLAY-read-never-wider-than-agent`.
`DisplayCommand` gains `showFile(path:lines:)` (the panel beside it, like
`show`'s) and `step(panel:focus:)`, a `present` step for a canvas panel,
with the panel inside the command so the scheduler's repeat rule compares
it. `CanvasTemplateName` gains `code`, not agent-selectable.
`DisplayLimits` gains `maxStepFocusBytes` (4 KiB) and `maxFilePathBytes`
(1024), and `DisplayMCP` gains `showFileToolName`. Every older message
encodes as before.

*As implemented 2026-10-03 (natter#215, ADR 0019 item 3):* `CanvasTemplateName`
gains `graph`, `chart` and `timeline`, all agent-selectable, each with its
`defaultTitle` and its `dataDescription`, the data shape and limits as the `show`
tool's description states them to the model. Their `requiredStringKeys` are
empty: their shapes are richer than string keys, and NatterDisplay's
`ShowDataShape` checks them.
`CanvasDataLimits` (a new file) is the one list of the counts the d3 templates
accept (200 nodes, 800 edges, 8 series of 1,000 points, 1,000 events); the
description, the shape check and the templates' own JavaScript state them, and
`CanvasShapeAgreementTests` (NatterCompositionTests) compares the JavaScript's
with these. No older message changes: a `show` for a new template is the same
`DisplayCommand.show`, with the template's name as its wire form.

*As implemented 2026-10-09 (natter#243, natter#245):* a turn now says where it came from and when it was made. `TurnOrigin` (`typed`, `spoken`) and `ChatTurn.origin` mark a user turn; `ChatTurn.createdAt` is every turn's creation time. Both are optional `let`s, so nothing that grows or seals a row can change them, and both are absent from the encoding when nil. `TranscriptEntry` (the row a snapshot carries and the fold keeps) has the same two fields, and `ExchangeAccepted` gains `origin`, the one new field on a message. `Utterance.Source.origin` is the mapping (`voice` is `spoken`), exhaustive; a turn made of recognised speech plus a typed line is `.typed`, because the client sends it as a typed utterance. `Projection.apply(_:at:)` takes the envelope's `at`: a row the fold appends is stamped with it, and `apply(_ envelope:)` passes it. That is the whole of the wire change for `createdAt`: every row the server appends is appended with the same `now` it broadcasts the row's message with (`reduce` → `publish` → `broadcast`; `SessionServer.postNotice`), so `replyDelta`, `toolActivity` and `notice` carry nothing new.

*Compatibility, natter#243/#245:* there is no version to negotiate (`NatterProtocolModule.version` has no reader; verified with `grep`, 2026-10-09), so the rule is the one every field since `ToolActivity.fileEdit` has followed: optional, absent when nil, and an old message decodes with nil. Every existing fixture keeps its bytes (`ConversationMessagesCodableTests` is unchanged, as are the wire goldens and the persistence goldens); the new forms are pinned in `TurnProvenanceCodableTests`. A value of `origin` this build does not know decodes as nil rather than throwing: `ChatStore.load()` answers a file that does not decode with an empty list, and the next save writes that list over the file, so a newer build's third origin must cost the label and nothing else (`ConversationConfig.init(from:)` does the same for `capability`). It is one overload of `decodeIfPresent` for `TurnOrigin`, picked by the synthesized decoder of each type that holds the field; `TurnProvenanceCodableTests` has a case for each of the three. A wrongly typed value still throws.

*A row's time is a whole second, rounded down.* This is the one place the reading is not kept as it was: `ChatTurn.init` and `TranscriptEntry.init` cut `createdAt` to whole seconds since 1970. Measured 2026-10-09 on this machine (Swift 6.4): 9,952 of 20,000 `Date()` readings came back from the wire's `secondsSince1970` 1.19e-7 s different (a `Date` keeps a finer-grained reference-date value than the 1970-based number the codec writes, and a reading that is an odd multiple of it cannot be written back); the store's `.iso8601` drops the fraction altogether; a whole second survives both, and the server's cut of `now` and the fold's cut of the decoded envelope time agreed on all of 100,000 readings (real-clock and non-dyadic `ManualClock`). Kept exactly, a row's time would have differed between the server's copy and the client's by the codec, and between memory and disk by the store, which breaks three equality checks: `Projection.apply(.snapshot)`'s recognition of the rows it already holds (it would re-identify them, and the app would rewrite the stored conversation and bump `updatedAt`), the DEBUG `app projection mismatch` comparison, and the replay scenarios' assertion that it is silent. The cost is that `createdAt` equals the injected clock only to the second; a hover needs no more. Rejected: keeping the exact reading and comparing within a tolerance (two places to remember it, and memory would still differ from disk); carrying a time on every message (`replyDelta`, `notice` and `toolActivity` would each change a pinned fixture).

*As implemented 2026-12-02 (ADR 0023):* `HarnessKind` (`claudeCLI`,
`copilotCLI`, with a `displayName` and the CLI's `argumentName`) lives here
now, moved from `NatterAgent`, because `ConversationConfig` gained
`harness: HarnessKind?`. nil means Claude Code and is what a record written
before the field decodes to; an unknown raw value also decodes to nil, so a
harness a later build adds costs the field and not the conversation.
`resolvedHarness` is the non-optional read. `DisplayMCP.qualifiedName(_:for:)`
gives a display tool's name as a harness's model is told it:
`mcp__natter-display__<tool>` for Claude, `natter-display-<tool>` for Copilot
(checked against Copilot CLI 1.0.119 with the real helper, 2026-12-02).

*As implemented 2026-12-02, later the same day (owner decision):*
`HarnessKind.capabilityLevels` says which levels an agent offers (Copilot:
Ask for everything and Edit workspace, no Full agent) and `clamped(_:)`
narrows a level the agent does not offer; it never widens.
`HarnessSelectionTests.copilotHasNoFullAgent`.

*As implemented 2026-12-02 (agent wording, stacked on natter#275):*
`HarnessKind.shortName` is the one word a sentence about the agent uses
("Claude", "Copilot"), where `displayName` is the product name a menu row
shows ("Claude Code", "GitHub Copilot"). `HarnessKindShortNameTests`.

## Public surface

Wire envelopes/transport: `ClientEnvelope`, `ServerEnvelope`, `Ack`,
`ClientMessage`, `ServerMessage`, `InProcessLink`/`SynchronousInProcessLink`,
`WireCodec`.
Identity newtypes: `ClientID`, `ConversationID`, `ExchangeID`,
`MessageID`, `Seq`/`SessionSeq`, `ApprovalID`, `LeaseToken`.
Domain types: `ConversationConfig`, `ChatTurn`, `TurnOrigin`, `ChatStatus`/`ConversationPhase`,
`ConversationSnapshot`/`TranscriptEntry`, `Projection`, `PermissionAsk`,
`PermissionDecision`/`DecisionVia`, `ApprovalRequest`/`ApprovalDecision`/
`ApprovalResolved`, `EngineFailure`/`FailureReason`, `CapabilityLevel`,
`BargeInMode`, `MicMode`, `SpeechType`, `Utterance`, `ReplyDelta`, `Notice`,
`ToolActivity`, `TurnOutcome`/`TurnState`/`TurnStateChange`, `Interrupt`/
`WithdrawReason`, `HarnessInfo`, `InstallProgress`,
`ExchangeAccepted`, `PromptOverrides`, `Subscribe`, `LeaseClaim`/`LeaseGrant`/
`LeaseRevoked`/`LeaseHolder`, `ClientRole`, `StateCore`.
The agent-driven display channel (ADR 0018, natter#202): `PanelID`,
`DisplayCommand`, `DisplayRequest` (the `ServerMessage.display` payload,
panel + command, what `Projection.displayRequest` holds), `DisplayMCP` (the
`mcp__natter-display` server name and the `show_diff` tool name, shared
between `NatterAgent`'s launch flags and the `NatterDisplay` module without
either importing the other).

*Added 2026-10-03 (natter#206 phase B):* `JSONValue` (moved from NatterCanvas,
where it was `CanvasJSON`), `CanvasTemplateName`, `DisplayLimits`,
`PanelID.isValidCanvasName`/`isCanvasPanel`/`mintCanvas()`,
`DisplayMCP.showToolName`, and the `DisplayCommand` cases `show` and
`showElided`. *Added 2026-10-03
(natter#215):* `CanvasDataLimits`; `CanvasTemplateName.graph`, `.chart` and
`.timeline`.

*Added 2026-10-03 (natter#205):* `ReadScope` (`denyPaths`, `resolve`,
`permitsResolved`, `refusalMessage`, `ResolvedFile`, `Refused`),
`DisplayCommand.showFile`/`.step`, `CanvasTemplateName.code`,
`DisplayLimits.maxStepFocusBytes`/`.maxFilePathBytes`,
`DisplayMCP.showFileToolName`.

*Added 2026-10-03 (natter#223):* `ReadScope.DenyList`, the same deny rule
asked about a NAME, for a path with no file to open (a file `git diff` reports
as deleted, an untracked name, a rename's old side), where `resolve` has
nothing to resolve. `covers(_:)` says whether a path, relative to the
workspace or absolute, equals or lies under a deny path in any spelling of
either; `insideWorkspace` lists the deny paths inside the workspace, relative
to it, for a tool that can leave folders out by name (the Workspace tab's git
pathspecs, NatterApp). It is built once, because the resolved spellings cost
file-system calls, and has a short route for a plain relative name (every path
git lists): measured 2026-10-03 in a debug build, 100,000 paths took 7.3 s
before it and 0.4 to 0.8 s after. `resolve`'s own deny check (`permits`) goes
through it, so the two cannot drift. A name check follows no link in the path
it is given: it decides what to leave out, never what is safe to open.
`denyPaths` and `ClaudeCLIHarness.restrictionArguments` are untouched.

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
`ConversationMessagesCodableTests`), `SeqOrderingTests`,
`ProjectionBlockSealTests` (natter#103: the fold's per-block rows, seals,
mid-reply and failed snapshots, and a withdrawal after `.done` removing
nothing), plus the wire-golden
tests in `NatterServerTests`/`NatterClientTests` that round-trip every
envelope through `SynchronousInProcessLink`.

*Added 2026-10-09 (natter#243, natter#245):* `TurnProvenanceCodableTests.swift` —
`TurnOriginCodableTests` (the raw values, and `Utterance.Source.origin`),
`ChatTurnProvenanceCodableTests` (a literal pre-change record decodes with both nil
and re-encodes as its four keys, the pinned new form, an unknown origin is nil, a
wrongly typed one still throws), `TranscriptEntryProvenanceCodableTests`,
`ExchangeAcceptedOriginCodableTests` (both directions of the one new message
field) and `TurnTimestampTests` (the whole second, with a control showing the raw
readings are unstable on the wire). `ProjectionProvenanceTests.swift` — the fold
stamps a row once, from the envelope, and nothing later moves it; a restored
conversation is still recognised when the snapshot that replays it crosses
`SynchronousInProcessLink` with real-clock readings.

*Added 2026-09-28 (natter#204):* `DisplayCommandLinesTests.swift` —
`LineRangeParseTests` (the strict forms) and
`DisplayCommandLinesCodableTests` (the `lines` fixture, the unchanged form
without it, invalid ranges refused by the decoder).

*Added 2026-10-03 (natter#206 phase B):* `DisplayShowCodableTests.swift` —
`JSONValueTests` (moved from NatterCanvasTests, plus Foundation bridging),
`DisplayShowCodableTests` (the pinned `show`/`showElided` forms, a show
inside `ServerMessage.display`, an unknown template refused by the decoder)
and `PanelIDCanvasNameTests`. *Added 2026-10-03 (natter#215):* the wire
forms of a graph, a chart and a timeline `show` and of an elided graph, pinned in
`DisplayShowCodableTests`.

*Added 2026-10-03 (natter#205):* `ReadScopeTests` (`.security`, this
target's first, with its own `Tags.swift`): the read rule's corpus in
`RestrictionArgumentsTests`' shape, on a scratch tree under the temp
directory. `DisplayShowFileCodableTests`: the pinned `showFile` and `step`
forms, a `showFile` inside `ServerMessage.display`, and an invalid range
refused.

*Added 2026-10-03 (natter#223):* eight more `ReadScopeTests` for `DenyList`
(`.security`): names without files, agreement with `resolve` over its own
corpus (and a plain relative name answered the same as its absolute spelling),
the `/private` spellings on both sides, a private folder written with a
trailing slash, `.` or `..`, a workspace written as a link to its folder and a
private folder written as the folder itself (both ways round, names written
either way), a workspace inside a private folder winning, the folders inside
the workspace (a private folder that is a link to the workspace gives `.`), and
no workspace. The thirteen existing tests pass unchanged.

## Open hazards

None carded against this module directly; `PermissionDecision`'s persisted
raw values are pinned by the Codable tests above rather than an invariant
card, since a wrong raw value is a decode failure, not a subtler property.

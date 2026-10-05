# NatterDisplay

> Verified against source: 2026-09-28, by Claude (natter#202 phase A, ADR 0018); phase B note added 2026-09-28 over bac1aae by Claude (natter#202/#203 landed as one PR); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); natter#206 phase B notes added and restamped 2026-10-03 over a295276 by Claude (`show`, ADR 0019 items 6 and 8); natter#214 notes added and restamped 2026-10-03 over 3a7f0e3 by Claude (`show` refuses the `diff` template; `present`'s `lines` description); natter#205 notes added and restamped 2026-10-03 over 81ae0e1 by Claude (`show_file`, `ShowFileCall`, `present` panel steps); natter#215 notes added and restamped 2026-10-03 over 21ca1c0 by Claude (`ShowDataShape`, `ISOTime`; the `present` description's focus shapes); natter#215 live-check note added and restamped 2026-10-03 over 5e4f089 by Claude (the `present` description's first sentence names panels); natter#211 note added and restamped 2026-10-03 over 99ca1f0 by Claude (`PresentationResult.reached`)

## Purpose

The agent-driven display channel: everything that turns a `show_diff` MCP
tool call from the `claude` subprocess into a command the app can act on,
kept off the approval pipe entirely (ADR 0018's reason for the whole module —
head-of-line blocking behind `can_use_tool`, and an enforceable rather than
merely careful separation from `NatterApprovals`).

`DisplayToken` (a random one-time, constant-time-compared token),
`DisplayLineCodec` (the one-line-per-connection request/response framing,
plus the raw-fd read/write helpers both the server and the client use),
`DisplaySocketServer` (binds a Unix domain socket, mode 0600, verifies every
request's token before the handler ever sees the command), `DisplaySocketClient`
(connects, sends one request, reads one response, with a timeout — "display
unavailable" on any failure), `DisplayMCPServer` (the newline-delimited
JSON-RPC 2.0 logic: `initialize`, `tools/list`, `tools/call` for `show_diff`,
testable as a pure line-in/line-out function) and `DisplayChannel` (the setup
helper: mints a token, picks a socket path, writes the `--mcp-config` JSON
file `NatterAgent`'s launch flags point `claude` at).

*As implemented 2026-09-28 (natter#202 phase A):* only `show_diff` exists.
`present`, `show_file`, `show_markdown`, `highlight` and `close` are ADR 0018
decision 6's vocabulary for later issues (natter#204/#205/#206) — an unused
case or tool here would be a claim about code that does not exist.
`ServerMessage.display` (`NatterProtocol`) has no producer yet either: this
phase wires the channel from the agent to the socket server only, not into
the conversation reducer (`// natter#202 phase B` marks the no-op spots).

*As implemented 2026-09-28 (natter#202 phase B, ADR 0018):* the rest of the
wiring landed in the same PR (issues #202 and #203 together, per ADR 0018's
own "1 and 2 may land as one PR if 1 turns out small" — it did). `VoiceSession`
(`NatterComposition`) is the one caller: it builds a `DisplayChannel` per
session, starts its `DisplaySocketServer` with a handler that calls
`SessionServer.showDisplay`, and tears both down on stop. Nothing in THIS
module changed — the wiring is entirely the composition layer's — except
that `Projection.displayRequest`/`ServerMessage.display` now have a real
producer and consumer, so the "phase B" pointers in this module's own
comments describe code that exists now, not a future issue.

*As implemented 2026-09-28 (natter#204):* the second tool, `present`
(ADR 0018 decision 6). `Presentation.swift` holds the typed call —
`PresentationScript`/`PresentationStep`, parsed from the MCP arguments by
`PresentationScript.parse(arguments:)` and validated on both sides of the
socket (at most 8 steps; `say` required, non-empty, at most 240 characters;
`lines` strictly `"12"` or `"12-18"`; `lines` needs a file) — and
`PresentationLimits` (the 120 s wall-clock cap, the helper's 180 s socket
wait). `PresentationScheduler.swift` is the rule-holder: a pure value type
the host feeds `PresentationFacts` (approvals pending as one Bool, the turn,
both epochs, the clock) and pipeline signals, and which returns effects —
enqueue a step, a step started with its display action, paused, resumed,
finish with the result sentence, refused. Its rules are at the top of that
file; the hold rule is `INV-PRESENT-no-step-enqueued-during-approval`. The
socket carries a `DisplaySocketCall` (`show` or `present`): a present call
goes to a second closure, `presenter`, after the same token check, and is
answered with `DisplayResponse.presented(String)` when the narration ends. A
show request's JSON is unchanged. `DisplaySocketClient` takes a per-call
timeout. `DisplayMCPServer` lists `present` beside `show_diff`, neither with
`readOnlyHint` — deliberately, see its `tools()` doc — and refuses a
malformed call with an `isError` result.

*Changed 2026-09-28 (natter#204 QA):* a step's display action is its
effective file — its own `file`, else the script's — with its `lines` if
any (`PresentationScript.displayCommand(forStep:)`; the first build showed
something only for a step naming its own file or lines). The scheduler
fires it only when it differs from the last command the presentation fired
(`PresentationScheduler.newDisplay`), so a run of steps about the same
lines fires once.

*As implemented 2026-10-03 (natter#206 phase B, ADR 0019 items 6 and 8):*
the third tool, `show(template, data, panel?, title?)`, one generic tool for
the canvas (the orchestrator's decision, 2026-10-03, rather than a
`show_markdown`). `ShowCall` holds a call to every rule — a known
`CanvasTemplateName`, a panel from the canvas alphabet and not `changes`, a
title of at most 80 characters, data that is an object with the template's
string keys, and encoded data of at most 240 KiB — and is applied twice: by
`DisplayMCPServer` before the socket (a broken call is an `isError` naming
the rule) and by `DisplaySocketServer` before the handler, so a token holder
that skips the helper is held to the same limits. The socket request carries
the agent's panel beside the command (`DisplaySocketCall.show(_:panel:)`,
key `panel`); the server mints one (`PanelID.mintCanvas()`) when the call
names none, refuses `showElided` (the replay ring's own marker), and hands
the handler `(command, panel?)`. `DisplayLineCodec.maxLineBytes` rose from
64 KiB to 256 KiB so the largest legal show fits with its token, template,
panel and title (`DisplaySocketShowTests.largestShowFits`). The tool's
description is built from `CanvasTemplateName`, so a new template describes
itself without editing `DisplayMCPServer`. Like the other two tools it has
no `readOnlyHint`.

*As implemented 2026-10-03 (natter#214):*
- **`show` refuses `diff`.** `CanvasTemplateName.diff` exists so the
  Workspace tab can name the template, but it renders natter's own git read
  (ADR 0019 item 8), so `ShowCall.validate` refuses any template whose
  `isAgentSelectable` is false (`Problem.reservedTemplate`, worded "use
  show_diff or present"). The refusal is in `validate`, not only `parse`,
  because `diff` decodes on the socket and `validate` is the rule
  `DisplaySocketServer` runs. The tool's schema enum, its description and
  the unknown-template message list `CanvasTemplateName.agentSelectable`
  only.
- **`present`'s `lines` description** says where a range ends: at its own
  last line, never at the next declaration's start minus one (the owner's
  rule, 2026-10-03). It is in its own commit so it can move to natter#212.
- `present` and `show_diff` are otherwise unchanged; the app now renders
  their steps through the `diff` template's `step` (NatterApp README).

*As implemented 2026-10-03 (natter#205):*
- **`show_file(path, lines?, panel?)`**, the fourth tool. `ShowFileCall`
  holds the call's shape: a non-empty path of at most 1024 bytes with no
  NUL, a strict `"12"`/`"12-18"` range, and a canvas panel that is not
  `changes`. Like `ShowCall`, it is applied by `DisplayMCPServer` before the
  socket and by `DisplaySocketServer` before the handler. Whether natter may
  READ the path is not decided here, because this module cannot see the
  conversation's workspace or private folders. The socket's handler in
  `VoiceSession` decides it with `ReadScope.resolve` (NatterProtocol), and
  its refusal reaches the agent verbatim, the same for a missing file as for
  a forbidden one. A panel is minted when the call names none, as for `show`.
  Like the others, the tool has no `readOnlyHint`. The issue's `highlight?`
  argument is not there: the wire carries one range, so `lines` is the range
  highlighted and scrolled to.
- **The socket refuses a `step`.** `DisplayCommand.step` comes only from a
  presentation's scheduler, after `present`'s own validation, so
  `resolvePanel` refuses one from a token holder.
- **`present` steps may drive a canvas panel.** `PresentationStep` gains
  `panel` and `focus`. `displayCommand(forStep:)` returns `.step(panel:focus:)`
  for a step with a panel, with `{}` when it has no focus, and returns the
  diff command otherwise. `validationError` adds the panel rules (canvas
  alphabet, not `changes`, no `file` or `lines` beside it) and the focus
  rules (an object, at most 4 KiB encoded, only with a panel); both sides of
  the socket apply them. The scheduler itself did not change. The `present`
  description says "Display window" where it said "Changes window" (#214's
  `lines` sentence is verbatim) and describes panel steps.
- `show` refuses the new `code` template, pointing at `show_file`
  (`Problem.reservedTemplate`).

*As implemented 2026-10-03 (natter#215, ADR 0019 items 3 and 6):* `show` now
holds the three d3 templates' data to their shapes. The agent is never told
when a page refuses its data (it only shows "This panel couldn't be
rendered."), so `ShowDataShape` refuses, before the socket and again before
the handler, everything the template's own `normalise` would. It is a
per-template function over the top level and one function per kind of object
(`graphNode`, `graphEdge`, `chartSeries`, `chartPoint`, `timelineEvent`), and
the messages are the page's own words, which `CanvasShapeAgreementTests`
(NatterCompositionTests) compares: the same table, seeded random mutations of
valid data, random edits of ISO-8601 strings and every ordered pair of times go
through both implementations. Ids, series names and categories are compared by
their UTF-8 bytes, as the page compares them; Swift `String` equality treats
"e" plus U+0301 and U+00E9 as one string and would have accepted an edge to a
node the page cannot find. A quoted id is one line in the message, collapsed by
JavaScript's own whitespace set (Swift's `isWhitespace` has U+0085 and lacks
U+FEFF, and a test case found the two wording a message differently). `ISOTime` is the byte-level reader for the
timeline's times (the page's `parseTime`, not a regular expression or
`ISO8601DateFormatter`, which accept more): `YYYY-MM-DD` or
`YYYY-MM-DDTHH:MM[:SS[.f to fffffffff]]` with an optional `Z` or `±HH:MM`, UTC
when there is no offset, ASCII digits only, a date that does not exist refused.
`ShowCall.Problem` gained `badShape(template:detail:)`, worded `<rule>; for
<template>: <its data shape>`, so the agent reads the rule and the shape it
broke. `ShowCall.dataProblem` now checks size first, then the template's string
keys, then its shape, so an oversized call is always told so. The counts are
`CanvasDataLimits` (NatterProtocol). Adding a template here is one case in
`ShowDataShape.problem(in:template:)` and its functions; `diff` and `code` answer
nil there, because `ShowCall.validate` refuses those names (`isAgentSelectable`)
before it asks for a shape.

*As implemented 2026-10-03 (natter#215, `present`):* the description's panel
sentence names each d3 template's `focus` beside show_file's `{"lines": ...}`:
`{"node": id}` for a graph, `{"series": name}` for a chart, `{"start": t,
"end"?: t}` for a timeline. The `focus` property's description says the same, so
a graph can be narrated, and `PresentationPanelStepTests.describesPanelSteps`
pins the three shapes in both. natter#214's `lines` sentence and the "Display
window" wording are unchanged. A step's focus is still checked only for what the
server can see (a JSON object, at most 4 KiB, only beside a `panel`). Its shape
is not, because the server never learns which template a panel has (panels live
in the app), so a wrong-shaped focus reaches the page, which clears on a payload
that names nothing and never reports `error`. That costs the step its
highlight, not the panel, and `AppModelPresentStepTests
.unreadableFocusIsThePagesToJudge` pins that the app forwards it unjudged.

*As implemented 2026-10-03 (natter#215, owner's live check):* the description's
first sentence said "Walk the user through changes in the workspace diff: each
step is spoken aloud while its lines are highlighted in the Display window"
(verified in `DisplayMCPServer.swift` at 5e4f089, 2026-10-03), so a model that
read only that took `present` for lines-only; asked to narrate a graph, the
agent said it could not highlight nodes. It now opens "Walk the user through
changes in the workspace diff, or through a panel you showed: each step is
spoken aloud while its lines, or the panel's node, series or range, are
highlighted in the Display window". The panel sentence further down is
unchanged, and so are natter#214's `lines` sentence and the pinned phrase
"highlighted in the Display window". The prompt addendum's first sentence was
reworded the same day (NatterComposition README).

*As implemented 2026-10-03 (natter#211):* `PresentationResult` gained
`reached`, set for a stopped presentation: the step it stopped in, whether
that step's audio had started, and the step's `say`. The scheduler fills
it at its one finish. `Outcome` and `text` are unchanged, so the tool
result and `present.finish` are byte-identical. NatterComposition builds
its note to the agent from it; this module knows nothing of the harness.

## Public surface

`DisplayToken`, `DisplaySocketRequest`, `DisplayResponse`, `DisplayLineCodec`,
`DisplaySocketServer`, `DisplaySocketError`, `DisplayError`,
`DisplaySocketClient`, `DisplayMCPServer`, `DisplayChannel`,
`DisplayChannelError`. `PanelID`/`DisplayCommand`/`DisplayMCP` are declared
in `NatterProtocol`, not here — both this module and a server module need
them, and `NatterProtocol` is the one leaf both reach. Named
`DisplaySocketRequest` rather than `DisplayRequest` deliberately: phase B
added `NatterProtocol.DisplayRequest` (the `ServerMessage.display` payload,
panel + command) and the two are different types with different fields —
same-named types in two modules a caller might import together (phase B's
`VoiceSession` imports both) is confusing even where Swift's own name
resolution keeps them apart.

*Added 2026-09-28 (natter#204):* `DisplaySocketCall`, `PresentationScript`,
`PresentationStep`, `PresentationScriptError`, `PresentationLimits`,
`PresentationScheduler`, `PresentationFacts`, `PresentationInput`,
`PresentationEffect`, `PresentationResult`, `PresentationStopReason`;
`DisplaySocketServer.Handler`/`.Presenter`/`.noPresenter`. `LineRange` and
`SpeechID`, which the scheduler uses, are NatterProtocol's.

*Added 2026-10-03 (natter#206 phase B):* `ShowCall` (`parse(arguments:)`,
`validate(_:panel:)`, `Problem`), `DisplayMCPServer.Shower`; the socket
server's `Handler` now takes `(DisplayCommand, PanelID?)` and
`DisplaySocketClient.send` takes an optional panel. *Added 2026-10-03
(natter#215):* `ShowCall.Problem.badShape`; `ShowDataShape` and `ISOTime` are
internal.

*Added 2026-10-03 (natter#205):* `ShowFileCall` (`parse(arguments:)`,
`validate(_:panel:)`, `Problem`); `PresentationStep.panel`/`.focus`.

## What it must never depend on

Only `NatterSupport` and `NatterProtocol` (`architecture/modules.json`) —
**not** `NatterTrace`, unlike most `Natter*` leaves (`shared` in
`Package.swift` is deliberately not used for this target). Most importantly:
`architecture/modules.json`'s `"forbidden"` list, enforced by
`scripts/check-architecture.py` rule 9, fails the build if this module ever
gains an edge to `NatterApprovals` — even a transitive one, even if
`"allowed"` would otherwise permit reaching it through some other path. The
display tools are auto-approved and never reach `can_use_tool` (ADR 0018
decision 5); this module existing at all is what makes "the display code
cannot see the approval queue" a property the architecture gate checks
instead of a matter of reviewer care.

`natter-display-mcp` (the executable this module's `DisplayMCPServer` and
`DisplaySocketClient` run inside) depends on this module and nothing else —
not `NatterApprovals`, not `NatterComposition`. It reads
`NATTER_DISPLAY_SOCKET`/`NATTER_DISPLAY_TOKEN` from its own `main`, which is
outside this module (`ProcessInfo.processInfo.environment` stays confined to
`NatterSupport` and an executable's own `main`, `scripts/check-architecture.py`
rule 6).

## Events it emits

None. No typed `EventKind`, no flight-recorder line — the socket server and
client are new local IPC, not part of the conversation's event stream. A
display command reaching the wire as `ServerMessage.display` (phase B) is
where tracing, if any, would start.

*Updated 2026-09-28 (natter#204):* still none from this module. The
scheduler's effects include the trace-worthy ones (began, step started,
paused, resumed, finish), and the host records them as the typed
`present.*` family (`NatterTrace`).

## Tests that cover it

`Tests/NatterDisplayTests`: token round trip and constant-time comparison,
the socket's mode-0600 and stale-socket rules, an unauthorized request being
refused before the handler runs (`.security`-tagged), the line codec's
round trip, and `DisplayMCPServer` fed the captured CLI 2.1.274 fixture lines
(`Tests/NatterDisplayTests/Fixtures/README.md` says what was captured and
what was re-derived).

*Added 2026-09-28 (natter#204):* `PresentationSchedulerTests` (the whole rule
set with no audio or clock, including the `.security` hold-rule tests
`noStepEnqueuedWhileApprovalPending` and `pendingAtStartHoldsStepOne`),
`PresentationScriptParseTests` (every refusal message, the exact limits),
`DisplayMCPServerTests` (both tools listed, no `readOnlyHint`, a real CLI
`present` call with bare-string steps refused, `notifications/cancelled`
ignored), `DisplaySocketTests` (a presentation round trip, and a
`.security` test that a wrong-token presentation never reaches the
presenter), `DisplayLineCodecTests` (the show form unchanged, the present
form). The same flow through a real `VoiceSession` is
`NatterCompositionTests/VoiceSessionPresentationTests`.

*Added 2026-10-03 (natter#206 phase B):* `DisplayShowTests.swift` —
`DisplayShowToolTests` (the `.security` `refusedBeforeTheSocket`, one case
per rule, asserting nothing reaches the socket; a valid call reaches it with
its panel; the tool listing), `DisplaySocketShowTests` (the `.security`
`refusedBeforeTheHandler` for the same rules and an elided show; panel
minting; the largest legal show crossing the socket) and
`DisplayLineCapTests` (a 200 KiB line passes, one over 256 KiB is refused).

*Added 2026-10-03 (natter#214):* `DisplayShowReservedTemplateTests` (the
`.security` `diffTemplateIsRefused`: `validate` and `parse` refuse `diff`,
a `tools/call` naming it is an `isError` that never reaches the socket, and
`tools/list` never offers it) and
`DisplayMCPServerTests.linesDescriptionSaysWhereARangeEnds`.

*Added 2026-10-03 (natter#205):* `DisplayShowFileTests.swift` —
`DisplayShowFileToolTests` (the `.security` `refusedBeforeTheSocket` for
each shape rule; a valid call reaching the socket with its panel; the
refusal passed through verbatim; the listing; the `.security`
`codeTemplateIsRefusedByShow`) and `DisplaySocketShowFileTests` (the
`.security` `refusedBeforeTheHandler` for a malformed `show_file` and any
`step`; a minted panel). `PresentationPanelStepTests` covers parsing and
display actions, Codable with the old form unchanged, the `.security`
refusals, the scheduler's re-validation and the description (natter#215 added
the d3 templates' focus shapes to it).
`DisplayMCPServerTests` now expects four tools, and its pinned phrase reads
"highlighted in the Display window".

*Added 2026-10-03 (natter#215, owner's live check):*
`PresentationPanelStepTests.descriptionOpensOnPanels` pins the description's
first sentence (panel, node, series or range; the Display window wording kept;
the lines-only opening gone), because every phrase pinned before sits in a later
sentence and passed on the old opening. Mutation-checked 2026-10-03: the old
first sentence restored fails only this test.

*Added 2026-10-03 (natter#215):* `ShowSamples.swift` is one table of right and
wrong data per template as JSON text (`ShowCase`), used by both
`DisplayShowToolTests` and `DisplaySocketShowTests`. Their new `.security` tests:
`malformedShapeIsRefusedBeforeTheSocket` (every case an `isError` that names the
rule and restates the shape, nothing reaches the socket),
`oversizedIsRefusedBeforeTheSocket` (a call over 240 KiB, for every template,
whose shape is otherwise valid so only the size refuses it),
`d3DataRefusedBeforeTheHandler` (both kinds, at the socket). Also:
`validShapeReachesTheSocket`, `d3DataReachesTheHandler`, `everyTemplateIsCovered`
(a template without a malformed, an oversized and a valid case fails),
`toolsListDescribesShow` (each agent-selectable template's description, from
the enum) and `ISOTimeTests` (independent values, 38 refusals).
Mutation-checked 2026-10-03: dropping the nodes check, the unknown-endpoint check, the whole graph check, the
mixed-x-kind check, the duplicate-x check, the point limit, the series limit,
the y-is-a-number check, the kinds-mixed time check, the end-before-start check,
the does-it-parse check, the size check, and breaking the ISO reader (31 days in
every month, the offset added instead of subtracted, any byte above `0` a digit)
is each caught by a named case, and each run was told apart from a mere compile
failure.

*Added 2026-10-03 (natter#211):* `PresentationSchedulerTests.reachedStep`
(stopped while a step plays, stopped between steps, completed).

## Open hazards

None carded yet. The stale-socket removal (`removeStaleSocketIfAny`) is the
nearest candidate for a future invariant card: it is the one place this
module unlinks a file it did not just create, and getting the "is anyone
actually listening" probe wrong either strands every future session behind a
dead socket or, worse, removes something live.

*Added 2026-09-28 (natter#204):* carded — `INV-PRESENT-no-step-enqueued-during-approval`
(`PresentationScheduler.enqueueNextStep`). Not carded, and worth knowing:
`natter-display-mcp`'s stdin loop is sequential, so while a `present` call
waits nothing else is read. That matched CLI 2.1.274 as probed on
2026-09-28 (no ping during a 150 s call), and after an interrupt the next
`tools/call` waits only until natter answers the cancelled one, which it
does at the barge-in itself. A CLI that starts pinging mid-call would need a
concurrent loop.

*Added 2026-10-03 (natter#206 phase B):* the socket tests call the blocking
`DisplaySocketClient` from swift-testing tasks. Run on the test's own task,
enough of them in parallel held every cooperative thread while the server's
handler `Task` waited for one, and the client timed out after 5 s (seen once
while writing `DisplaySocketShowTests`; the older `presentUsesItsOwnTimeout`
failed in the same run). The new tests make their calls on GCD; the older
ones still block their task, and are a candidate to move the same way if the
suite grows.

*Added 2026-10-03 (natter#215):* a `present` panel step's focus is not checked
against its panel's template (see above), so a focus the template cannot read
clears the highlight silently, and the agent is not told that its step lit
nothing. Not carded.

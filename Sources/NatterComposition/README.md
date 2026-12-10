# NatterComposition

> Verified against source: 2026-09-26, commit 112a19e, by Claude (natter#181; natter#22's test entry added over e4bdad0); dependency section re-verified 2026-09-26 against eca8356 by Claude (direct-imports follow-up to natter#160); display-channel notes added 2026-09-28 over bac1aae by Claude (natter#202 phase B, ADR 0018); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); natter#206 phase B notes added and restamped 2026-10-03 over a295276 by Claude (`show`); natter#214 test notes added and restamped 2026-10-03 over 3a7f0e3 by Claude (the diff panels); natter#205 notes added and restamped 2026-10-03 over 81ae0e1 by Claude (`show_file` checked in the socket handler; panel steps); natter#215 notes added and restamped 2026-10-03 over 21ca1c0 by Claude (the d3 clause, `CanvasShapeAgreementTests`, `AppModelPresentStepTests`); natter#215 live-check note added and restamped 2026-10-03 over 5e4f089 by Claude (the addendum's first sentence names panels; `SystemPromptCompositionTests`); events section re-verified 2026-09-26 against f1264aa by Claude (natter#191); natter#228's test entry added and restamped 2026-10-04 over db48282 by Claude, after a rebase onto `claude/canvas-d3-215` and a full `scripts/swift-test-checked.sh` run on macOS (the panel list and archive, and archiving while a `show` is loading; this module's own source is unchanged); natter#211 notes added and restamped 2026-10-03 over 99ca1f0 by Claude (the cut-off presentation note on the next user turn); natter#223 test notes added and restamped 2026-10-03 over 864e000 by Claude (`WorkspacePrivateFoldersTests`); natter#188 test notes added and restamped 2026-10-09 over 72a1d02 by Claude (the `Reply*` suites over NatterApp's Markdown reading; this module's own source is unchanged); natter#188 test notes revised and restamped 2026-10-10 over 3c22fa6 by Claude (the mail address and web host rows; this module's own source is unchanged); ADR 0021 part B notes added 2026-10-09 and restamped 2026-10-10 over bd718b4 by Claude (`PipelineBackends.displayRoutingAddendum`; `ReplySayTests`; `SystemPromptCompositionTests`); routing sentence reworded and restamped 2026-10-10 over 1587d79 by Claude (from the independent review of part B: "a change you made", the `present` clause, the sentence after showing); agreement corpus moved to part A's final commit and `ReplySayLinkTests` added, restamped 2026-10-10 over df1fd89 by Claude (a differential fuzz against 9befddc: no disagreement); natter#242 test notes added and restamped 2026-10-09 over 9d65cd8 by Claude (`TranscriptCopyTests`, over NatterApp's `TranscriptCopy`; this module's own source is unchanged); natter#242 `TranscriptCopySayTests` entry added and restamped 2026-10-11 over c27b898 by Claude (this module's own source is unchanged); natter#147 test entry added and restamped 2026-10-09 over 72a1d02 by Claude (`MessageDraftTests.swift`; this module's own source is unchanged); natter#240 test entry added and restamped 2026-10-09 over 03ebdc7 by Claude (`MessageDraftHistoryTests` in `MessageDraftTests.swift`; this module's own source is unchanged); natter#247 test entry added and restamped 2026-10-09 over 4feec59 by Claude (`EmptyTranscriptViewTests`; this module's own source is unchanged); natter#247 review changes restamped 2026-10-09 over the review-fix commit on top of ee9d008 by Claude (`EmptyTranscriptIsShownTests`); natter#244 test notes added and restamped 2026-10-10 over bd718b4 by Claude (the find suites over NatterApp's search of the open conversation; this module's own source is unchanged); `ReplySay` test notes updated and restamped 2026-10-11 over 5b7e827 by Claude (natter#251: the type is NatterSpeech's now, and its tests gained `import NatterSpeech`; this module's own source is unchanged); natter#135 notes added and restamped 2026-10-11 over efd403f by Claude (`VoiceSession` hands the pipeline's speech ids to the client and the frame carries `speakingChunk`; `VoiceSessionReadAlongTests`, `ReplyReadAlongTests`); natter#269 test notes added and restamped 2026-10-11 over 32901b8 by Claude (`ReplySayCompletenessTests.swift`; this module's own source is unchanged); ADR 0023 notes added and restamped 2026-12-02 over 1a10302 by Claude (GitHub Copilot CLI as a second harness); per-agent rules, the `rm` refusal and no Full agent for Copilot added and restamped 2026-12-02 over 524d0fc by Claude (ADR 0023 decisions 5 and 8, owner decisions of that day)

## Purpose

The composition layer — the one place a server object and a client object
coexist (plan §1.2), and the module the plan's "the pivot" (6.3) lands in.
Replaced `SpeechChatCore` in PR 8.1: what is left after the façade's
typealias files and `ChatConfig`'s flat accessors were removed is
`actor VoiceSession` (the host of the single event loop — today's
`ChatEngine` minus the façade), `ChatConfig`, `PipelineBackends`'s harness
half, and `InProcessComposition.make`. `VoiceSession.handle(_:)` and
`stopInternal()` apply `[ConversationEffect]`, `[ApprovalEffect]` and
`[ClientEffect]` in three exhaustive switches — the reason this is a target
of its own rather than part of `NatterClient` (which plan §1.6 nominates for
the host actor): a client module may not import `NatterConversation` or
`NatterApprovals` (§1.2), so the host that applies effects from BOTH server
modules is necessarily a both-halves module (ADR 0012). It owns the
`FlightRecorder` (one file, one epoch, monotone stamps) and is the one
production call site that turns a prose line into a typed event
(`record(.raw(line))`) and the only place `.engineStart`/`.engineStop` are
recorded directly.

*As implemented 2026-09-26 (natter#181):* `stopInternal()` closes the flight
recorder last, after `denyPendingApprovals`, instead of right after
`record(.engineStop)`. Until then, the teardown's `perm deny-all (engine stop)`
line went to a closed recorder and was dropped, so no trace ever showed a
parked ask being refused at stop. The ask was still refused to the harness.
Found while building the GPUI host experiment (#171/#183, not on `main`);
`StopRefusesParkedAskTests` pins both halves.

*As implemented 2026-09-26 (natter#140):* `VoiceSession` hands the server its
events as `SessionServer.HostEvent`, which has no `.decision`: a person's
answer goes out as `send(.approvalDecision)` and in through `receive`, like
every client's. `ApprovalEffect.respond` is applied by passing the
`ApprovalResponse` itself to `harnessRespond(_:)`, not its `allow`.

*As implemented 2026-09-28 (natter#202 phase B, ADR 0018):* `VoiceSession`
owns the agent-driven display channel — one `DisplayChannel`/
`DisplaySocketServer` per session, built in `startPipeline` (not `init`: an
actor's synchronous `init` cannot safely capture `self` in the socket's
escaping handler closure while other stored properties still need
assigning) and torn down in `stopInternal` alongside `shutdownHarness()`. The
harness factory closure built in `init` reads the resolved `--mcp-config`
path from a `LockedBox<String?>` rather than capturing it directly, because
the closure exists before the channel does. The socket handler races
`SessionServer.showDisplay` against a 3 s timeout so a stuck event loop can
never wedge the socket connection; setup or bind failure is traced and
swallowed, never fatal (ADR 0018: "a display failure must never become a
voice failure"). `ChatConfig` gained `DisplayOptions` (seed-only, like
`resumeSessionID`) and `displayMCPConfigPath` (resolved internally, read by
`PipelineBackends.harness`).

*As implemented 2026-09-28 (natter#204):* `VoiceSession` hosts the
presentation scheduler (`NatterDisplay.PresentationScheduler`) the way the
server hosts `ApprovalQueue`. `present(_:)` stores a `CheckedContinuation`
and starts it; the display socket's presenter awaits that with no 3 s race
(show_diff keeps its race). The pipeline's three signals, now carrying a
`SpeechID`, feed it; a step is spoken as one whole `.reply` utterance under
the turn epoch, and its `showDiff` goes through `SessionServer.showDisplay`
at the step's own `spokenStart`. It ends on barge-in and continuation
(before the interrupt goes out), `.turnEnded`, the 120 s cap (the tick,
through the recheck in `handle`'s defer), a dropped or cancelled step, and
`stopInternal`, which answers a call still waiting. The waiter is resumed
only through `resumePresentationWaiter`, which takes it first.
`PipelineBackends.systemPrompt(for:)` composes the launch prompt and appends
two sentences when the launch has a display channel: one names both display
tools, and one (added after the owner's live test on 2026-09-28) says to show
a thing again with `present` when the user asks about something already
shown. The prompt constants in NatterAgent are unchanged.

*As implemented 2026-10-03 (natter#206 phase B):* the display socket's
handler also serves a canvas `show`: it now receives the panel the socket
server resolved and passes it to `SessionServer.showDisplay(_:on:now:)`,
inside the same 3 s race and still with no `await` in
`handleDisplayCommand` (G2/G3 untouched). The display addendum gained a
third sentence naming `mcp__natter-display__show` with the markdown template
for a document, notes or a summary; the voice rules are unchanged. No
launch flag changed: the server-level `mcp__natter-display` that
`ClaudeCLIHarness.restrictionArguments` already appends to `--allowedTools`
covers the new tool. `AppModel`'s half (the Display window's canvas tabs)
is NatterApp's; its tests live in this module's test target.

*As implemented 2026-10-03 (natter#205):* the display socket's handler
checks a `show_file` before anything reaches `SessionServer`:
`VoiceSession.checkedForDisplay` runs `ReadScope.resolve` with the
conversation's workspace and `privateFolders`, captured when the channel
opens. It runs in the handler closure, off the actor, because it touches the
file system (G2/G3 untouched). A refusal is the agent's tool error,
`ReadScope.refusalMessage`, the same for a missing file as for a forbidden
one. An allowed path is sent on relative to the resolved workspace. With no
workspace configured (the headless `natter` CLI may have none), every
`show_file` is refused. This is the first of three checks carded as
INV-DISPLAY-read-never-wider-than-agent. A presentation step for a canvas
panel needs nothing new here: `apply(.stepStarted)` already sends whatever
display command the scheduler hands it through `showDisplay`. Its
`present.step` event records no file or lines for a panel step; the
`EventKind` is unchanged. The display addendum's third sentence gained one
clause naming `mcp__natter-display__show_file` and that `present` can drive
its panel.

*As implemented 2026-10-03 (natter#215):* the display addendum's `show`
sentence gained one clause, "and with the graph, chart or timeline template for a
diagram, numbers or a trace they should see". The voice rules are unchanged, and
the tool's own description (built from `CanvasTemplateName`) carries each
template's data shape, so the prompt names the choice and the tool lists the how.
It shares that sentence with natter#205's `show_file` clause: the markdown
template for reading matter, the graph, chart or timeline template for something
to see, and `show_file` for a workspace file. `SystemPromptCompositionTests` pins
both clauses and checks the addendum names every other template the agent may
choose (`agentSelectable`: `diff` and `code` are natter's own). This module's
test target is also where `CanvasShapeAgreementTests` lives, because
`NatterCompositionTests` is the one test target that imports both `NatterDisplay`
(the tool's shape check) and `NatterCanvas` (the page's); see those READMEs.

*As implemented 2026-10-03 (natter#215, owner's live check):* asked to draw an
OAuth flow graph and narrate it with highlights, the agent replied that
`present` only highlights lines in files, so it could not highlight graph
nodes. That was false since natter#205 and #215: a step may name a `panel` and
a `focus`. The addendum's first sentence described `present` as speaking "each
short step aloud while its lines are highlighted" and named panels only in a
later clause (verified in `PipelineBackends.swift` at 5e4f089, 2026-10-03), so
the model most likely read "lines" and stopped; that is the likely cause, not a
reproduced one. The first sentence now says `present` highlights "lines of the
diff or what the panel shows (a file's lines, a graph's node, a chart's series,
a timeline's range)", that "a panel step names its panel and a focus", and its
lead-in walks the user through "changes, or a panel you showed". The addendum
went from 691 to 857 characters (measured 2026-10-03 from the rendered string).
The "show it again with present" sentence, the `show` and `show_file` clauses
(including `show_file`'s trailing "whose panel present's steps can then
highlight", which the first sentence now also says in general) and the voice
rules are unchanged. `present`'s own tool description, in NatterDisplay, opens
the same way. A second possible cause is not addressed here and is unchecked: a
session resumed across a rebuild may still hold the `present` schema it loaded
through ToolSearch before natter#205.

*As implemented 2026-10-03 (natter#211):* a presentation that a barge-in
or a continuation stops leaves one pending `AgentNote` on `VoiceSession`
(new file `AgentNote.swift`): the step it stopped in, k of n, whether that
step had started playing, and its `say`. The CLI discards the `present`
tool result after the interrupt, so this is how the agent learns what was
heard. The next `.harnessSend` effect takes it, once, through
`takeAgentNotes`, and passes its text to `SessionServer.harnessSend(_:notes:)`,
which the CLI harness writes as its own text block ahead of the user's
words. The note is attached in the effect applier, after the reducer made
the transcript row, `exchangeAccepted` and the `SEND` line from the user's
words, so natter's transcript and `ConversationViewModel` never see it.
An approval answer or an interrupt never takes it. Any other end leaves no
note, and `stopInternal` drops a pending one. Nothing awaits (G2/G3); the
epoch rules are untouched because nothing is spoken. ADR 0018 item 7's
note of the same date has the reasoning.

*As implemented 2026-10-09 (ADR 0021, part B):* the prompt a launch gets changed
in two places. The voice rules (NatterAgent's constants) now say a reply is shown
and spoken and may carry fenced blocks, tables and `<say>…</say>`, each block a
short snippet; and a launch with a display channel gets a third piece after the
display sentences, `PipelineBackends.displayRoutingAddendum`: code or a table in
a reply stays a short snippet, about ten lines, and anything longer is shown in
the Display window instead, never pasted into the reply: a file with
`mcp__natter-display__show_file`, a change you made with `…__show_diff` (or
`…__present` when you walk them through it), long text or data with `…__show`, a
walkthrough with `…__present`. After showing something, say in one sentence what
is there. (The last two clauses, and "you made", are 2026-10-10, from the
independent review of part B. The `present` clause is there because
`displayToolsAddendum` says to prefer `present` when explaining changes, and the
routing sentence used to send every change to `show_diff`. Which of the two a model
chooses is still not observed.) Hevi, 2026-10-09: "make sure
that the 'Diff tool' or even 'Artifact tool' is used for the right purposes, so
chat should only show smaller snippets … everything else should be through the
'artifacts'".
- **The switch is `displayMCPConfigPath`, not `displayOptions`.** ADR 0021
  decision 8 says the rule is included when the display channel is configured,
  `ChatConfig.displayOptions` non-nil. `systemPrompt(for:)` already branched on
  `displayMCPConfigPath`, which `VoiceSession.startPipeline` sets only once the
  channel exists, so a launch whose setup failed (the helper missing, a bind
  error) is not told to use tools it does not have. The two differ exactly then.
  Without a channel the agent is still told to keep a snippet short (the base
  prompt); only the size and the routing belong to the channel.
- **A separate constant, not a clause in `displayToolsAddendum`.** That
  constant's comment says it adds tools and does not change how replies are
  written, and its first sentence is pinned. The routing sentence follows it, by
  full tool names for the reason the addendum gives. A rewrite of the addendum so
  that each tool is named once, with its size rule beside it, would be shorter;
  it was not done here, so as not to move what natter#215's live check pinned.
- **Not observed:** whether an agent routes a long file to `show_file` and a long
  diff to `show_diff` instead of pasting them, or keeps a snippet near ten lines.
  The wording is a first draft for the owner's review.

*As implemented 2026-10-11 (natter#135, the read-along highlight):* `VoiceSession` passes the
pipeline's `SpeechID` on to `VoiceClient.spokenStart(id:)` and `spokenEnd(id:…)`, forwards
`onSpeechDropped` to `VoiceClient.speechDropped(id:facts:)` as well as to the presentation, and
`makeSnapshot` puts `client.speakingChunk` in the frame. The decisions are the client's
(NatterClient's README); nothing here decides anything about the highlight. The order of
`conversationEvent` (the link drained into the projection before the reducer's effects run) is
what lets the client read the row a delta landed in at `replyText`, and is unchanged.

*As implemented 2026-12-02 (ADR 0023):* `ChatConfig.harness` reads and writes
`conversation.harness` (Claude is stored as nil). `PipelineBackends.live`
launches through `harnessFactory(for:)`, one factory per `HarnessKind`.
`systemPrompt(for:)` names the display tools the way the conversation's
harness presents them (`DisplayMCP.qualifiedName(_:for:)`); a Claude
conversation's prompt is byte-identical to what it was. `launchModel(for:)`
withholds natter's model name from Copilot, which runs the model its own
settings name. Tests: `HarnessSelectionTests`.

*As implemented 2026-12-02, later the same day:* the launch spec's
capability is `config.harness.clamped(config.capability)`, so a Copilot
conversation never launches at Full agent whatever its record says.

## Public surface

`VoiceSession`, `ChatConfig`, `DisplayOptions`, `PipelineBackends`,
`InProcessComposition`, `EngineFinalState`.

## What it must never depend on

The three shared leaves plus `NatterAgent`, `NatterApprovals`,
`NatterConversation`, `NatterServer`, `NatterClient`, `NatterCues`,
`NatterSpeech`, `NatterDisplay` (added 2026-09-28, ADR 0018 — `VoiceSession`
is the one place the two sides of the display channel meet), and since
2026-09-24 `NatterAudio`, `NatterUtterance` and `NatterVoiceGate`
(`architecture/modules.json`). Those three were always imported here but
reached only through `NatterClient` until every import had to be a direct
edge (`scripts/check-architecture.py` rule 7) — effectively everything below
it, since composing all three effect vocabularies together is the module's
entire reason to exist. Only the executables (`natter`, `NatterApp`) and
their test targets may depend on it; nothing else may, or the "one place
both halves meet" property stops being true by construction.

## Events it emits

`.engineStart(capability:tts:aecRequested:thinkCueScale:)` and
`.engineStop` (`VoiceSession.swift:453` and `:1011`); `.ttsSynth`/`.ttsPlay`
(`:532`, natter#191), which `logEvent` records from the `.speechTiming` event
that `SpeechPipeline`'s timing hook yields, and which `handle` otherwise
ignores. Those four, and natter#204's `present.*` family below, are the only
typed `EventKind` cases today. Plus every
`.raw` prose line relayed from
`ClientEffect.log`/`ApprovalEffect.log`/`ConversationEffect.log` across the
whole engine.

Where they go is `VoiceSession.resolvedSinks` (`:463`): the prose log, JSONL
when asked for, and, for backends with `recordsSpeechTiming` (`.live`, never
`.headless`), the speech-timing history (natter#191). A test that injects its
own sinks never reaches it.

*Added 2026-09-28 (natter#204):* the typed `present.*` family
(`presentStart`, `presentStep`, `presentPause`, `presentResume`,
`presentFinish`) from `VoiceSession`'s presentation applier. A TTS request
the pipeline drops is deliberately not traced (every barge-in drops the
queued sentences); `play start`/`play end` are byte-identical.

*Added 2026-10-03 (natter#211):* `presentNote(step:of:stepStarted:)`
(`present.note`), recorded by `takeAgentNotes` when the cut-off note goes
out with a user turn.

## Tests that cover it

`Tests/NatterCompositionTests` (`NatterCharacterizationTests` until PR
8.1): a whole `VoiceSession` over null backends and a `ScriptedHarness`,
read through its recorder — the three approval channels persisting a
standing rule (`AlwaysAllowPersistsTests`), the spoken-answer authority rule
(`SpokenAnswerAuthorityTests`, ADR 0010 §3), the live approval-answer guards
(`StopRefusesParkedAskTests`: a stop with an ask parked refuses it, records
no decision, and records the refusal, natter#181;
`AnnouncementEchoNeverAnswersTests`: no fragment of our own announcement
answers its ask, and since natter#83 no "yes" heard while the announcement is
still playing does either), a headless turn end to end
(`HeadlessEngineTypedTurnTests`, including since natter#103 "a reply split by
a tool call is two bubbles with the tool line between, and the wire agrees
with the server"), a stopped and restarted engine resuming the agent session
its first start began (`VoiceSessionRestartResumeTests`, natter#165), a
chat's picked model surviving a save, a fresh-store load and reaching the
harness launch (`ChatModelPersistsTests`, natter#22), and
`AppModel`'s half of the same
(`AppModelApprovalRecordingTests`), and which backends may write the
speech-timing history (`SpeechTimingHistoryGateTests`, natter#191); also `InProcessCompositionTests`,
`ConfigSplitTests`, `ModelCatalogTests`. `Tests/NatterReplayTests` drives
the SAME `VoiceSession` through `TraceReplayer` for the golden-pinned
scenario suite (`ReplayScenarioTests`, `LegacyTraceReplayTests`) and is
where the G2/G3/epoch invariants get their integration-level proof.

*Added 2026-10-09 (ADR 0021, part A):* `VoiceSessionReplyFilterTests` runs a reply through a real
`VoiceSession` and reads what the speech pipeline was asked to synthesize (`ScriptedSynthesizer.generated`): a
code block's lines are not asked for, its narration is, a plain reply is split into sentences as before, and
the transcript keeps every character streamed. `announcementIsUntouchedByAnOpenFence` (`.security`) is
decision 5: with a reply's fence still open, an approval ask's announcement is queued with the ask's own
words, markup and all (the line starts "The agent wants to run echo bold _under_" and ends "Allow it?", whether
or not an on-device narrator adds a phrase between them: the test does not depend on the Mac); and a
`present` step is queued as written. Mutation-checked 2026-10-10: the filter applied inside `speak` fails both.

*Added 2026-10-03 (natter#215):* `CanvasShapeAgreementTests` (the tool's shape
check and the page's `normalise` accept and refuse the same data and say the same
thing, over a 92-case table, 2,000 seeded random mutations of valid data, 3,000
random edits of ISO-8601 strings and every ordered pair of 18 times, with a
check that the page's counts are `CanvasDataLimits`'s; mutation-checked 2026-10-03:
Swift treating "e" plus U+0301 and U+00E9 as one id, a dropped JavaScript rule, a
reworded message and a changed limit are each caught; and the table's whitespace cases were added after JavaScript's `\s` and Swift's `isWhitespace` were found to disagree at U+FEFF and U+0085, so `ShowDataShape` now quotes with JavaScript's exact set).

*Added 2026-10-03 (natter#215, `present`):* `AppModelPresentStepTests` over
`StubCanvasHost`: a `present` step's focus, parsed by `PresentationScript.parse`
as the helper parses it, reaches a graph panel's `step` unchanged while a
markdown panel beside it gets nothing; each d3 template's focus shape (a graph's
node, a chart's series, a timeline's numeric range starting at 0 and its ISO
range) arrives unchanged; a three-step narration arrives in order and a step
with no focus arrives as `{}`; and a focus the template cannot read is forwarded
unjudged. Mutation-checked 2026-10-03: `CanvasPanels.step` forwarding `{}`, the
step command dropping the focus, a step reaching every panel, and a `0` bridged
as `false` are each caught. The real page and the scheduler's legs are
`GraphTemplateTests.stepHighlightsTheNeighbourhood` (NatterCanvasTests) and
`VoiceSessionPresentationPanelTests`; the app was not launched with a spoken
`present` over a graph.

*Added 2026-10-03 (natter#215, owner's live check):*
`SystemPromptCompositionTests.presentIsIntroducedAsDrivingPanels` pins the
addendum's first sentence, not the addendum as a whole, because every older pin
matches a later clause and passed on the lines-only wording. Mutation-checked
2026-10-03: the previous wording restored makes this test fail (8 expectations)
and nothing else in the suite; the same check on `present`'s tool description
fails only `PresentationPanelStepTests.descriptionOpensOnPanels` (NatterDisplay,
3 expectations) and leaves the other 19 tests across that suite and
`DisplayMCPServerTests` passing.

*Added 2026-09-28 (natter#204):* `VoiceSessionPresentationTests` (a
presentation completing with its displays in step order, each only after its
step started; barge-in and continuation answering the call before the
interrupt; the `.security` approval hold through the real queue; a dropped
step; stop; a second call refused; the 120 s cap under `ManualClock`; the
turn ending), `VoiceSessionDisplayChannelTests.presentOverTheSocket` (the
presenter end to end), `SystemPromptCompositionTests`, and
`AppModelDisplayRequestTests.linesReachTheSelection`. After natter#204's QA
(2026-09-28) the same suite also pins the display sink's per-step side
effects: `effectsRule` (pure), `visibleWindowIsNotReopened`, and
`samePathDoesNotRefresh` (against a temp git repository).

*Added 2026-10-03 (natter#206 phase B):*
`VoiceSessionDisplayChannelTests.showOverTheSocket` (a show over the real
socket reaches the client as `displayRequest` for its panel; a show naming no
panel gets a minted one), the third sentence in
`SystemPromptCompositionTests`, and `AppModelCanvasTests` over
`StubCanvasHost` (a show opens, selects and renders; a repeat replaces in
place; a visible window is not re-opened; a ninth panel closes the least
recently shown; an elided show; re-render after a recovery; a new engine
closes every panel; and the `.security` `errorStatusOnlyChangesTheFixedState`,
INV-CANVAS-status-never-speaks-or-approves's `verified_by`).
`TempAppSupport` builds every test `AppModel` over stub canvas panels, so no
`AppModel` test starts a WebContent process.

*Added 2026-10-03 (natter#214):* `AppModelDiffCanvasTests` over
`StubCanvasHost.diffPanel` (`show_diff` and `present` steps reach the
Workspace panel's `step` in order; a step before the tab appears waits for
it; a scratch repository's git diff reaches `render`; edits newest first;
recovery and quit; the `.security` `errorStatusOnlyChangesTheFixedState` for
the diff panels) and `DiffTemplateDataTests` (the template's document, the
omission rule, the step payload). `TempAppSupport` gives every test
`AppModel` stub diff panels as well. `VoiceSessionPresentationTests` is
unchanged: the scheduler still emits one `showDiff` per step.

*Added 2026-10-03 (natter#205):* `VoiceSessionShowFileTests` (`.security`,
INV-DISPLAY-read-never-wider-than-agent's `verified_by`: forbidden and
missing paths over the real socket get one message and no display request
is broadcast; an allowed one arrives relative to the workspace; no
workspace refuses), `VoiceSessionPresentationPanelTests` (panel steps fire
at their own playback start, in order, a repeat fires nothing; a refused
script speaks nothing), `WorkspaceFileReadTests` (`.security`: the app's own
read refuses again, re-checks the opened file, caps and detects binary
content) and `AppModelShowFileTests` (a code panel titled by the file's
name with natter's read; the app's refusal shows the fixed notice; panel
steps reach the panel's `step` in order and select its tab; an unknown
panel is ignored; recovery re-applies the last step).
`VoiceSessionPresentationTests` is unchanged.

*Added 2026-10-04 (natter#228):* `CanvasPanelArchiveTests.swift`, over the same
`StubCanvasHost` — `CanvasPanelArchiveTests` (closing kills the process;
archiving gives up the web view and keeps the data; unarchiving renders that
data in a fresh view; archived panels do not count toward the eight; eviction
still takes the least recently shown live panel; a `show` to an archived panel
brings it back; an archived elided panel stays elided; `closeAll` takes the
archive too), `CanvasPanelArchiveWhileLoadingTests` (a panel archived before or
while its `show`'s data arrives keeps that data, and renders it once when
unarchived; archiving again before the unarchive renders makes no web view),
`CanvasPanelListOrderTests` (the list's newest-first order and
`shownAt`), `AppModelCanvasArchiveSelectionTests` (a `show` to an archived
panel selects it without re-fronting a visible window; a new engine closes the
archive as well) and `CanvasThemeTokenTests` (the theme tokens `CanvasTheme`
sends are the ones the kit's `theme.js`/`theme.css` declare). `StubCanvasHost
.store` takes a clock, standing still by default so a `CanvasPanelState`
compares against a literal. They ran and passed on macOS on 2026-10-04
(`scripts/swift-test-checked.sh`), and each was mutation-checked the same day;
natter#228's PR body (#229) has the table.

*Added 2026-10-03 (natter#211):* `VoiceSessionAgentNoteTests` (a barge-in
during step 2 of 4: the next send carries the note, with "2 of 4" and step
2's text, beside the user's unchanged words; it is taken once; the
transcript holds only the user's words; a completed presentation leaves no
note; a continuation leaves one) and `AgentNoteTests` (which ends leave a
note; the wording for each position). `VoiceSessionPresentationTests.Rig`
takes an optional reply script; its tests are unchanged.

*Added 2026-10-03 (natter#223):* `WorkspacePrivateFoldersTests` (`.security`,
21 tests): the Workspace tab's git read leaves out what lies under the
conversation's private folders (INV-DISPLAY-read-never-wider-than-agent, item
4), against a real repository in a temp folder. It includes `AppModel` binding
the folders and rebinding them after a settings change, with the page's own
payload checked. NatterApp's README has the list.

*Added 2026-10-09 (ADR 0021, part B):* `ReplySayTests.swift` (6 suites, 37
tests, a parameterised test counting once; 7 suites and 40 tests since 2026-10-10,
when `ReplySayLinkTests` was added) and `ReplySayAgreementTests.swift` (1 suite, 2
tests of 52 cases; 71 since 2026-10-10) over NatterApp's `ReplySay`; NatterApp's
README has the grammar. `ReplySayStrippingTests`: what is left out and what is not (a say
after a fence, a line inside a paragraph, a say in the middle of a line, behind
quote and list markers, several, empty, only a say, inside a say, tag spellings,
texts with no say, CRLF). `ReplySayCodeTests`: a say stays in a fence of every
kind, what closes a fence, list-item, quoted and unclosed fences, a fence marker
that does not start its line's content, a code span read within its line.
`ReplySayStreamingTests`: every prefix of a sample whose says hold words that
must never show, and the start of a tag held back where a line's content starts
and shown elsewhere. `ReplySayGeneratedTests`: every prefix of replies generated
from words and says, against how they were built. `ReplySayRangeTests`: the
removed ranges agree with `shown`, and 3,000 random replies are read only by
leaving bytes out. `ReplySayBubbleTests`: the bubble reads what the shown text
reads, the fallbacks included. `ReplySayAgreementTests`: the inputs of part A's
`SpokenReplyFilterSayTests`, `SpokenReplyFilterFenceTests`, its table cases,
`SpokenReplyFilterHoldBackTests` (whole) and its sample replies
(`claude/spoken-reply-filter` at 9befddc, part A's final commit, read 2026-10-10;
b32887e until then), with what the bubble must show, so that the bubble hides
exactly what the filter narrates; it holds the two rules the filter added after
its review (a `</say>` closes a `<say>` even inside a code span that was never
closed, and, since 9befddc, inside a link's or an image's label or destination,
where the link it cuts is no link). Mutation-checked
2026-10-10 against the committed code: 38 one-line breakages of the strip, run
with the other ReplySay suites, with the number of tests each broke in brackets
(a closed element is not taken out [27]; a say with no closing tag is shown [6];
the start of a tag at the end is not held back [5]; any '<' near the end is held
back [1]; only a lone '<' is held back [5]; a say is an element wherever it
stands, mid-sentence too [6]; a say is an element only at the very start of its
line [7]; a quote marker is not skipped [5]; a list marker is not skipped [7]; a
number may have any number of digits [1]; a list marker needs no blank after it
[1]; '+' is not a bullet [1]; ')' does not end a number [1]; no fences are
recognised [8]; tilde fences are not recognised [2]; two marks make a fence [1];
a backtick fence's info string may hold backticks [1]; a fence is closed by any
run of three [1]; a fence is closed by either mark [1]; a closing fence may have
text after it [1]; a closing fence may not be quoted [1]; a closing fence may
not be indented [2]; a carriage return is not a blank [1]; a line start is never
noted [20]; a line's content start is kept for the next line [21]; the removed
ranges end one byte early [6]; the text after the last range is dropped [28];
the scan runs past '<' without looking [7]; the scan runs past line feeds
without noting them [16]; every reply is shown as nothing [55]; a say inside a
say closes at the last closing tag, not the first [7]; a fence is never closed
[9]; the bubble reads the reply, not the shown text [5]; the link-definition
fallback shows the reply, say and all [1]; the underscore fallback shows the
reply, say and all [1]; the nothing-visible fallback shows the reply, say and
all [1]; the link-definition check reads the reply, not the shown text [1];
(test) the old fuzz assertion: any non-blank reply shows something [1]), each
failing at least one test (the counts are from before the agreement tests were
added; one breakage did not compile as first written and was run again); and 21
of them against the agreement tests alone, 20 failing at least one of its two
tests (the one that survives, the start of a tag at the end not being held back,
is outside the filter's corpus and is caught by `ReplySayStreamingTests`).

*Added 2026-10-10 (ADR 0021, part B, after part A's final commit 9befddc):*
`ReplySayLinkTests` and 19 cases in the agreement corpus. While it narrates, the
filter ends a link's or an image's label or destination at a `</say>`: the tag
closes the narration wherever it stands, the link it cuts is no link, what is
before the tag is narration as written and what is after it is prose as written
(`<say>[a </say> b](c) d` speaks and shows ` b](c) d`). The strip never read links
and ends a say at its first tag, so it already did the same. A differential fuzz
cannot see what a cut link becomes, because that text is brackets and a
destination, which carry no marker word, so these say it: the strip shows what
follows the tag as it stands (`aCutLinkIsText`, six replies: a label, an image, a
destination, a nested link), the bubble's reading of it is the same text with no
link in it, a link that closes before the tag or a tag that is not `</say>` goes
with the say (`aLinkInsideASay`), and with no say open a `</say>` in a link or an
image is text there (`noSayOpen`). The every-prefix tests have a say that ends
inside a label. Mutation-checked 2026-10-10 against the committed code: 6
one-line breakages of the strip, each failing at least one test, the new ones
among them (the number of tests each broke in brackets): a closing tag directly
before ')' does not end the say, as the filter did before 9befddc [2]; a closing
tag inside a label that is not closed yet does not [4]; a say ends at the last
closing tag on its line [5]; the rest of the line after the tag is dropped when it
holds a ']' [4]; a closing tag after a ']' or '(' in the say does not end it [4];
a closing tag with no say open is removed when anything but a blank stands in
front of it [9].

*Added 2026-10-11 (natter#269):* `ReplySayCompletenessTests.swift`, over `ReplySay` read
with `isComplete` and the bubble that passes it. `ReplySayCompletenessTests`: a complete reply
that ends in `<`, `<s`, `<sa` or `<say` where a line's content starts shows it, as the speech
filter speaks it, alone, after a line, behind a list or quote marker and an indent; and
completeness changes nothing else (an unclosed `<say>` and a `</say>` begun inside one stay
hidden, a fence and a mid-line tag stay shown); a complete reply that is only a begun tag has
segments, and so a bubble; a reply's copy follows the bubble. `ReplyCompletenessCacheTests`: the
cache reads a text once as arriving and once as complete, and an `AssistantReplyView` of a
complete reply is not equal to one of the same text still arriving. The suites above ran
unchanged against the `ReplySay` that is now derived from the speech filter (NatterSpeech's
README, natter#269), and so did the agreement corpus, which stays as the regression test of the
two readings' cases. The differential fuzz is in NatterSpeech's own tests
(`ReplySayReferenceFuzzTests`). Mutation-checked 2026-10-11; the list is in natter#269's PR body.

*As implemented 2026-10-11 (natter#251):* `ReplySay` moved from NatterApp to
NatterSpeech, so that `natter chat` strips a reply with it too (NatterSpeech's
README has the reasons). The suites above did not move.
`ReplySayTests.swift`, `ReplySayAgreementTests.swift` and
`SystemPromptCompositionTests.swift` each gained `import NatterSpeech`, which
this target was already allowed (`testExtra`). Two doc comments that named
NatterApp as `ReplySay`'s home were corrected. No test's body changed.

`SystemPromptCompositionTests` gained four tests and changed one (ADR 0021,
part B): `routingNeedsAChannel` (the size, the routing and the sentence after
showing appear only with a channel, the short-snippet rule always, at both
capabilities),
`routingNamesEachTool` (each kind of thing too big for a reply goes to its own
tool by its full name, a change you made to `show_diff` or `present`, and the
last sentence closes the routing), `theTagTheBubbleLeavesOut` (the tag the prompt
asks for is the one `ReplySay` leaves out: the one place the two modules meet)
and, since 2026-10-10, `aTagInsideASentenceIsText` (the tag the prompt forbids
inside a sentence is shown there as text);
`channelAppendsTheSentence` now expects the display sentences and then the
routing sentence. With `VoicePromptTests` (NatterAgent) and
`LaunchArgumentsTests.addendumJoinsCleanly`, mutation-checked 2026-10-10 against
the committed text: 15 one-line breakages of the prompt constants and of
`systemPrompt(for:)`, with the number of tests each broke in brackets (the old
ban comes back: 'No markdown, no lists, no code blocks' [2]; 'shown as text and
spoken aloud' is dropped [1]; 'fenced code block' is dropped [1]; 'on its own
line' is dropped [1]; 'Never read code aloud' is dropped from the base [2]; the
coding addendum no longer points at a fence and a <say> [1]; the base names the
size limit [1]; a newline inside the base prompt [2]; the base ends without a
full stop [2]; 'no emoji' is dropped [1]; the routing sentence is appended with
or without a channel [2]; the routing sentence is never appended [2]; the
routing sentence comes before the display sentences [2]; the routing sends a
file to show_diff [1]; the prompt asks for another tag, <speak> [2]), each
failing at least one test. A second round the same day, for the independent
review's two wording changes: 9 breakages, each failing at least one test
("Never put it inside a sentence." is dropped [2]; the sentence also comes first,
before the tag it is about [1]; the routing says "a change" again [1]; the "(or
present when you walk them through it)" clause is dropped [1]; the clause names
show_diff again [1]; the closing sentence is dropped [2]; the closing sentence is
appended with or without a channel [3]; the base prompt carries the closing
sentence [2]; the bubble hides a tag inside a sentence [1]).

*Added 2026-10-09 (natter#188):* the `Reply*` suites over NatterApp's reading of
an assistant reply as Markdown (NatterApp's README has the design and what was
not observed); 68 tests in 9 suites. `ReplyLinkSchemeTests` and
`ReplyLinkHostNoteTests` guard link honesty (natter#188) and are deliberately
not `.security`, which CONVENTIONS section 6 keeps for the approval path and its
kin. The first: only http, https and mailto links are clickable, over 36 refused
destinations (entity-encoded, upper-cased, relative, host-less, mailto without
an address, a mailto whose domain outside ASCII holds a path, a port or a query,
and a web host written with percent-escapes, which `URL.host` hands back decoded
as a Cyrillic letter, a line break, a slash, a bidirectional override, a space
or a colon, among them), hosts as they are written in practice that stay
clickable (a port, an IPv4 and an IPv6 address, an underscore, punycode, a
trailing dot, userinfo), a bare URL with an escaped host that stays text, and a
1,500-reply fuzz of hostile links, read from the `AttributedString` the bubble's
`Text` is given and not from what the parser said. The second: the note after a
link names the destination's host unless the label is one word that is that
host, over a table of 49 labels and destinations (a bare URL, `www.`, case and a
trailing dot; prose; a label that reads like another address, with the userinfo
trick, a host in the path, and a longer, shorter or deeper host; a host outside
ASCII; a mail address outside ASCII, which shows its `xn--` form under a label
in the same letters and under an ASCII one; a line break, a control character, a
space or DEL in a mail address, written `%XX`, with both ends of visible ASCII
pinned (`!` and `~` as they are, the space and DEL as `%XX`); the parts a mail
link pre-fills, named once each, sanitized, four at most; format characters
(Unicode Cf) in a label; a label of more than one word), a test that a mail
address holding 200 line breaks or 200 spaces is shown on one line, in full,
with the link as its author wrote it, and a sweep of every label against every
destination that the real host is readable beside each link, in visible ASCII
for a mail address that has anything outside it. `ReplyBlockStructureTests` and
`ReplyInlineStyleTests` pin the blocks and styles (a list that a code block
interrupts keeps its numbers, an HTML block between paragraphs is shown, a table
is its rows, a soft break stays a newline). `ReplyStreamingTests`: after every
prefix of a reply no letter is lost, text the parser reads to nothing and a
reply with a link reference definition are shown as written, constructs opened
and not closed show as typed, and 2,000 random replies render.
`ReplyUnderscoreTests`: an underscore makes no emphasis in prose (`__init__`,
`snake_case`, `_x_`, `___y___`), a star still does around underscores, a code
span and a fence keep them verbatim, a link's label and URL, a bare URL, an
angle autolink and an address with underscores come out whole, a backslash
before one is shown, and at every prefix of a sample every underscore written so
far is shown; a reply that holds a stand-in for an underscore takes another, and
one that holds them all is shown as written. `ReplySegmentTests` (what is one
`Text`, so one selection), `ReplyMarkdownCacheTests` (read once, least recently
used out first, the byte budget, a streamed reply does not push out a drawn row)
and `AssistantReplyViewTests` (equal by text). Mutation-checked overnight,
2026-10-09 into 2026-10-10, against the final code: 63 one-line breakages, with
the number of tests each broke in brackets (the scheme check lets any scheme
through [3]; no host note [12]; a host not lower-cased [3]; www. kept [1]; a
trailing dot kept [1]; no xn-- rule [2]; no format-character rule [2]; a label
of several words may be the host [1]; a host that contains the label's counts as
the label's [3]; a label that contains the destination's host counts as it [1];
a web host with a percent-escape linked [2]; a web host with an underscore
refused [2]; a web host with a hyphen refused [2]; a web host with a digit
refused [3]; an IPv6 address refused [1]; an address host that is more than an
address linked [1]; a mailto with an empty local part or domain [1]; a mail
domain left outside ASCII [2]; an xn-- mail domain not flagged [2]; a mail local
part left as it is [4]; a mail domain left as it is [3]; control characters in a
mail address shown as they are [3]; a space in a mail address shown as it is
[2]; DEL in a mail address shown as it is [2]; a tilde in a mail address written
%7E [2]; an exclamation mark in a mail address written %21 [2]; a mail query
ignored [2]; a pre-filled mail link needing no note [2]; mail query names shown
as they are [1]; mail query names not limited [1]; a mail query name listed
twice [1]; a mail domain with a path or a port taken for a host [1]; an ASCII
mail domain held to the host check [2]; the note clickable [13]; soft breaks as
spaces [3]; no ' | ' between cells [2]; no fallback for text that parses to
nothing [4]; no guard for a link reference definition [2]; runs with no block
dropped [1]; images as links [1]; every number 1. [3]; one bullet for every
depth [2]; a bullet on an item's second paragraph [1]; a code block's final
newline kept [6]; no heading font [1]; a table cell as a block of its own [3];
one Text per block [4]; every gap one newline [3]; an unstyled quote mark [1]; a
cache that never hits [5]; a cache that ignores recency [2]; a cache that
ignores its capacity [1]; a cache that ignores its byte budget [1]; a cache that
evicts the newest [2]; underscores handed to the parser as they are [7]; the
swap not undone in a run's text [9]; the swap not undone in a link's URL [1]; a
stand-in used without checking it can be undone [1]; stand-ins that are not
letters [2]; a reply holding every stand-in parsed as it is [1]; a view never
equal to itself [1]; the text of quotes dropped [6]; the text of struck-through
words dropped [2]), each fails at least one test. Two survived on the first full
run of the link tests (a label of several words may be the host, and a label
that contains the destination's host counts as it); their cases were added and
both are caught. The bubble's look was rendered offscreen only.

*Added 2026-10-09 (natter#242):* `TranscriptCopyTests.swift` over NatterApp's
`TranscriptCopy`: `TranscriptCopyTextTests` (a message copies its raw text,
Markdown and edges included; a notice copies nothing; a turn with no text has
nothing to copy), `TranscriptCopyMarkdownTests` (each turn labelled by its
speaker, in order, one blank line apart; notices and turns with no text left
out, so a reply that has not started leaves no label; an empty conversation, one
of notices alone and one whose only reply has not started copy as an empty
string; a turn keeps its line breaks, its edges and its Markdown source) and
`TranscriptCopyEnablementTests` (Copy Conversation is enabled exactly when its
copy is not empty). 14 tests in 3 suites, passing on macOS on 2026-10-10
(`scripts/swift-test-checked.sh`, 19 of 19 test targets). Mutation-checked on
2026-10-10 against the final `TranscriptCopy.swift`: 16 single-edit breakages,
each failing at least one test (the list is in the commit that re-ran them,
9d65cd8). The copy control, the context-menu item and the Edit menu item are
view code and are not tested here. This module's own source is unchanged.
*Added 2026-10-11 (natter#242 integrated with ADR 0021 part B):*
`TranscriptCopySayTests` in the same file (4 tests; 18 in 4 suites in all): a
reply's copy and Copy Conversation leave its `<say>…</say>` sections out, a reply
that was only spoken copies nothing, a user's `<say>` copies as typed. Its
mutation check is in NatterApp's README.

*Added 2026-10-09 (natter#147):* `MessageDraftTests.swift` —
`MessageDraftReturnKeyTests` and `MessageDraftOutgoingTextTests`, over
NatterApp's `MessageDraft` (the message field's Return decision and the text a
draft sends). NatterApp's README has the list.

*Added 2026-10-09 (natter#240):* `MessageDraftTests.swift` —
`MessageDraftHistoryTests`, over NatterApp's `MessageDraft.recall` (Up and Down
recall the chat's own user messages: the keys, the browsing position, and the
modifier and marked-text pass-through). NatterApp's README has the list.

*Added 2026-10-09 (natter#247):* `EmptyTranscriptViewTests` (NatterApp's `EmptyTranscriptView`, tested from this target): `howToTalk` gives its own sentence for each mic mode, with and without a running session (one parameterized test, six cases); `summary` names the model, folder and mic mode in that order, and leaves out a missing or empty model or folder with no stray separator; `folderName` gives the last path component, and nothing when no folder is set; `isShown` shows it only while the transcript is empty and no partial text is showing (three tests). The view is NatterApp's, and its README has the list.

*Added 2026-10-09 (natter#244):* the find suites over NatterApp's search of the
open conversation (NatterApp's README has the design and what was not observed);
47 tests in 5 suites, none `.security`. `TranscriptSearchMatchingTests` (9):
case and diacritics are ignored whichever side has them, a letter typed as one
character finds the same letter typed as a base and an accent, a notice never
matches, an empty query matches nothing and any other is taken as typed (spaces
included), matches come back oldest first, a turn holding the query several
times is one match, the raw text is what is searched (markup and a link's
destination included, as v1 documents), and a reply that gains the word as it
streams starts matching as the same turn. `TranscriptSearchNavigationTests`
(11): next and previous wrap both ways, a single match is its own neighbour,
nothing shown yet, which match the count calls current, and what typing does to
it (`settle`: it stays while it matches, else the first match after it, else the
newest). `TranscriptSearchFoldingTests` (4): the fold gives
`range(of:options:)`'s answer on 40,000 seeded random pairs of ordinary text
(ASCII, accents composed and not, Greek, CJK, typographic punctuation), the
plain cases and the ends of the text, the characters that fold to several
letters (pinned as the behaviour, since there it differs from Foundation's
search), and a query that folds to nothing. `TranscriptFindTests` (19): the
newest match is current first and typing scrolls to it; typing on does not
scroll again; a match that arrives while the bar is open changes the count and
moves nothing, and never asks for a scroll; a step starts from the match the
count shows; stepping wraps and every step is a new scroll request, onto the
same turn too; a closed bar finds nothing and steps nowhere; closing forgets the
query and the folded text; a token is never reused; a draw folds only the turns
that changed and a keystroke folds none (`turnsFolded`); a turn that is gone is
not counted. `FindCommandsTargetTests` (4): the Edit menu's Find commands reach
a chat's bar only while its window is the key window, with two chats on screen
they reach the one that is key, a chat that went off screen is not reached, and
the model holds a bar weakly. Mutation-checked 2026-10-10 against the final
code: 40 one-line breakages, 39 of which fail at least one test, with the number
of tests each broke in brackets (no case folding [5]; no diacritic folding [4];
notices are searched [9]; assistant turns are not searched [17]; empty query
matches every user/assistant turn [1]; matches newest first [5]; query is
trimmed [1]; a query as long as the text is not found [5]; an empty needle is
found [0]; the haystack is not folded [3]; shown ignores the current match [4];
shown falls back to the oldest [1]; next does not wrap [2]; previous does not
wrap [2]; next and previous swapped [6]; with nothing shown, next starts at the
newest [1]; settle goes straight to the newest [3]; settle searches from the
start, not from the previous match [4]; position is zero-based [5]; the current
match is marked like the others [1]; matching turns are not marked [2]; typing
always asks for a scroll [1]; typing never asks for a scroll [4]; a jump reuses
the last token [3]; closing keeps the query [3]; closing keeps the folded text
[1]; a closed bar still finds [1]; a closed bar still steps [1]; opening an open
bar does not ask for the keyboard [1]; tokens restart after a close [1]; a turn
arriving moves the current match and scrolls [1]; step starts from the stored
current, not the shown one [1]; a changed turn keeps its old folded text [1]; a
new query keeps the old answers [2]; a new query folds the conversation again
[1]; notices are folded [8]; the Find commands act on a chat whose window is not
key [3]; only the newest chat is reachable [2]; a chat that went off screen is
still reached [1]; the model holds find bars strongly [1]). The one that
survives is equivalent: without the empty-needle guard in `contains`, `memmem`
returns no match for an empty needle on macOS 27.0.1 (probed), so the guard is
portability. The bar, the outline, the Edit menu items and the Space guard in
`KeyMonitor` and `ControlsBar` are view code and untested; they were exercised
in scratch harnesses, not in the app (NatterApp's README).

*Added 2026-10-11 (natter#135):* `VoiceSessionReadAlongTests` drives the real pipeline over the
presentation tests' rig (a gated synthesizer and an audio backend that holds each sentence in
`play`) and reads the published frame: each reply sentence lights its own raw text in its row
while it plays and the highlight stays between sentences, goes once a finished reply has
played; a barge-in leaves it on the sentence it cut off until the next send; narration lights
the fence it narrates; the trimmed rest a block ends with lights too; a sentence that fails
synthesis leaves the queue, and when that drop lands after the rest has played it is what
clears the highlight (and dirties the frame); a `present` step unlights it. `ReplyReadAlongTests` (over NatterApp's
`ReplySourceMap`): plain prose lights exactly itself; emphasis, code spans, headings, list and
quote markers are skipped; a link lights its label and note and not its destination; an
entity, an escape and an underscore are found; offsets are the raw reply's after a `<say>` and
across emoji; a fence lights its box and a table its rows whole; lighting changes only the
background; the cache reads a reply once however often the highlight moves; the view's
equality includes the range; and 60 generated replies through the real speech filter and
sentence buffer, where each sentence lights exactly the marker words of the raw text it covers;
an entity decoded where it stands with the same character further on; the same words said and
then shown; and that nothing drawn carries the map's marks.
Mutation-checked 2026-10-11; the list is in natter#135's PR body.

## Open hazards

`INV-G2-handle-await-free` and `INV-G3-stop-await-free` are enforced at
`VoiceSession.handle(_:)`/`stopInternal()` directly (both declared
non-`async`); `INV-EPOCH-double-check` is verified end to end through this
module's `VoiceSession` via `NatterReplayTests`. See
`docs/invariants/INDEX.md`.

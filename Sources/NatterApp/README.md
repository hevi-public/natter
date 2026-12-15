# NatterApp

> Verified against source: 2026-09-26, commit ac67319, by Claude (PR #180 over natter#43: every test that builds an `AppModel`, `AppModelStopPhaseTests` included, goes through `TempAppSupport`; natter#22's `ChatModelPersistsTests` added over e4bdad0, 2026-09-26); dependency section re-verified 2026-09-26 against eca8356 by Claude (direct-imports follow-up to natter#160); Changes window (ADR 0017) added 2026-09-27 over b009cdf by Claude; display-channel note added 2026-09-28 over bac1aae by Claude (natter#202 phase B, ADR 0018); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); natter#206 phase B notes added and restamped 2026-10-03 over e77d0c2 by Claude (the Display window and its canvas tabs); natter#214 notes added and restamped 2026-10-03 over 3a7f0e3 by Claude (both diff tabs render through the canvas `diff` template); natter#205 notes added and restamped 2026-10-03 over 81ae0e1 by Claude (`show_file`, `WorkspaceFile`, panel steps); natter#215 note added and restamped 2026-10-03 over 21ca1c0 by Claude (`AppModelPresentStepTests`); natter#228 notes added and restamped 2026-10-04 over db48282 by Claude, after a rebase onto `claude/canvas-d3-215`, a build and a full `scripts/swift-test-checked.sh` run on macOS (the panel list, close and archive, and archiving while a `show` is loading); how the window looks was not observed; natter#223 notes added and restamped 2026-10-03 over 864e000 by Claude (the Workspace tab reads under the private folders); restamped 2026-10-05 over e2e5fa1 by Claude (natter#232: the Display window's look confirmed by Hevi, dated in place); natter#188 notes added and restamped 2026-10-09 over 72a1d02 by Claude (assistant replies are read as Markdown, with honest links; rendered offscreen in a scratch harness, light and dark, but the app was not launched and a link was not clicked); natter#188 link rules revised and restamped 2026-10-10 over 3c22fa6 by Claude (a mail address in visible ASCII, a web host with a percent-escape not linked; probed and rendered in scratch harnesses, the app not launched); ADR 0021 part B notes added 2026-10-09 and restamped 2026-10-10 over bd718b4 by Claude (`ReplySay`: the bubble leaves out `<say>…</say>`; the prompt now lets a reply carry Markdown, so the "plain text" notes below are corrected in place; the app was not launched and no agent has written a `<say>` yet); the prompt's never-inside-a-sentence rule cross-referenced and restamped 2026-10-10 over 1587d79 by Claude (this module's own source is unchanged); the agreement corpus moved to part A's final commit and the cut-link cases added, restamped 2026-10-10 over df1fd89 by Claude (a differential fuzz against 9befddc: no disagreement; this module's own source is unchanged); natter#242 notes added and restamped 2026-10-09 over 9d65cd8 by Claude (copy per message and Copy Conversation, with the empty-turn rule, the VoiceOver hiding, the focused value that names the conversation and the Copy Message name: built, tested and rendered offscreen, but the app was not launched and nothing was hovered); natter#242 copy of a reply's shown text added and restamped 2026-10-11 over c27b898 by Claude (`TranscriptCopy.text(of:)` copies `ReplySay(turn.text).shown`, `TranscriptCopySayTests`; tests run, the app not launched); natter#147 notes added and restamped 2026-10-09 over 72a1d02 by Claude (the multi-line message field; build and full `scripts/swift-test-checked.sh` run on macOS 27.0.1, the field driven in a scratch harness, the app not launched); natter#240 notes added and restamped 2026-10-09 over 03ebdc7 by Claude (the Up/Down recall; `swift build` with no warnings in the touched files, the full `scripts/swift-test-checked.sh` run at 19 of 19 targets, and a mutation check of its 16 tests; no key event sent, the app not launched); natter#247 notes added and restamped 2026-10-09 over 4feec59 by Claude (the empty-transcript placeholder, `EmptyTranscriptView.swift`; how it looks was not seen live); natter#247 review changes restamped 2026-10-09 over the review-fix commit on top of ee9d008 by Claude (partial text now hides the placeholder; the sub-bullet in the As-implemented note lists the rest); natter#245 note added and restamped 2026-10-09 over 72a1d02 by Claude (`appendUnsentSpeechNotices` stamps its row; nothing else here changed); restamped 2026-10-10 over 72a1d02 by Claude (natter#246, #187: the controls row's arrangement, the window floor's width budget and the chat column's declared minimum, measured and rendered in scratch harnesses and held by two new suites; not seen in the running app); natter#244 notes added and restamped 2026-10-10 over bd718b4 by Claude (⌘F searches the open conversation; the bar, the keys and the Edit items were driven with synthetic key events in scratch harnesses, the app was not launched and nothing was typed on a real keyboard); ADR 0022 notes added and restamped 2026-10-10 over 32babd0 by Claude (`StatusCapsule` and `ApprovalCardView` take their look from `NatterStyle`; `swift build`, the new tests and the architecture check ran on macOS 27.0.1, and the two views were rendered before and after in a scratch harness, on a2489b7; 0d8240f adds one `.id` and was not re-rendered, its effect on view identity was checked by a scratch probe; the app itself was not launched); ADR 0022 iteration 2 notes added and restamped 2026-10-10 over 218b52e by Claude (`ApprovalCardView`, `StatusCapsule` and `QuickConfigBar`: `swift build`, a full `scripts/swift-test-checked.sh` (20 of 20 targets) and `scripts/check-architecture.py` ran on macOS 27.0.1 / Swift 6.4; the view identity of the capsule and the card was checked by a scratch probe on the real view code with no window shown, and the barge-in picker was drawn offscreen before and after; glass cannot be drawn offscreen, so no tint was seen, and the app itself was not launched); ADR 0022 iteration 2b notes added and restamped 2026-10-11 over ae2d365 by Claude (`SettingsSheet` and `ConversationSidebarView`: a clean `swift build` whose warnings are those of a clean build of 868abd4, a full `scripts/swift-test-checked.sh` (20 of 20 targets), `scripts/check-architecture.py`, `scripts/check-invariant-refs.sh` and `scripts/gen-views.sh --check` ran on macOS 27.0.1 / Swift 6.4; the real sheet and the real sidebar row were drawn offscreen before and after, and the real context-menu block was read as the `NSMenu` SwiftUI builds from it, with no window ever shown; glass cannot be drawn offscreen, so none of the new glass was seen, and the app itself was not launched); ADR 0022's F4 and F11 notes added and restamped 2026-10-11 over 005d644 by Claude, restacked onto iteration 2b at 4c8d842 (`ChatView`'s Display toolbar item is `Label("Display", concept: .display)`; `EmptyConversationView` has a New Chat button, `Label("New Chat", concept: .newChat)`, that calls `AppModel.newConversation()`; `ConversationSidebarView`'s New Chat button draws `newChat` too; a fresh `swift build` and `scripts/swift-test-checked.sh` (20 of 20 targets) ran on macOS 27.0.1 / Swift 6.4; nothing was rendered and the app itself was not launched); `ReplySay` moved to NatterSpeech and restamped 2026-10-11 over 5b7e827 by Claude (natter#251; `ReplyMarkdown.swift` gained the import, the README's claim that NatterApp does not import NatterSpeech corrected in place); natter#135 notes added and restamped 2026-10-11 over efd403f by Claude (the read-along highlight: `ReplySourceMap`, `ReplyRendering`, `AssistantReplyView`'s `speaking`; rendered offscreen, light and dark, and measured in an offscreen copy of the layout-loop probe; the app was not launched); natter#240 recall setting added and restamped 2026-10-11 over 87c3a5d by Claude (`AppPreferences.recallIncludesSpoken`, default on, and `MessageDraft.recall`'s `includeSpoken`; `swift build` with no new warnings against a build of 32901b8, the full `scripts/swift-test-checked.sh`, and a mutation check of its eight new tests; no key event sent, no window shown, the app not launched); natter#269 notes added and restamped 2026-10-11 over 32901b8 by Claude (`ReplySay` derived from the speech filter; `ChatTurn.isComplete` through `assistantRow`, `AssistantReplyView`, `ReplyMarkdownCache` and `TranscriptCopy`; build and tests run, nothing rendered, the app not launched); ADR 0023 notes added and restamped 2026-12-02 over 1a10302 by Claude (GitHub Copilot CLI as a second harness); per-agent rules, the `rm` refusal and no Full agent for Copilot added and restamped 2026-12-02 over 524d0fc by Claude (ADR 0023 decisions 5 and 8, owner decisions of that day); Session notes added and restamped 2026-12-15 over 10cbd0d by Claude (`session-notes.json`, `SessionNotesStore`, `AppModel.sessionNotes`, the sheet's Session notes section and `SettingsSheet.Applied`; `swift build`, the full `scripts/swift-test-checked.sh` and a mutation check of the new tests; no window shown, the app not launched)

## Purpose

The SwiftUI app (macOS), bundled as `dist/Natter.app` by `make-app.sh`. Since
PR 8.1 every type it used to reach through `SpeechChatCore`'s façade is
imported from the module that declares it: `NatterProtocol` (wire types),
`NatterClient` (`ClientViewState`, `ConversationViewModel`,
`ClientAudioConfig`, `EngineLifecycleCoordinator`), `NatterApprovals`
(`PermissionRuleStore`, `ApprovalResolved`), `NatterAgent` (`ChatTitler`),
`NatterComposition` (`VoiceSession`, `ChatConfig`, `EngineFinalState`,
`InProcessComposition`). `AppModel` is the app's own state machine —
776 → 661 lines once `EngineLifecycleCoordinator` (PR 7.1) took the FIFO
lifecycle chain out of it entirely, and it now holds no lifecycle state of
its own. The one lifecycle-shaped property on it, `stopPhase` (natter#43,
ADR 0015), is a `@Published` display mirror of the coordinator's `StopPhase`,
written only by the coordinator's callback. `ControlsBar` reads it: the Stop
button shows a disabled "Stopping…" from the tap until the stop is confirmed,
and every control that needs a running session treats `.stopping`/`.timedOut`
as not running. `EventLoopWaker.swift` is the freeze family's medicine. In the
field, queued MainActor jobs starved for 12–54 s while the main thread sat
parked in `_DPSBlockUntilNextEventMatchingListInMode`, and only real input
woke it (`docs/archive/DEBUGGING-HANDOFF.md`, rounds 5–14). So while a
conversation runs, a watchdog thread posts a synthetic application-defined
`NSEvent` and a WindowServer-routed `CGEvent` 4×/s. The event pump kept
dequeuing those mid-freeze, so they also carry the UI rescue path:
`KeyMonitor.swift` calls `drainLatest()` on each one (verified in
`EventLoopWaker.swift` and `KeyMonitor.swift`, 2026-09-24). That thread
body is why warnings are NOT treated as errors for this target alone —
three remain there on purpose, in code that reasons about what may run off
the main actor mid-freeze.

*Corrected 2026-09-24:* this paragraph used to call the waker "issue
#31/#32's medicine". #31 was a different bug: a runaway SwiftUI layout
loop that crashed the app (`NSException` → `EXC_BREAKPOINT`), fixed in PR
#32 (2026-08-29) by deferring the transcript's `@State` writes out of
AppKit's layout pass — the code that now lives in `TranscriptViewKit`. The
waker is older (commit 2b853f8, 2026-08-25). The two meet in one place
only: #32 moved the follow scroll onto the main queue, which the waker
drains during a freeze (the "trade" comment in
`TranscriptViewKit/TranscriptView.swift`).

*As implemented 2026-09-28 (natter#204):* the Changes window's Workspace tab
highlights a presentation step's lines. `WorkspaceDiffSelectionRequest`
carries a `lines` range from `AppModel`'s display sink, and
`WorkspaceDiffView` passes it to `DiffView` for the requested file only. A
request is now also applied when the loaded file list appears, once per
token: until then only an `onChange` inside the loaded state applied one,
so a request that arrived while the diff was loading, empty, or before the
window existed (the window opening for that very request) was lost.

*Changed 2026-09-28 (natter#204 QA):* a presentation sends one display
request per step, so `AppModel`'s display sink no longer re-reads and
re-fronts on each. Every request still selects (and highlights). The diff
is re-read only when the requested path differs from the previous request
of this engine binding, or no diff has been read yet
(`WorkspaceChanges.hasLoadedDiff`) — otherwise it is already current,
because the transcript sink refreshes it on the agent's activity and every
tool call, the display call included, appends a transcript row
(`Projection.apply`'s `.toolActivity`). `changesOpenRequest` is bumped only
when `changesWindowVisible` is false, the rule the auto-open sink already
followed. The decision is `AppModel.displayRequestEffects`, pure.

*As implemented 2026-10-09 (natter#243, natter#245):* a turn now carries `origin` and `createdAt` (`NatterProtocol/README.md`). Nothing in this module reads them yet *(since 2026-10-11 `MessageDraft.recall` reads `origin`: see the recall-setting note after natter#240's)*; the transcript sink already stores whatever `ConversationViewModel.transcript` holds, so the two fields are persisted with each turn, and a conversation restored from disk hands its stored values back to the engine unchanged. `AppModel.appendUnsentSpeechNotices` is the one place this module appends a row itself (the `[unsent speech: …]` notice in a conversation that is not selected), and it stamps it with `createdAt: Date()`, as the file reads `updatedAt`, since no injected clock reaches it; `ChatTurn.init` cuts that to the whole second the engine's rows carry. The views are untouched: the UI for both issues comes later.

*As implemented 2026-12-02 (ADR 0023):* the quick-config row has an Agent
menu (`QuickConfigBar.harnessBinding`) between Mic and Model, in the same
menu style as its neighbours. Picking an agent goes through
`applyToSelectedChat` like the other per-chat pickers, and because a session
id belongs to the agent that minted it, a chat that changes agent resumes
nothing and has its stored id cleared (`AppModel.resumeSessionID`,
`HarnessSelectionTests.switchingAgentsStartsANewSession`). The transcript
stays on screen; the new agent has not seen it. The Model menu is disabled
for a Copilot chat. With five menus the labelled row no longer fits beside
the sidebar at the window's floor (660 pt), so there the menus are icon-only
and share the second row's width; `ChatViewWidthTests` measured that row
reporting 560.0000000000001 pt of 560 (five equal shares), and
`ControlsRowLayout` now treats a sum within `roundingSlack` of the width
offered as fitting. The row has not been looked at on screen with the fifth
menu in it.

*As implemented 2026-12-02, later the same day (owner decisions):* the
capability menu lists `harness.capabilityLevels`, so a Copilot chat has no
Full agent, and a chat at Full agent that changes to Copilot drops to Edit
(it does not go back up by itself on returning to Claude). Each engine's
`approvalRecorder(for:)` records under that engine's agent, and
`engineReadyConfig` seeds an engine with its own agent's rules only
(`AppModelApprovalRecordingTests.recordsUnderTheAgentThatAsked`).
The settings sheet's rule list shows every agent's rules with the agent's
name on each row, and Remove revokes that agent's rule
(`SettingsSheet.standingRules`). Not looked at on screen.

## Public surface

Not a library — nothing here is `public`. The internally-significant types:
`AppModel`, `ChatStore` extension (mapping a persisted record onto
`ChatConfig`, using `ModelCatalog` and `TTSEngine`), `AppPreferences`,
`ModelCatalog`, `EventLoopWaker`, `KeyMonitor`, plus the view hierarchy
(`ChatView`, `TranscriptView` — composing `TranscriptViewKit`'s shared
modifier stack since PR 7.3 — `ApprovalCardView`, `ConversationSidebarView`,
`SettingsSheet`, `ControlsBar`, `QuickConfigBar`, `StatusCapsule`,
`StemControl`, `ChatTitleHeader`, `EmptyConversationView`, `EmptyTranscriptView`).
Since natter#188 an
assistant's bubble is an `AssistantReplyView`, over the pure `ReplyMarkdown`,
`ReplyBlock`, `ReplySegment`, `ReplyInline`, `ReplyLink`, `ReplyUnderscores`,
`ReplySay` (ADR 0021; in NatterSpeech since natter#251, 2026-10-11) and
`ReplyMarkdownCache`. Since natter#242 a bubble is wrapped in
`CopyableBubble` (its copy control), and `TranscriptCopy` holds what a copy
contains: `text(of:)`, `markdown(_:)`, `canCopy(_:)`, the one pasteboard writer
`copyToPasteboard(_:)`. Edit ▸ Copy Conversation reads the `copyConversation`
focused value (`CopyConversationTarget`, in `ChatView.swift`). Since 2026-10-09
(natter#147), `MessageDraft`, the message field's pure key, send and recall
rules (the recall is natter#240).
Since natter#244 a chat has a find bar:
`TranscriptSearch` (pure), `TranscriptFind` (its state) and the view in
`FindBar.swift`.

*Added 2026-09-27 (ADR 0017, natter#190):* `ChangesWindow.swift` adds the Changes
window, a single `Window` scene with id `changes`. It lists the selected
conversation's `viewModel.fileEdits` newest first and renders the selected one
with `DiffViewKit.DiffView`. `ChangeHunks` maps a `FileEdit` onto `DiffHunk`s,
one per replacement. The window follows the newest edit until a row is picked,
and "Latest" resumes following. It opens from `ChatView`'s toolbar button,
which badges the edit count, or from View ▸ Show Changes (⇧⌘D), and never
opens by itself.

*Amended 2026-09-28 (ADR 0017's amendment):*
- **Tabs.** The window now has two tabs. **Workspace**, the default, shows the conversation workspace's `git diff`. **Agent edits** is the per-call list described above.
- **Why.** The first build stayed empty when the agent edited a README through Bash.
- **Reading the workspace.** `WorkspaceChanges.swift` holds `WorkspaceChanges`, owned by `AppModel` as `workspaceChanges`, and `GitWorkspace`, which runs `/usr/bin/git --no-optional-locks` off the main actor. `bindEngine` points it at each new engine's workspace, and every transcript update schedules a coalesced refresh.
- **Opening by itself.** With `AppPreferences.openChangesAutomatically` on, a changed diff bumps `changesOpenRequest`, and `ChatView` opens the window. The setting is off by default and is set from the window's checkbox or from View ▸ Open Changes Automatically.
- **Toolbar badge removed.** The button no longer badges the edit-call count, which undercounted.

*As implemented 2026-09-28 (natter#202 phase B, ADR 0018):* the agent's own
display requests reach the Changes window too, and always open/select it —
`AppModel` binds `displayRequestSink` on `viewModel.$displayRequest`
(`bindEngine`, per-engine like the sinks above) and publishes
`workspaceDiffSelectionRequest` (path + a monotonic token).
`ChangesWindowRoot` switches to Workspace on a new request;
`WorkspaceDiffView` wraps its file list in a `ScrollViewReader` and
selects/scrolls to the path (a path not in the diff is simply not found —
the existing `selected` fallback to the first file already handles that
without special-casing). Unlike the auto-open sink above, this ignores
`openChangesAutomatically` entirely: that preference gates a passive signal
(the working tree changed on its own); an explicit agent request is a
different thing. `engineReadyConfig` fills in `ChatConfig.displayOptions`
when the caller left it nil — `AppSupportLocator`'s `display/` subfolder for
the socket directory, `natter-display-mcp` built alongside this
executable's own binary (`Bundle.main.executableURL`'s sibling) for the
helper — nil (no display channel) when that binary is missing or not
executable, the normal case for a `swift test`/`swift run` dev build.

*As implemented 2026-10-03 (natter#206 phase B, ADR 0019 item 5):* the
Changes window is the **Display** window (`ChangesWindow.title`; menu View ▸
Show Display, toolbar "Display"). The scene id stays `changes`, so every
`openWindow` call site is unchanged. Its tabs are Workspace and Agent edits,
as before (Agent edits is ADR 0017's and was kept), then one tab per canvas
panel the agent showed, titled with the agent's `title` as verbatim plain
`Text`, never markdown. `CanvasPanels.swift` holds the store, owned by
`AppModel` as `canvasPanels`:
- one `NatterCanvas.CanvasPanel` per `PanelID`, made through an injectable
  factory (`CanvasPanelHosting`), at most `DisplayLimits.maxCanvasPanels`
  (8), the least recently shown closed first;
- closing kills the panel's WebContent process (`CanvasPanel.close`); every
  panel is closed when `bindEngine` binds a new engine and at quit
  (`stopAncillary`); panels are not persisted, as ADR 0017 decided for edits;
- each panel loads its template once, is themed with natter's colour tokens
  (`CanvasTheme`, from `NSColor` under the app's appearance) on load and on
  every appearance change (observed at the window root, so a change made on
  another tab or while the window was closed still arrives), and runs its
  heartbeat while it exists; after a recovery it is themed and rendered again
  from its last data;
- `receive` is the one consumer of a panel's events
  (INV-CANVAS-status-never-speaks-or-approves): they move the panel between
  `CanvasPanelPhase`s and are logged by `traceName`, and nothing else reads
  them. A failed panel shows `CanvasPanelPhase.failedText`; an elided one
  (`DisplayCommand.showElided`, the replay ring's marker) shows
  `CanvasPanels.unavailableText`. The page's own message is never shown.

`AppModel.show(_:)` routes `show` to the store and publishes
`canvasSelectionRequest` (panel + token), which `ChangesWindowRoot` turns into
the selected tab. `displayRequestEffects` treats a `show` like any request
for opening (only when the window is not visible) and never re-reads the git
diff for one; `lastDisplayCommand` now remembers the previous `showDiff`
only.

*As implemented 2026-10-03 (natter#214, ADR 0019 item 5):* the Workspace
and Agent edits tabs render through the canvas `diff` template;
`WorkspaceDiffView`, `ChangesView` and DiffViewKit's SwiftUI `DiffView` are
gone (the notes above describing them are history).
- **`DiffCanvasPanel`** owns one fixed tab's web view: `AppModel
  .workspaceDiffPanel` and `.agentEditsPanel`. It is deliberately not a
  `CanvasPanels` entry, because those are the agent's `show` panels, evicted
  at eight and closed on every engine bind, and each is a tab of its own. The
  web view is made when the tab first appears (`activate`, from the tab's
  `onAppear`), so no WebContent process starts until someone looks. Data and
  a step that arrive earlier are delivered then, theme first. Once live,
  each render and step is queued in order. After a recovery the latest data
  and step are delivered again. `stopAncillary` closes both at quit. Its
  `receive` folds events into the fixed `CanvasPanelPhase` and logs them by
  name, the same shape INV-CANVAS-status-never-speaks-or-approves cards.
- **`DiffTemplateData`** lays the parsed diffs out for the template (the
  shape is documented in `diff-model.js`): one entry per file with its
  status label, counts and `[kind, old, new, text]` lines; for edits, one
  per call, newest first, with `ChangeHunks`' titles (moved here), following
  the newest until a file is clicked. It travels as one `{"json": string}`,
  encoded off the main actor, because a few-MB diff crosses
  `callAsyncJavaScript` an order of magnitude faster that way (measured
  2026-10-03, NatterCanvas README). Over the template's 32 MiB limit
  (`CanvasTemplateRegistry.diffMaxDataBytes`), the largest files' lines are
  left out, largest first, and the page says so for each.
- **Wiring.** `AppModel` sends every loaded `workspaceChanges` diff to the
  Workspace panel and this engine's `fileEdits` to the Agent edits panel. A
  `show_diff`, and so each `present` step at its playback start, still sets
  `workspaceDiffSelectionRequest` (it switches the tab) and now also calls
  `workspaceDiffPanel.step({path, lines})` (`DiffStep.payload`). The page
  selects, highlights and scrolls; a step that arrives before its file is
  kept until a render brings it. `applyCanvasTheme()` themes all three kinds
  of panel.
- **Native still:** the toolbar (directory, "Open automatically", refresh),
  and the idle, not-a-repository, failed, no-changes and no-edit-calls
  messages, which are window chrome rather than content.
- **Lost:** the per-file "Reveal in Finder" button and the Agent edits
  header's native "Latest" button. The page cannot tell natter which file is
  selected: the bridge carries status only (ADR 0019 item 2(h)), and adding
  a selection message would widen it. "Latest" is a button inside the page
  now. Reveal is not replaced.

*As implemented 2026-10-03 (natter#205):*
- **`show_file`.** `AppModel` opens a canvas panel through the `code`
  template, titled by the file's name (`lastPathComponent`, plain text).
  Its data is natter's own read, `WorkspaceFile.read`, run off the main
  actor with the bound engine's workspace and private folders
  (`bindEngine` keeps them).
- **`WorkspaceFile.read`** applies the read rule again, as defence in depth
  behind `VoiceSession`'s check (INV-DISPLAY-read-never-wider-than-agent).
  It runs `ReadScope.resolve`, opens the resolved file
  `O_NOFOLLOW | O_NONBLOCK`, and checks the descriptor's own path
  (`F_GETPATH`) with `ReadScope.permitsResolved`, so a folder swapped for a
  link after the check is caught. It then requires a regular file.
- **What the panel shows instead of content.** Over 256 KiB
  (`GitWorkspace.untrackedByteLimit`, the cap natter already uses to read an
  untracked file), with a NUL, or not UTF-8, the panel shows one of three
  fixed sentences. A refusal shows a fourth, the same for a missing file as
  a forbidden one.
- **`CanvasPanels`** gains a `show` whose data is fetched on the panel's own
  queue, so the tab appears at once and renders stay in call order. It also
  gains `step(_:focus:)`, a `present` step for a canvas panel, queued behind
  the panel's renders. After a recovery a panel gets its last data and then
  its last step again.
- **Panel steps.** `AppModel.show` ignores a step for a panel it does not
  have: no step, no tab, no window, since the server cannot know which panels
  exist. A known one selects its tab, and `displayRequestEffects` opens the
  window on the same rule as `show`.

*As implemented 2026-10-04 (natter#228, ADR 0019 item 5):* the Display
window's tabs are a **sidebar list**, and a panel can be closed or archived
from it.

- **The list.** `ChangesWindow.swift`'s `DisplayWindowContent` is an
  `HSplitView`: `DisplaySidebar` (a `.sidebar` `List`) on the left, a
  `DisplayDetailBar` strip and the selected view on the right.
  `ChangesWindowRoot.Tab` is now `Row`, since it is not a tab. The sidebar
  pins **Workspace** and **Agent edits** at the top, then lists the live
  panels (`CanvasPanels.newestFirst`, most recently shown first), then a
  **Archived** section that starts collapsed. A row is
  `CanvasPanelRow`: the template's SF Symbol (`CanvasTemplateName
  .symbolName`, a dictionary with a fallback so natter#215's new template
  cases cannot stop this module compiling), the agent's title as
  `Text(verbatim:)`, and `shownAt` as a relative time. A `show` still selects
  its row and opens the window only when it is not visible — the
  natter#204 QA rule, unchanged, and `AppModelCanvasTests
  .visibleWindowIsNotReopened` still pins it. *Why a list:* a segmented
  control divides one fixed width between its segments, so eight panels were
  eight slivers.
- **Close** is `CanvasPanels.close`, which already killed the panel's
  WebContent process; natter#228 adds the user's way to ask for it (the row's
  context menu, and the selected panel's strip).
- **Archive** (`CanvasPanels.archive`/`unarchive`, `@Published archived`) is
  new. An archived panel keeps only its last data: archiving closes its host,
  killing its WebContent process, and unarchiving makes a fresh one, themes it
  and renders that data again. It does **not** count toward
  `DisplayLimits.maxCanvasPanels` — the eviction loop counts `panels`, the
  live array. A `show` to an archived panel brings it back. `shownAt` is when
  the agent last showed the panel, so unarchiving does not move it. Nothing is
  persisted, archiving included (ADR 0019's "panels live for the session").
  Archiving does not cancel the panel's queue (only `close` does): a `show`
  whose data is still being read, or is queued behind another render, still
  delivers it, `CanvasPanels` keeps it without rendering, and unarchiving
  renders it. `unarchive`'s own job reads `lastData` when it runs, and does
  nothing if that `show` already rendered into a fresh host or the panel was
  archived again.
- **`CanvasPanelState`** gained `template` (for the row's icon, and so an
  unarchived panel can be rendered again) and `shownAt`. `CanvasPanels.init`
  takes a clock, so a test's panel state compares against a literal.
- **The window chrome.** `NatterApp.swift`'s `Window` scene drops the title
  toolbar item, hides the toolbar background and asks for
  `.unifiedCompact`, to remove the empty band above the content and the
  small control at its trailing end that the issue reports. The reasoning:
  the scene declares no toolbar content, so the band can only be SwiftUI's
  own titlebar. It builds, but as of 2026-10-04 nobody has looked at the
  window to confirm the band and the control are gone. *Confirmed
  2026-10-05:* Hevi looked at the window in light and dark; the band and the
  control are gone.

*As implemented 2026-10-03 (natter#223):* the Workspace tab reads under the
conversation's private folders, which closes the finding natter#205 left in
ADR 0018 item 8: a file the agent's own Read tool is denied appeared in the
tab. The card, `INV-DISPLAY-read-never-wider-than-agent` ("Where it runs",
item 4), has the reasoning, the evidence and the mutation list.
- **The folders travel with the directory.** `bindEngine` hands
  `WorkspaceChanges.setDirectory(_:privateFolders:)` the pair it keeps for
  `show_file`, from the same config, when the engine is bound. The running
  agent keeps its launch flags until the engine is rebuilt, so the tab follows
  what that agent can read. A change of either starts over: state `.idle` and a
  new generation, so what was read under the old folders is dropped at once and
  a read still in flight is discarded.
- **`GitWorkspace.read(directory:privateFolders:home:)`**, one rule
  (`ReadScope.DenyList`) applied three ways. Tracked changes, deletions and
  renames: git leaves the private folders inside the workspace out of every
  diff (`pathspecs`, `:(exclude,literal,icase)`, both halves of the no-HEAD
  fallback included), so their hunks are never produced, and `shown` then drops
  any parsed entry under one or renamed from one. Untracked files: a name under
  one is dropped before anything opens it and does not count toward the 50-file
  read limit; the rest are opened through `WorkspaceFile.read`, which follows
  links, so a link to a private file is listed as binary with no lines instead
  of read (`Data(contentsOf:)`, used until then, followed it).
- **Omitted, not listed by name.** The tab cannot say that a private file
  changed. With a private folder inside the workspace
  (`WorkspaceChanges.hidesPrivateFolders`) an empty tab reads "Nothing outside
  its private folders differs from the last commit." in place of "The workspace
  matches its last commit." That sentence is view code, and was not rendered or
  launched.
- **A rename across a private folder's edge is not paired.** Its public side
  shows as an ordinary new file (rename out) or deleted file (rename in).
- **`UnifiedDiff` can misname a file whose path git quotes** (verified
  2026-10-03): a deleted, binary or pure-rename entry falls back to the
  `diff --git` line, so a file deleted under `Données/` arrived under a path no
  private folder matches. That is why git does the matching and `shown` is only
  a second line. Not fixed here (DiffViewKit).

*As implemented 2026-10-09 (natter#188):* an assistant's reply is read as
Markdown, so a link in it is clickable and says where it goes. Only the
assistant bubble changed: `TranscriptView.turnRow`'s `.assistant` case draws
`AssistantReplyView`, and the user's bubble, the notices and the partial-text
line stay `Text` of the string they were. `ChatTurn.text` is the source of
truth and is never rewritten; everything below is derived from it, per text,
and cached by it.

- **The pieces.** All pure, in NatterApp, away from the view:
  `ReplyMarkdown.blocks(for:)` parses with `AttributedString(markdown:)` in
  `.full` syntax and reads Foundation's flat output back into `ReplyBlock`s
  (paragraph, heading with its level, list item with its marker and depth,
  quote, table row, code, rule) through `PresentationIntent` (`ReplyFlattener`);
  `ReplyInline` builds each block's text fresh, so the only attributes on it are
  the styles kept, the links `ReplyLink` allows and the note beside each;
  `ReplyMarkdown.segments(for:)` joins the text blocks into `ReplySegment`s;
  `ReplyMarkdownCache` keeps them by the reply's text; `ReplyUnderscores` keeps
  an underscore out of the parser's emphasis rules.
- **Why Foundation's full parse, and not inline-only plus a line splitter.**
  What is a list, how items nest, what a fence may contain and what continues a
  paragraph are CommonMark's, and a splitter would be a second, smaller and
  wrong copy of it. Probed 2026-10-09 (macOS 27.0.1, Swift 6.4): a list that a
  code block interrupts carries on its numbering (`2.`, not `1.`), and the
  numbers after a list's first are its own count, as CommonMark has it (`1.`
  `2.` `10.` read 1, 2, 3); a fence that is never closed runs to the end; bare
  `https://` URLs, `www.` addresses and e-mail addresses are autolinked, also
  when they hold `_`, `*` or `~`, and file names (`README.md`, `main.py`,
  `lib.rs`) are not. What it costs, each handled below: some text parses to
  nothing, tables come as cells with no separator, every scheme gets a `link`,
  and the markup inside a link's label is dropped by the parser (`[**x**](url)`
  reads `x`). Not autolinked either: an address without a scheme
  (`github.com/hevi-public/natter`). `NSDataDetector` links that, and also turns
  `lib.rs` into a link to `http://lib.rs` (verified 2026-10-09), which is why it
  was not used.
- **What a reply is in practice.** *Corrected 2026-10-09 (ADR 0021, part B):*
  until then `ClaudeCLIHarness` told the agent to answer in one to three
  sentences of plain text, "No markdown, no lists, no code blocks", so that most
  replies were plain text with at most a bare URL in them and the block
  rendering was for the replies that did not obey. The prompt now says a reply is
  shown and spoken, light Markdown is fine, and code, commands, SQL and output go
  in a fenced block (tabular data in a table) kept to a short snippet, so a fence
  or a table is a reply working as asked. Prose is still one to three short
  sentences, so the usual reply is as short as the cost figures below assume; one
  with a snippet in it is longer, and was not measured. An underscore is never
  emphasis, so `__init__`, `snake_case` and `_private` stay as typed (next
  bullet). Other plain text that holds Markdown punctuation reads differently
  (verified 2026-10-09): `a*b*c` has an italic `b`, a backslash before other
  punctuation is dropped (`\*` reads `*`), and a line that starts with `#`, `-`,
  `1.` or `>` is a heading, a bullet, a number or a quote.
- **Underscores are text.** A coding agent writes `__init__`, `snake_case` and
  `_private` in its prose (when this was written it was told to write plain
  text; since 2026-10-09 it is told Markdown is fine), and Markdown reads them as
  bold `init` and italic `private`; so no underscore starts emphasis, anywhere,
  and `*` still does. `ReplyUnderscores` swaps each `_` for an 11-letter token
  before the parse and swaps it back in every run's text and every link's URL
  after it, so a code span or a fence needs no case of its own and nothing is
  lost: `ReplyUnderscoreTests` pins every underscore at every prefix of a sample
  with prose, emphasis, a heading, lists, a quote, table cells, a code span and a
  fence. A backslash in front of an underscore is no longer an escape, so
  `snake\_case` shows both characters, and a line of `___` is text, not a rule.
  Why not a backslash in front of each underscore: an escape is not read in
  code, in a `<…>` autolink, in raw HTML or in a bare URL (probed 2026-10-09: it
  leaves `a%5C_b` in the URL of a link), and a reply's own `\_` would turn into a
  backslash and a live underscore. Why letters, and not a character such as
  U+E000: the address and URL rules read only letters, digits and a few marks as
  part of a word, so `first_last@example.com` linked as `last@example.com` and
  `https://my_bucket.s3.example.com` not at all (probed 2026-10-09), where with
  letters both link whole. A token is used only if swapping it back in the text it
  was swapped into gives the reply again, so a reply that holds one takes the
  next (four are tried), and a reply that holds all four is shown as written.
- **Links** (`ReplyLink`, `ReplyInline`; `ReplyLinkSchemeTests` and
  `ReplyLinkHostNoteTests` guard link honesty, natter#188's explicit requirement;
  they are not `.security`, a tag CONVENTIONS section 6 keeps for the approval
  path and its kin). Clickable means http or https with
  a host, or mailto with an address, and nothing else: `file:`, `javascript:`,
  `ftp:`, custom schemes, relative paths and a URL with no host read as their
  label in plain text, and so does a URL whose host is more than a name or an
  address (letters, digits, `.`, `-` and `_`, or IPv6 hex digits, `:` and `.`).
  `URL.host` hands a host back with its percent-escapes undone (verified
  2026-10-09), so `[apple.com](https://%D0%B0pple.com/)` showed `apple.com`
  beside a note that read `аpple.com`, a Cyrillic host that no `xn--` rule saw,
  and `%0A`, `%2F` and `%E2%80%AE` came back as a line break, a slash and a
  bidirectional override. A host written in Unicode is already `xn--` by then,
  so it passes. The price: an IPv6 zone (`%en0`) and the sub-delimiters RFC 3986
  allows in a name (`$`, `+`, `!`) are not linked. A reply is text the agent
  wrote and the agent can be
  steered by what it read, so the rule fails towards showing more. After a
  link's label comes ` (host)` in the secondary colour, a run of its own that is
  not clickable, unless the label is one word that names the same host as the
  destination (case, a leading `www.` and a trailing dot ignored) and has no
  format character in it (Unicode category Cf: zero-width and bidirectional
  controls, the soft hyphen; other marks that do not show, a variation selector
  such as U+FE0F among them, are not looked for): a bare URL,
  `[https://a.com/x](https://a.com/y)` and `[a.com](https://a.com)` are left as
  they are, `[the issue](…)` gets
  `(github.com)`, and a label that reads like another address
  (`[https://apple.com/support](https://evil.example/login)`, or
  `[apple.com](https://apple.com@evil.example)`) gets the real host. A host
  written outside ASCII always gets its `xn--` form, because a Cyrillic `а` in
  the label and in the destination would otherwise agree. A mail link shows its
  address, and in visible ASCII (U+0021 to U+007E) for the same reason: the
  domain as `xn--` labels, and any other character of the address, in its local
  part or its domain, written `%XX` per UTF-8 byte as the URL writes it. So
  `[x@exаmple.com]` over `mailto:x@exаmple.com`, with a Cyrillic `а`, reads
  `(x@xn--exmple-4nf.com)`, and so does an ASCII label over it. An address with
  line breaks or spaces in it, as many as its author likes
  (`mailto:x@apple.com%0A%0A%0A.evil.example`), reads `%0A` or `%20` for each
  and stays on one line, where the raw characters would wrap into lines of
  nothing and push `.evil.example` away from `x@apple.com`: three line breaks
  put it three lines down (probed 2026-10-09 before this), and 2,000 spaces
  about fourteen (rendered 2026-10-09). The space is written too for that
  reason, though it is printable. A long run is still long, but a wall of `%20`
  that a reader can see and not a gap (rendered 2026-10-09); the length of a note
  is not capped. (A mailto's `URL.path` is the address with its
  percent-encoding undone, verified 2026-10-09, so a character outside ASCII or a
  control character is in it as itself, and the `xn--` test a host gets finds
  nothing in it unless the domain is put through `URL` first.) A domain outside
  ASCII that is more
  than a host is no address, and the link is not clickable: `URL` sets a path, a
  port or a query aside from the host, and the note would show less than the
  link says (`%2F`, `%3A` and `%3F` read as `/`, `:` and `?` once decoded). A
  mail link that pre-fills anything always gets the note, which names what it
  pre-fills and not the values: `mailto:a@b.com?bcc=evil@x.com` reads
  `(a@b.com, +bcc)`. The names are lower-cased, each shows once, four show at
  most and `+…` stands for the rest, and a name of more than 16 characters, or
  with any but `a-z`, `0-9`, `-` and `_`, reads `?`, so that no name carries a
  line break or a bidirectional control into the note. The URL is rebuilt from
  its text before it is vetted (the parser's
  mailto URLs have an empty `path`), and the rebuilt one is what becomes
  clickable. An image is its alt text and its URL is not shown: the issue
  excludes images, and a link to one would be a bigger decision than dropping it.
- **A reply that is still arriving.** `blocks(for:)` does not throw, and returns
  nothing only for text that is blank: when the parse leaves nothing visible (a
  lone fence, a long run of `>`) the reply is one paragraph, as written. So is a
  reply with a line that starts like a link reference definition (`[1]: …`): the
  parser consumes the definition, and its URL shows nowhere unless a link refers
  to it (probed 2026-10-09), which for a reply about links would lose the link.
  The price is that a reference-style link is not clickable, and neither is
  anything else in such a reply. An unclosed fence makes the rest code; an
  unclosed `**`, backtick or `[label](` stays as typed; a fence marker that
  follows text is hidden until the code under it starts. Pinned over every
  prefix of a sample with every block and inline kind in it, and over 2,000
  random replies (`ReplyStreamingTests`). A reply that streams in is plain text,
  styles and links included, from the moment a line like `[1]:` is complete
  until it ends, whatever it showed before: a deliberate fail-safe, a few styles
  lost against a URL shown nowhere. Probed 2026-10-09 one character at a time;
  no test pins it.
- **Cost.** A reply is read when its text changes, not when it is drawn:
  `ReplyMarkdownCache` keeps the result by the text (*and, since natter#269, by
  whether the reply is complete*) (64 entries and 4 MB of text,
  least recently asked for first out), and `AssistantReplyView` is `Equatable` on
  the text and applied with `.equatable()`. Measured 2026-10-09 (Apple silicon,
  macOS 27.0.1, scratch harness): the whole pipeline costs about 1 ms per KB of
  reply per change (0.9 ms at 1 KB, 5.4 ms at 5 KB, 20 ms at 20 KB optimised,
  1.1, 6.7 and 26 ms unoptimised, Foundation's parse being two thirds of it), and
  a streamed delta all in, layout included, 4.5, 7.4 and 23.5 ms against 2.3, 4.5
  and 2.7 ms for a plain `Text` at 1, 5 and 20 KB. The usual reply is a few
  short sentences (above), so it costs about 1 ms. A reply of tens of KB is where
  it shows. The way out would be to read the reply in pieces split at blank lines
  outside fences and keep the unchanged ones; it was not done.
- **Layout.** Consecutive paragraphs, headings, list items, quotes and table
  rows are one `Text` (`ReplySegment.text`); a code block and a rule stand apart.
  SwiftUI selects within one `Text` (not verified here), so this keeps a drag
  across the reply selecting across the reply, as the single `Text` did. Its
  price is no hanging indent: `Text` ignores paragraph styles (rendered
  2026-10-09), so a wrapped list item returns to the left edge. The code box
  wraps its lines and has no scroll view of its own, which might take the scroll
  gestures the transcript's follow and unpin rules read (not tried). Nothing
  animates.
  Headings are `.title3` semibold, `.headline`, and semibold body from level 3.
  Rendered offscreen, light and dark, in a scratch harness: a heading, bold,
  italic, code, a link with its note, bullets, numbers, a code box, a quote, a
  rule and a table's rows looked as intended.
- **The layout-loop probe** (#31). A scratch copy of `LayoutLoopProbe`, with
  these rows and replies of lists, code and links streaming in word by word, ran
  on 2026-10-09: three runs of 10 s in each of three configurations (classic with
  approval churn, classic with none, blocks with the unpin guard forced open).
  The most writes in one pass were 10 (follow) and 6 (unpin), against 12 and 6
  for the shipped one-line replies in plain rows, and 8 and 3 for the same long
  replies as plain `Text`: no runaway. With the guard forced open the transcript
  ended scrolled away from the bottom in 3 of 3 runs with these rows, in 1 of 3
  with the shipped plain rows and in 3 of 3 with the same long replies as plain
  `Text`, so that comes from the length of the replies and not from the rows.
  Whether that guard is open in the app is not settled by the repo's own notes
  (the probe's header says it stays true for the session once the user has
  scrolled; `TranscriptView`'s comment says it is inert while the app scrolls),
  and three runs of a stochastic probe say little, so a human who scrolls once
  and then watches a long reply stream in should look at it.
- **Raw text and the rendered text** (for the read-along highlight, natter#135).
  The rendering is a function of the raw text and keeps nothing of it, so a raw
  range maps onto it as follows, and what is dropped or added on the way is
  recorded here rather than silent:
  - *Order is kept.* Blocks, runs and segments are in source order. For a text
    with no link destination and no fence language (the parser consumes those)
    every letter of the raw text is in the rendering once, in order, which
    `ReplyStreamingTests` pins over every prefix of a sample, and
    `ReplyUnderscoreTests` pins the same for underscores (none is dropped).
  - *Taken out first (ADR 0021, part B):* every `<say>…</say>` that opens a line,
    a `<say>` that opens a line and has no end yet (to the end of the reply), and
    the start of a tag at the very end, before anything above begins
    (`ReplySay`). Every raw offset after one is shifted by what went, and a raw
    range inside one has no rendering at all: the read-along highlight has no
    text to light for a `<say>`, which ADR decision 7 handles by lighting the
    block it narrates. `ReplySay.removed` holds the ranges of the raw text, in
    order, so a map is a walk over them; nothing uses it yet (*since 2026-10-11
    natter#135's `ReplySourceMap` walks them, as `removedUTF8`*). Positions Foundation
    gives are positions in the reply minus these ranges (and plus the underscore
    tokens, below).
  - *Raw, not rendered:* the markers of emphasis, strikethrough and code spans,
    a heading's `#`s, list markers, the language after an opening fence and the
    fence lines, a table's pipes and delimiter row, backslash escapes, a link's
    brackets and destination, blank lines beyond one, the whitespace around a
    block. Entities and escapes are decoded, so a run can be shorter than its
    source. (A reply with a link reference definition is shown as written.)
  - *Rendered, not raw:* bullets and the em space per level of nesting, the
    number a list gives an item, ` | ` between a table's cells, ` (host)` after a
    link, and `\n` or `\n\n` between blocks. (A quote's `> ` is in both.)
  - *Positions.* None are kept (*natter#135, 2026-10-11, finds them again by
    alignment instead; see its note below*). Foundation can attach one to every run
    (`MarkdownParsingOptions.appliesSourcePositionAttributes`, macOS 13+, read
    back with `Range<String.Index>(position, in: text)`). Probed 2026-10-09: for
    text, emphasis, code-span, link-label, heading, list-item, quote and
    table-cell runs it is the content without its markers, with columns in UTF-8
    bytes; a soft or hard break has none; a code block's is the whole fenced
    block, fences included. It is wrong near autolinks (the run before a bare URL
    ends inside it, the URL starts a character early, a URL at the start of a
    paragraph has none, an e-mail address has none and the text after it is at
    line 0) and for the line after a soft break that is indented. A follow-up
    should check `text[range]` against the run's text before using one, and
    allow for the underscores: what the parser reads is the reply with each `_`
    swapped for an 11-letter token (`ReplyUnderscores`), so a position it gives
    counts 10 extra UTF-8 bytes for every underscore before it. They were not
    taken here: they are wrong in the places above, and asking for them
    costs the parse +8% at 1 KB, +23% at 5 KB and +31% at 20 KB (measured
    2026-10-09).
  - *Where it would go.* `ReplyFlattener.leaves(of:)` reads each run (add the
    position to `ReplyInlineRun`); `ReplyInline.piece` builds each rendered run
    (carry it as an `AttributedStringKey`); `ReplySegments`' `TextRun.append`
    joins runs in order and adds only unmarked text; `ReplySegment.code` would
    carry a range. A raw range then maps to the rendered runs it overlaps, and
    inside a run whose text equals its source slice, offset for offset.
  - *The highlight.* Set `backgroundColor` or `foregroundColor` on the rendered
    range of a copy of `ReplySegment.text`, at the view; the cache stays keyed by
    the text alone. Measured 2026-10-09 in a scratch harness: either, or both,
    on a range across plain, bold, code, link and list text leaves the laid-out
    size unchanged at widths 240, 320 and 480, so a highlight cannot change a
    row's height. Font and weight are never touched.
- **Not observed.** The app was not launched. A link was not clicked inside a
  selectable bubble, and a drag was not made across segments: synthetic
  `NSEvent`s sent to a key window (`sendEvent`, and `postEvent` with the queue
  drained) reached neither SwiftUI's link nor its selection (tried 2026-10-09;
  `LayoutLoopProbe` found the same for a synthetic scroll on 2026-09-01). How a
  reply streams in, and how a long one feels, were not watched.

*As implemented 2026-10-09 (ADR 0021, part B):* a reply can say things for the ear
alone, and the bubble leaves them out. The ADR is Hevi's direction of that day:
"the written and spoken text should be exact same, except for when it's something
weird". A reply is shown and spoken as the same text, except that a fenced block
or a table is only shown and `<say>…</say>` is only spoken. This is the bubble's
half of decision 3. The speech filter that never speaks a fence is part A, a
separate change; the prompt that asks the agent to write the tag is decisions 8
and 9 (NatterAgent's and NatterComposition's READMEs). The bubble is safe on its
own: no agent writes the tag until the prompt asks for it.

- **`ReplySay`** (`ReplySay.swift`, pure) takes every `<say>…</say>` that opens a
  line out of the reply before `ReplyMarkdown` reads it, so the fallbacks (a
  reply shown as written, text the parser reads to nothing) read the same text
  and a `<say>` cannot come back through one. `ChatTurn.text` is not touched, and
  `ReplyMarkdownCache` is keyed by it, so a streamed reply is read again on each
  delta as before (*since natter#269 the key is the text and `ChatTurn.isComplete`,
  so a reply is read once more when it completes*). Its `removed` ranges name the parts of the raw text that went.
- **What goes**, from the text as it stands: each element that opens a line, tags
  included; from a `<say>` that opens a line and has no `</say>` yet to the end,
  because the rest of the reply is going to be spoken and not shown (a final reply
  that never closes one stays hidden, as ADR decision 6 has it spoken); and at the
  very end a `<`, `<s`, `<sa` or `<say` that opens a line, held back so the tag is
  never on screen for a token (*since natter#269, only while the reply may still
  grow: a complete one shows it, as the filter speaks it*). Nothing else is touched: the blank line an element
  leaves is left, and so is what follows its closing tag on that line. The tags
  are exactly `<say>` and `</say>`, lower case, no attributes: another spelling
  and a `</say>` with nothing open are text. Inside a `<say>` only `</say>` is
  looked for, so markup, fences and blank lines in it go with it, and a `<say>` in
  a `<say>` ends at the first `</say>`.
- **Where a `<say>` opens a line.** It is the first thing in a line's content,
  behind an indent and any quote or list markers (`>`, `-`, `*`, `+`, `1.`, `1)`):
  in v1 it is block-level (ADR 0021 decision 3), and that is how part A's
  `SpokenReplyFilter` reads it (its `classifyLineStart` and `sayOrText`, on the
  branch `claude/spoken-reply-filter` while it was still work in progress, read
  2026-10-09). Anywhere else it is text and is shown: in the middle
  of a sentence, after a heading's `#`s, after a closing tag on the same line,
  behind a backtick. The two readings must agree. A `<say>` hidden here that the
  filter takes for text is heard as noise and never seen; one the filter narrates
  that is shown here is seen as a tag and heard once. "In the middle of a
  paragraph" therefore means a line of its own inside one, with no blank line
  around it, which is where a model puts one; in the middle of a sentence the tag
  is shown, and since 2026-10-10 the prompt tells the agent never to put it there
  (NatterAgent's README; `SystemPromptCompositionTests.aTagInsideASentenceIsText`
  pins this half). `startsAnElement` in `ReplySayScan` is the one condition to
  change if inline `<say>` becomes a v2 (ADR 0021, consequences), in both places,
  and the prompt's rule with it.
- **The two implementations must agree.** There are two, because NatterApp does
  not import NatterSpeech; one shared function is a follow-up. (Corrected
  2026-10-11, natter#251: NatterApp does import NatterSpeech, in
  `ChatStore.swift` and `SettingsSheet.swift`, and it did before part B. The
  reason there are two is that part A's filter is not on this base. `ReplySay`
  now lives in NatterSpeech beside where the filter goes; see the note below.)
  (*Since natter#269, 2026-10-11, there is one: `ReplySay` takes out the elements
  the filter narrates, and the scan described here is a frozen test oracle; the
  natter#269 note below.*) `ReplySayAgreementTests`
  pins them to one corpus: the inputs of NatterSpeechTests'
  `SpokenReplyFilterSayTests`, `SpokenReplyFilterFenceTests`, its table cases,
  `SpokenReplyFilterHoldBackTests` (whole) and the sample replies of
  `SpokenReplyFilterRangeTests` (`claude/spoken-reply-filter` at 9befddc, part A's
  final commit, read 2026-10-10), 53 replies and 18 fence templates, each with what
  the bubble must show. It includes two rules the filter gained after its review.
  A `</say>` closes an open `<say>` even inside an inline code span, which it ends
  (`` <say>Use the `foo</say> then more. ``). And, since 9befddc, a `</say>` ends the
  narration inside a link's or an image's label or destination too, and the link it
  cuts is no link: what is before the tag is narration as written and what is after
  it is prose as written, so `<say>[a </say> b](c) d` speaks and shows ` b](c) d`.
  The bubble never read links and ends a `<say>` at its first `</say>` wherever that
  stands, so it already read both as the filter does now. `ReplySayLinkTests` says
  what it then shows (the rest of the line as written, brackets and all, and no link;
  the reading trims the blank in front), and the every-prefix test has a say that
  ends in a label. Checked too by a differential fuzz that was not kept (2026-10-10):
  the two compiled into one scratch package (the filter's five files at 9befddc,
  unedited, and `ReplySay.swift`), a marker word in each part of random replies,
  half made of characters and half of lines, asking of every word whether the filter
  narrates it and the bubble hides it, speaks it as prose and the bubble shows it, or
  drops it (a fence, a table, markup) and the bubble shows it. Against 9befddc: four
  seeds (7, 23, 101, 20261010) of 100,000 replies each, about 392,000 words a seed
  (1,570,544 in all), no disagreement; and again with 12 more line templates that put
  a `</say>` in a link's or an image's label or destination, about 435,000 words a seed
  (1,739,099 in all), none. The same fuzz against the filter at b32887e, before the
  rule, found for seed 7 5,684 disagreements in the line-oriented half (254 distinct
  minimal ones), and 11,281 with the added templates (495), the 40 shortest of each
  all a `</say>` inside a link or an image, where the filter went on narrating past
  the tag; so the fuzz can see this rule's boundary. What it cannot see is what a cut link's text
  becomes, because that text is brackets and a destination and carries no marker
  word; that is why the cases are listed. Where they still differ, none of it
  pinned: a reply that ends in `<`, `<s`, `<sa` or `<say` where a line's content
  starts is spoken by the filter as text once its block ends, and held back by the
  bubble for as long as that is the end of the text it has, finished or not
  (`ChatTurn.isComplete` could say, through the view and the cache's key; not
  done). *Done 2026-10-11, natter#269: the row passes `ChatTurn.isComplete` to the
  cache and the view, and a complete reply shows its last begun tag
  (`ReplySayCompletenessTests`).* The fuzz is now a test too (natter#269's note
  below).
- **What stays: code.** A `<say>` in a fenced block is code and is shown. A fence is
  three or more backticks or tildes where a line's content starts (a list item or
  a quote holds one: `1. ` and three backticks opens it); the info string of a
  backtick fence holds no backtick, or the line is a code span; it closes on a line
  of the same mark, at least as long, with nothing but blanks after it (blanks and
  a quote's `>` in front are skipped), or at the end of the text. A code span is
  not read at all: a `<say>` in one is in the middle of a line, so text, and a span
  is taken to end with its line, as the speech filter takes it, so a `<say>` that
  opens a line is an element even after an unclosed backtick on the line above. A
  line ends at a line feed; a carriage return is a blank. This is a small second
  copy of the part of CommonMark that decides it, which this README argues against
  above for lists; the cost of being wrong is bounded (a `<say>` that is code is
  hidden, or one that is not is shown). (*Since natter#269 it is no copy: the
  fences are the filter's, whose rules these are.*)
- **What it does not read.** An indented code block (four spaces): a `<say>` in
  one opens a line and goes, as the filter has it. A multi-line code span (above).
  Raw HTML. No reply from an agent running the new prompt has been read: all of
  this is from the spec, part A's code and the tests.
- **Streaming.** `ReplySayStreamingTests` pins a sample (prose, two fences, a
  `<say>` after each, one between two lines of a paragraph, one over several lines,
  one in a list item and one in a quote, and, since 2026-10-10, one that ends
  inside a link's label, each with a word that occurs nowhere else)
  at every prefix: no spoken word, no `<` and no `say` is on screen, every letter
  written outside a `<say>` is, in order, and what is shown only grows. A fence is
  code from its opening line, so a `<say>` in one is on screen from its first
  token. `ReplySayGeneratedTests` builds replies from words and says, and checks
  the strip against how they were built, at every prefix of the first sixty.
- **Cost.** One pass over the reply's UTF-8 bytes, with no allocation per byte.
  Measured 2026-10-10, a debug build under `swift test` on an Apple-silicon Mac
  whose load average was 18 to 33, so an upper bound: 0.25 ms for a reply of 1 KB,
  1.2 ms at 5 KB, 3.5 ms at 20 KB and 16 ms at 100 KB, where the reading it feeds
  costs about 1 ms per KB optimised (above). The worst shapes tried took 0.02 to
  0.2 s: a 140 KB line of 20,000 candidate tags, 20,000 list lines ending in
  `<sa`, a fence of 20,000 lines that is never closed. A release build was not
  measured. (*Corrected 2026-10-11, natter#269: `ReplySay` is now read
  through the speech filter, so this is no longer one pass over bytes. In a release build under
  a load average of 33 to 78 it costs 0.06 to 0.14 ms at 1 KB, 1.3 to 2.5 ms at 20 KB and 6 to
  11 ms at 100 KB, and 5 to 24 ms for the worst shapes above. That is about 8% of the reading
  it feeds. The breakdown is in NatterSpeech's README. The bubble now reads a reply once more
  when it completes, because the cache's key includes completeness.*)
- **No bubble for nothing to show.** `TranscriptView.assistantRow` draws no bubble
  when `ReplyMarkdownCache` has no segments for a reply: one that is only
  `<say>…</say>`, or has only begun one (`<`, `<sa`), would otherwise be a padded,
  empty pill. View code, untested; the layout-loop probe (#31) was not run with a
  row that appears when its first visible character arrives. (*Since natter#269 the
  check asks with the turn's completeness, as the view does, so a complete reply
  that is only `<sa` has a bubble with `<sa` in it, and a row can appear at the
  moment a reply completes; not observed either.*)
- **Copy, and where else a reply's text goes.** Selecting in the bubble copies
  what is drawn, so `<say>` is not in it. No "copy message" exists on this base
  (no `NSPasteboard` in `Sources`, 2026-10-09); natter#242 should copy
  `ReplySay(turn.text).shown`, not `ChatTurn.text`. Since the two were integrated
  (2026-10-11) it does: `TranscriptCopy.text(of:)` copies a reply as
  `ReplySay(turn.text).shown` (natter#242's note below). `natter chat`
  (`Sources/natter/Chat.swift`) prints `turn.text` as it is, so a `<say>` shows in
  that terminal's output; not changed here. (Since natter#251, 2026-10-11, it
  prints `ReplySay(turn.text).shown` through `ShownReplyStream`, so a `<say>` is
  not printed there either; `Sources/natter/README.md`.)
- **Not observed.** The app was not launched with an agent that writes `<say>`,
  and the bubble was not looked at with one. The empty-bubble rule and the
  layout under a reply that grows from nothing were not watched.

*As implemented 2026-10-09 (natter#242):* a message can be copied. Hovering a
user's or an assistant's bubble shows a copy button at its top-trailing corner
(`CopyableBubble.swift`), and right-click offers Copy Message. Both copy the
turn's text as plain text, through `TranscriptCopy.copyToPasteboard`, the one
writer: a user's `ChatTurn.text` as typed, and a reply as its bubble shows it, its
Markdown source without its `<say>…</say>` sections (`ReplySay(turn.text).shown`,
ADR 0021; since 2026-10-11, when this was integrated with part B). The icon becomes a checkmark
for 1.5 s after a copy. Notices get neither. Edit ▸ Copy Conversation (⌥⌘C,
`CopyConversationButton` in `NatterApp.swift`) copies the conversation as
Markdown: each user turn under `**You:**`, each assistant turn under
`**Natter:**`, one blank line between turns, notices left out
(`TranscriptCopy.markdown(_:)`). Every copy goes through
`TranscriptCopy.text(of:)`, and that is where a reply's `<say>…</say>` sections
are dropped, so Copy Conversation leaves them out too. A reply with nothing but
blanks left once they are out (one that was only spoken) is left out of every
copy, like a turn with no text, and leaves no `**Natter:**` label behind.

The menu item reads the focused window through `ChatView`'s
`.focusedSceneValue(\.copyConversation, …)`, a `CopyConversationTarget`: the
conversation itself, which the menu reads only when the item is used, and whether
it has anything to copy (`TranscriptCopy.canCopy(_:)`), which the item's
enablement follows. The item is disabled when no conversation is shown, when there
is nothing to copy, and while the Display window is the key window, which is a
different scene. The PM accepted that last case on 2026-10-09: the item is
disabled there, and that is intended, not a bug.

- **Why an overlay.** The control is an overlay on the bubble, not part of its
  layout, so hovering changes no size. The transcript's follow rule reads the
  rows' heights (`TranscriptViewKit`), and a row that grew under the pointer would
  move the scroll position. Only the control's opacity changes, over 0.12 s; the
  row does not animate.
- **Why the menu gets the conversation, not its transcript.** A focused value is
  handed to the menu again whenever it changes, and the transcript changes on every
  streamed token. The value names the conversation and carries only the
  enablement, which changes when the conversation first gains or loses text to
  copy; the menu reads the transcript when the item is used. Whether SwiftUI skips
  an update for an equal value was not measured; the design does not depend on it
  beyond cost.
- **Why the icon is light on a user's bubble.** The user's bubble sits on the
  accent gradient, where a secondary tint is grey on blue, so
  `CopyableBubble(onAccent: true)` draws the icon white at 0.9. An assistant's
  icon is `.secondary`. The PM kept the white icon on 2026-10-09, a deviation
  from the design's secondary tint, since secondary is grey on blue.
- **Turns with no text.** A turn with no text is left out of every copy, as the
  PM ruled on 2026-10-09. `TranscriptCopy.text(of:)` returns nil for it, so it has
  no control and no context-menu item, and Copy Conversation leaves it out, so a
  reply that has not started yet leaves no `**Natter:**` label behind.
  `copyToPasteboard` also refuses an empty string, so a copy of nothing never
  wipes the clipboard.
- **VoiceOver.** While the control is invisible it is `.accessibilityHidden`, so
  VoiceOver cannot land on a control it cannot see. The context-menu item, named
  Copy Message, is the accessible route, as the PM ruled. Whether VoiceOver reaches the context menu
  was not checked.
- **Rendered offscreen, not in the app (2026-10-09).** A scratch harness drew
  both bubble styles with `ImageRenderer`, light and dark, with the control
  absent, hidden and forced visible. It ran before the empty-turn rule, the VoiceOver
  hiding, the focused value and the rename were added; none of them changes a
  layout. The three renders are
  the same size (840 ×
  531 px at 2×), so the overlay changes no layout; the icon sits at the
  top-trailing corner, white on the user's bubble and grey on the reply's. The
  harness drew the control with `.plain` in place of `.borderless`, because
  `ImageRenderer` draws AppKit-backed borderless buttons as a placeholder. The
  app's control is `.borderless`, as the design asked.
- **Not verified in the running app.** The hover look on either bubble; the
  checkmark's timing; whether the right-click Copy Message appears over selectable text, and which of
  it and the system's Copy comes first (keep asking a human which one appears); whether the control covers the
  last letters of a first line that runs to the text's trailing edge (its box
  reaches 8 pt into that edge, and the sampled first lines wrapped short of it, so
  this was not seen); VoiceOver's reading of the control and of the context
  menu; and the Edit item's enablement with the sidebar focused or the Display
  window key. `LayoutLoopProbe` composes `TranscriptViewKit` with its
  own synthetic rows, so `verify-layout-loop.sh` never exercises this overlay.

*As implemented 2026-10-09 (natter#147):* the message field in
`ControlsBar.swift` is multi-line. Return sends; Shift-, Option- and
Control-Return insert a newline (the owner's decision on the issue,
2026-10-02). The field is `TextField(axis: .vertical)` with
`.lineLimit(1...8)`. In the harness described below, the laid-out field was
36 pt for one line, 68 pt for three, and 147 pt for twelve (eight lines, the
cap). It went back to 36 pt when the draft was cleared. The look is unchanged:
plain style, padding, glass rounded rectangle, and the status-dependent prompt.
- **The decision is pure.** `MessageDraft.returnAction(modifiers:hasMarkedText:)`
  decides what a Return does. `MessageDraft.outgoingText` decides what a draft
  sends: it trims outer whitespace and turns every line ending, including
  U+2028/U+2029 and carriage returns, into `\n`. Both are in `MessageDraft.swift`.
- **Why the field handles modified Returns itself.** Measured in a scratch
  harness on macOS 27.0.1, 2026-10-09, with key events sent in-process through
  `NSWindow.sendEvent`. A vertical `TextField` with `.onSubmit` submits on
  Shift-Return too. An `NSTextView` binds Return and Shift-Return to the same
  `insertNewline:`, and Control-Return to `insertLineBreak:`, which inserts
  U+2028. So `.onKeyPress` (Return and keypad Enter, key-down and repeat)
  handles all of them. A newline goes in through the field editor's
  `insertNewlineIgnoringFieldEditor:`, at the caret. The editor is the first
  responder of the key event's own window (`NSApp.currentEvent?.window`, then
  the key window). If none is found, the key does nothing: an earlier draft of
  this change appended `"\n"` to the draft instead, which would have put it at
  the end rather than at the caret (review finding, 2026-10-09; reasoned to be
  near-unreachable, since `onKeyPress` only runs while the field editor is
  first responder).
- **No `.onSubmit`.** `onKeyPress` runs before an input method sees the key.
  While text is marked (being composed), the handler leaves the key to the
  system. Every send goes through the handler or the send button, so that
  Return cannot send the draft another way.
- **Not animated.** The height change is left un-animated, because the
  transcript follows its container's height, and animated sibling resizes
  drove crash #31.
- **Unchanged.** `@FocusState draftFieldFocused`, `handleSpaceKey` and the
  Send Now shortcut guard are not touched, because the field is still a
  SwiftUI `TextField`. The harness checked this as well. When AppKit made the
  field first responder, the binding went true and Space typed a space. A
  copy of Send Now's shortcut guard did not fire. When the field resigned,
  the binding went false and the shortcut fired again. A draft that is only
  `"\n"` is not empty, so Space types into it rather than toggling the mic.
  That draft sends nothing.
- **Not verified.** These have not been tried:
  - Real keystrokes in the running app.
  - A real input method (Japanese or Chinese, for example) composing and
    then pressing Return. The harness only set marked text by hand.
  - `handleSpaceKey`'s own NSEvent monitor with the field focused.
  - Focus after clicking the send button.
  - Undo after an inserted newline.
  - How a tall field looks next to the send button, which stays vertically
    centred.
  - Autocorrect or a spell-check suggestion that would apply on Return. The
    handler takes Return before the text system, so the draft may be sent as
    typed (reasoned in review, not tested).
- **Known limitation, accepted.** A Return the handler passes to the system
  (while text is marked) is not sent, and the vertical field selects the whole
  draft instead, so the next keystroke replaces it. Measured in the reviewer's
  harness with hand-set marked text, 2026-10-09; the old single-line field
  sent the draft there. An input method that commits and then passes Return on
  (Korean 2-Set; dead keys such as Option-u then Return) would hit it.
  Japanese and Chinese input methods are believed to keep their commit Return,
  untested. The owner chose not to support the Korean case (2026-10-09).

*As implemented 2026-10-09 (natter#240):* Up and Down in the message field
recall this chat's own messages, as a shell's history does. The rule is
`MessageDraft.recall` in `MessageDraft.swift`, pure. `ControlsBar.swift` only
performs it: `handleDraftRecall`, an `.onKeyPress` for `.upArrow` and
`.downArrow` (key-down and repeat, as Return is) beside the Return handler.
`ChatView` keeps `recallBrowsing`, the index among the chat's user messages of
the message the field shows (since 2026-10-11, among the messages recall
offers: see the recall-setting note below).
- **The history is the transcript.** It is the `.user` turns of
  `viewModel.transcript`, oldest first. Spoken messages count, and the list
  comes back with the transcript after a relaunch (not tested here). There is no
  separate store. *(Since 2026-10-11 spoken messages count only while the
  setting below is on, which is the default; see the note after this one.)*
- **What the keys do.** Up in an empty field recalls the newest message. Up
  while the field shows a recalled message unedited goes one older. At the
  oldest it does nothing, and the key is still taken, so the caret does not
  move; this is the reading taken of "does nothing". Down while browsing goes one
  newer, and past the newest it clears the field and stops browsing. Any other
  Up or Down passes to the text system.
- **Browsing is judged by the text.** The field shows a message when its text
  equals that message. An edit therefore ends browsing, and so does an index the
  chat no longer has (a continuation can cancel a send and remove its turn). A
  reverted edit, the text back to exactly the message, browses again. That
  follows from comparing text; the spec did not raise it.
- **Modifiers and marked text pass through.** Only Shift, Option, Command and
  Control pass a key by modifier. Other flags do not, so an arrow key carrying
  `.numericPad` still recalls. Marked text is checked the way Return checks it,
  with the field editor's `hasMarkedText()`. Both handlers read the editor from
  `draftEditor`.
- **Resets.** Sending resets the position. A chat switch recreates `ChatView`
  (`.id` in `NatterApp.swift`), so its `@State` starts again. Both are read from
  the source, not observed.
- **Not done.** The caret is not moved to the end of a recalled message. That
  would need a `TextSelection` binding, which writes view state on every caret
  move, or an editor call after SwiftUI has pushed the text. Neither was tried.
- **Verified.** `swift build` with no warnings in the touched files; the full
  `scripts/swift-test-checked.sh` run, 19 of 19 targets; and a mutation check of
  the rule's 16 tests in `MessageDraftHistoryTests`, each failing under a
  deliberate break of its own rule (2026-10-09). No key event was sent, and the
  app was not launched.
- **Not verified.** Real arrow keys reaching `onKeyPress` before NSTextView's
  `moveUp:`; Up and Down moving the caret in an edited multi-line draft; Shift-
  and Option-arrows still selecting; a real input method's marked text leaving
  Up and Down to the system; where the caret lands after a recall; and whether
  SwiftUI's `KeyPress.modifiers` carries `.numericPad` for arrows (the rule
  ignores it either way). That AppKit sets `.numericPad` on arrow keys is
  believed, not measured.

*As implemented 2026-10-11 (natter#240 follow-up, the recall setting):* the
owner was asked whether Up-arrow recall should skip spoken messages, and
answered "Make it configurable." (2026-10-11).
- **The setting.** `AppPreferences.recallIncludesSpoken`, in `preferences.json`
  beside `openChangesAutomatically`. **Default on**, which is how recall behaved
  before, so nothing changes until it is turned off. A file without the key,
  or with a value that does not decode as a Bool, reads as on, and costs no
  other field. `AppModel.setRecallIncludesSpoken` saves it.
- **The sheet.** A "Recall spoken messages" toggle in the Settings sheet's
  Microphone section, with one sentence appended to that section's footnote.
  It is there because a section of its own would need a header symbol the
  concept registry does not have. Like the default model, it is a draft:
  Apply commits it, Cancel discards it. `SettingsSheet`'s `onApply` therefore
  takes a third value, and `ChatView`'s sheet call passes it to the setter.
- **The filter.** `MessageDraft.recall` takes `includeSpoken`, with no default,
  so a caller has to decide; `ControlsBar.handleDraftRecall` passes the
  preference. When it is off, a `.user` turn whose `origin` is `.spoken` is
  not offered. **A turn with no origin counts as typed** and stays: it was
  saved before natter#250 recorded origins (or carries an origin this build
  does not know), nothing says it was spoken, and dropping it would hide old
  typed history as well. `recallBrowsing` is now an index among the offered
  messages. If the setting changes while browsing, the index may point at a
  different message, and then the text no longer matches, so browsing ends:
  the existing rule, not a new one.
- **Unchanged.** The empty-field and unedited-field rules, modifiers and
  marked text passing through, and the resets on send and chat switch.
- **Verified.** `MessageDraftHistoryTests` and `AppPreferencesRecallTests`,
  each new test mutation-checked (the commit message of 0e969a9 lists the
  breaks), the full `scripts/swift-test-checked.sh`, and `swift build` with no
  warning that a build of 32901b8 lacked. **Not verified.** The toggle was not
  seen (no window was shown), no key event was sent, and the app was not
  launched.

*As implemented 2026-12-15 (Session notes):* the owner set up a Claude Code
Stop hook that keeps a note of every Claude Code session on the Mac in an
Obsidian vault, one note a day, and asked "Can we make it configurable from
the app?" (2026-12-15). The Claude desktop app has no place for a setting of
our own, so natter holds it.
- **The file.** `session-notes.json`, beside `preferences.json`
  (`AppSupportLocator.sessionNotesFile`, redirected by `NATTER_SESSION_NOTES_FILE`):
  `{"dailyFolder": "Daily", "vault": "/abs/path"}`, or `"vault": null` for off.
  It is the only copy of the setting, on purpose not part of `AppPreferences`:
  a second copy would drift from the one the hook reads. **The hook depends on
  this shape**: renaming a key or dropping the explicit null is a breaking
  change to a program outside this repository (the owner's
  `~/.claude/hooks/obsidian-session-log.py`, which reads the file first and
  falls back to its own `env` setting only when there is no file or it does not
  parse). `SessionNotesSettingsCodingTests` pins both.
- **Not asked versus off.** No file means natter has never been asked and the
  hook keeps its own setting; `AppModel.sessionNotes` is then nil and the sheet
  says "Not set here". A file with a null vault is natter saying off. So the
  file is written only when a folder is chosen or cleared, never at launch
  (`AppModelStoreLocationTests` still lists exactly two files) and never by an
  Apply that changed nothing (`SettingsSheet.appliedSessionNotes`,
  `AppModel.setSessionNotes`).
- **The sheet.** A Session notes section after Claude's reach, with its own
  header concept `sessionNotes` (`note.text`, ADR 0022). Not inside Claude's
  reach: that section is what the agent may read and write, and this folder is
  written by a hook. A folder picker with Clear, and a daily-notes folder field
  that is normalised only at Apply (`SessionNotesSettings.normalizedDailyFolder`:
  no empty, absolute or `..` path), so typing `Work/` is not cut back to `Work`.
  Apply hands the sheet's values back as `SettingsSheet.Applied`, a struct,
  where it used to be three positional closure parameters.
- **A known limit, stated in the footnote.** A session natter starts is
  attributed to natter by macOS privacy controls, so a vault in Documents,
  Desktop or iCloud Drive may be unreadable to it until natter is given access
  (the TCC finding in `docs/archive/DEBUGGING-HANDOFF.md`). Not tested.
- **Verified.** `SessionNotesSettingsCodingTests`, `SessionNotesApplyTests`,
  `AppModelSessionNotesTests` and `AppModelStoreLocationTests`; each new test
  was mutation-checked (six breaks, listed in the PR). The hook's four cases
  (no file, a folder, null, an unreadable file) were run by hand against a
  real transcript. **Not verified.** The sheet was not seen: no window was
  shown and the app was not launched.

*As implemented 2026-10-09 (natter#247):* an empty chat now says what to do.

- **What shows.** `EmptyTranscriptView.swift`'s `EmptyTranscriptView` is a centred placeholder over the transcript while `viewModel.transcript` is empty: the SF Symbol `waveform.and.mic`, "Start talking, or type a message", one line on how to talk in the current mic mode, and a compact line of model · folder · mic mode. It disappears with the first turn, and as soon as partial text (live speech) appears. No example prompts, as the PM decided.
- **Where it sits.** `ChatView.swift` puts `emptyTranscriptOverlay` on `transcriptScrollView` as an `.overlay`, never inside the scroll view. The overlay is a plain `if`, with no transition and no animation, and `.allowsHitTesting(false)`. An overlay does not change the content or container heights that the FOLLOW rule watches (#31), so the transcript's scroll rules are untouched. TranscriptView's own jump-to-bottom button shows only when the transcript is non-empty, so the two never appear together.
- **The sentences** come from the pure statics `howToTalk(micMode:isRunning:)`, `summary(model:folder:micMode:)` and `folderName(workspaceDirectory:)`, tested in `EmptyTranscriptViewTests` (NatterCompositionTests). The gated phrases are copied from `StatusCapsule.statusLabel`, not shared, so the capsule is unchanged. A wording change has to be made in both places.
- **Decisions the spec left open.** Open mic while running says "Natter is listening, so just start talking", because "Natter listens once you press Start" would be wrong once Start has been pressed. Open mic not running uses the spec's sentence without a "Press Start, then" prefix, which would say Start twice. The model shown is the configured one (`ModelCatalog.name(for:)` of `effectiveConfig.model`, falling back to the default), not `viewModel.activeModel`, so it does not change when the session starts. There is no glass container: the placeholder is text over the transcript, and glass is for the controls and the status capsule.
- **Verified:** `swift build` exits 0 with no warnings in the touched files. `scripts/swift-test-checked.sh` reports OK for all 19 test targets (exit 0). The new tests pass (`swift test --filter EmptyTranscript`: nine test functions in four suites, one of them parameterized over six cases). Each change was mutation-checked against the committed code: the first set is in the commit message of 4feec59, and the review changes' set is in the commit message of the review-fix commit on top of ee9d008. An offscreen `ImageRenderer` render of four variants, light and dark, was looked at (a scratch test, not committed).
- **Not verified:** how it looks in the running app. It has not been seen live, so the spacing, the weight and whether it reads as quiet need a person to look.
- **For a person to check live.** (1) Start adds notices only on the local-voice path. `VoiceSession.ensureLocalVoicesInstalled` appends "Setting up the local voices" when the TTS engine is not `.apple` and no usable venv exists, then "Local voices are ready." when that finishes, and the install failure's notice if it fails. The default engine in `ClientAudioConfig` is `.kokoro`. On a first run that needs the download, the placeholder goes at Start, so the running wording is not seen; with voices installed, Start adds no notice. (2) The placeholder hides as soon as partial text appears, so it never sits over live speech. `partialText` is the joined finals and volatile tail, recomputed only while no turn is in flight (`UtteranceAssembler.accumulate`), so it normally stays non-empty from the first words to the send. If it goes empty again before the first turn, the placeholder comes back for a moment, with no animation to soften it. (3) A restored chat with pending speech hides the placeholder too, because `seedSnapshot` puts that text into `partialText`. A person should watch the start of a first utterance for the flicker in (2).
- *Changed after review 2026-10-09:* (1) `workspaceName` in `QuickConfigBar.swift` now calls `EmptyTranscriptView.folderName(workspaceDirectory:)`, with `?? "No Folder"`, so the folder rule lives in one place; the picker's behaviour is unchanged. No test reaches `workspaceName` (it is private, in a View), so its wiring is checked by reading: breaking the wiring passes the suite, and breaking the shared helper fails `EmptyTranscriptFolderNameTests`. (2) The placeholder also hides while `viewModel.partialText` is non-empty, through the pure `isShown(transcriptIsEmpty:partialText:)`, tested in `EmptyTranscriptIsShownTests`. The overlay is still a plain `if`, with no animation. (3) The symbol is `accessibilityHidden`, so VoiceOver does not read its name. (4) `StatusCapsule.swift` has a pointer comment: its gated phrases are repeated in `howToTalk`, copied rather than shared, so a change to one should change both. (5) The three statics are `nonisolated` because `View` is `@MainActor`: without it they are inferred main-actor-isolated, the build warns, and the synchronous tests crash at run time (checked by removing the keyword: the test process exited with signal 5).

*As implemented 2026-10-10 (natter#246, #187):* the controls row fits the
window, and the window floor is now checked against what the chat needs.
Measured and rendered over 72a1d02 on macOS 27 in scratch harnesses; the app
itself was not launched.

- **The defect.** Asked for its size at an offered width (`sizeThatFits`, the
  call a layout makes), `ChatView` reported 1196 pt for any width under 1200 in
  open mic, 1235 in toggle mode, up to 1322 in push-to-talk, and 1379 in
  push-to-talk with a long folder name and an approval pending. The window
  floor is 900 and the sidebar's own minimum 240, so the chat has 660 pt
  at the floor. In a scratch SwiftUI scene of the same shape (`WindowGroup`,
  `NavigationSplitView`, `.windowResizability(.contentSize)`, stand-in detail
  content; not this app) a detail whose minimum is 1086 got a column 1326 wide
  in a 900 window, so what did not fit lay past the window's right edge (read
  from the frame sizes, not seen), and the window's own minimum stayed 900:
  `.contentSize` never saw the chat's width.
- **The arrangement** is `ControlsRowLayout.swift`: a `Layout` over three
  subviews, the action buttons (`ControlsBar.actionButtons`), the quick-config
  pickers (`quickConfigControls`) and the folder chip (`folderChip`). One row
  exactly when the three fit side by side at their ideal widths
  (`ControlsRowArrangement.choose`, pure): the layout as before, pickers and
  chip trailing. Otherwise the buttons and the chip keep the first row (all
  glass) and the pickers take a second (all menus). On their own row the
  pickers keep their words while that fits (`ViewThatFits`), then show only
  their icons, the word moving to the tooltip, and below that shrink until a
  long value truncates ("Ask for everyth…"). Measured: the buttons are 300 to
  430 pt wide (more with a Talk button), the labelled pickers 869, the icon-only
  ones 663 and the "No Folder" chip 111. So a pane of 1330 pt or more gets one
  row (open mic; push-to-talk 1456); from 901 pt the pickers keep their words;
  from 695 they keep their values; under that they shrink. Barge-in is on a
  visible row in every case (issue #18).
- **Why a `Layout` and not a `ViewThatFits` over whole rows** (the first plan):
  each `ViewThatFits` child is its own subtree, so a switch rebuilds the Talk
  button, and a hold-to-talk press under way would never get its `onEnded`
  (`talkButtonPressed` stays true, `micRelease()` never runs, the next press hits
  the `!talkButtonPressed` guard). The label narrows by 19 pt when pressed, which
  can itself push the row over a threshold. This was argued from SwiftUI's
  behaviour, not reproduced: no gesture could be synthesized in a harness. Here
  the buttons are the same views in either arrangement. `ViewThatFits` is kept
  inside the pickers only, where rebuilding a menu costs nothing.
- **Placement uses the measuring proposal.** An `HStack` offered exactly its own
  reported ideal width can come back narrower and squeeze its labels: the
  buttons' row did, and the idle Talk label rendered as "Hold to T…" until each
  child was placed with the proposal it was measured with (found in a render,
  2026-10-10; measured on a copy of that row: 394 pt, not its 426 ideal, for
  offers of 400 to 430).
- **`fittingSize` no longer tells the story.** It reports the IDEAL size, which
  is the one-row width on purpose (1330 pt open mic, from 1346 before), so it
  cannot show the fix. What shows it: the width the chat reports when offered
  560 to 1700 pt, in six states (open mic, hold to talk, tap to talk, a long
  folder name, an approval pending, all of those at once), is exactly the width
  offered. Its fully squeezed minimum is about 340 pt. `ChatViewWidthTests`
  holds this at 660 and at 560.
- **The window floor stays 900**, now `WindowLayout.minWidth` so the test reads
  the app's own number. The chat gets 660 pt at the floor (the sidebar at its
  own minimum, 240), and is tested down to `WindowLayout.chatMinWidth`, 560.
- **The chat column declares that 560** (`NatterApp.swift`:
  `.navigationSplitViewColumnWidth(min:ideal:)` on the detail), added in a
  second commit the same day after the first version left it out. In the scratch
  scene, without it the sidebar could be dragged to 800 in a 900 pt window and
  the detail column was then 1126 wide, past the window's edge. With it AppKit
  stops the divider at 340 pt in a 900 pt window and at 740 in a 1300 pt one,
  shrinks a 600 pt sidebar to 340 when the window is brought down to 900, and
  does not raise the window's own minimum (still 900). `ideal` is required by
  the API; 560, 660 and 1330 gave the same geometry. Rendered through the real
  `ChatView` (900 pt window, divider dragged to its maximum): columns 340|900
  with the declaration, 800|1078 without, and the chat's controls cut off at the
  window's edge. The declaration is scene code and has no test (it needs a
  window); `ChatViewWidthTests` holds the numbers it promises (the floor leaves
  at least 560, and the chat fits 560).
- **Small decisions.** Mic and Capability gained tooltips naming them (the
  word is gone in the icon-only form); Barge-in's and Model's are unchanged.
  The folder chip's full path is its tooltip, and a name that has to give way
  is shortened in the middle. A cap on the chip's width was tried and dropped:
  the layout only ever offers it what the buttons leave, and a cap changed the
  full-width look for long names. The chip left the pickers' `HStack` for the
  first row because it is a glass button like the others, and because with the
  chip there the icon-only pickers are about 5% short at the default window
  (663 pt wanted of 628) instead of 20%.

*As implemented 2026-10-09 (natter#244):* ⌘F searches the open conversation. A
bar opens above the transcript (a field, "3 of 12", previous, next, close); the
bubbles of the matching turns are outlined, the current one more strongly;
Return or ⌘G steps to the next match, ⇧Return or ⇧⌘G to the previous, Esc
closes. v1 marks whole bubbles: the term is not marked inside one, which needs
the raw to rendered range mapping natter#135 is building (the #188 note above
says where it would go). Every measurement below is from a scratch harness, not
from the app, and carries its date; the work ran past midnight, so some are
2026-10-10.

- **The pieces.** `TranscriptSearch` is pure: `matches(query:in:)`, `fold`,
  `shown`, `step`, `settle`, and `Found`, the search as the view reads it.
  `TranscriptFind` is the bar's state: whether it is open, the query, the id of
  the match the user last landed on, a scroll request and a focus request, and
  the folded text it keeps. `FindBar.swift` is the bar, an extension of
  `ChatView` like `ChatTitleHeader.swift`. `searchOutline` in
  `TranscriptView.swift` draws the outline. `AppModel.register(find:)` and
  `keyChatFind`, and three items in `NatterApp.swift`'s `.commands`, are the
  menu. In `TranscriptViewKit`, `TranscriptScrollRequest` and the JUMP rule are
  the scroll. TranscriptViewKit has no README, so its change is recorded here
  and in the file's own comments.
- **What matches.** A user or assistant turn whose raw `ChatTurn.text` holds the
  query, ignoring case and diacritics (`cafe` finds `Café`, and a letter typed
  as one character finds the same letter typed as a base and an accent). A
  notice never matches. An empty query matches nothing, and so does one that
  folds to nothing; any other is taken as typed, spaces included. The unit is
  the turn, so the count is the number of matching turns. Because the text is
  the raw one, a query inside Markdown markup (`**x**`) or in a link's
  destination matches a bubble that does not show it (`ReplyLink` prints a
  link's host, not its URL). That is the price of v1 without the mapping, and it
  goes away with natter#135.
- **How, and what it costs.** Both sides are folded
  (`String.folding(options:locale:)`, case and diacritics, no locale, so a
  result does not depend on the machine's language) and the folded bytes are
  searched with `memmem`. It is not `range(of:options:)` per turn: with case and
  diacritics ignored that call costs about 170 ns a byte when nothing matches,
  and it would run over the whole conversation for every keystroke and every
  draw. Measured 2026-10-10 on Apple silicon, release and debug builds alike, a
  few runs each, with other builds running on the machine, so good to a factor
  of two: `range(of:options:)` took 4 to 6 ms for 100 turns of 300 characters,
  21 to 27 ms for 500, 190 to 330 ms for 2,000 of 600. Folding alone is a tenth
  of that or less (2 to 29 ms for the 2,000, the high end with accents in nearly
  every turn), and happens once per text. `TranscriptFind` keeps each turn's
  folded text and whether it matched, keyed by the turn and checked against its
  text, so: the keystroke that first asks folds the conversation (0.2 to 0.5 ms
  at 100 turns, 0.8 to 1.2 ms at 500, and at 2,000 of 600 characters 5 to 6 ms,
  or 27 to 36 ms with accents in nearly every turn); a later keystroke folds
  nothing and costs 0.1 to 2 ms; and a draw, which `ChatView` does for every
  streamed delta and volatile speech result (how often that is, up to dozens of
  times a second, is reasoning and was not measured), costs 0.01 to 0.7 ms in a
  release build and 0.03 to 1.3 ms in a debug one (3 ms in one debug run, with
  the machine busy) at up to 2,000 turns, folding only the turn that changed.
  `TranscriptFindTests` counts the folds (`turnsFolded`). Closing the bar lets
  all of it go.
- **Where it differs from Foundation's search.** On ASCII, accented Latin
  (composed and decomposed), Greek, CJK and typographic punctuation the fold
  gives `range(of:options:)`'s answer on 40,000 random pairs
  (`TranscriptSearchFoldingTests`, seeded). It differs for the few characters
  that fold to several letters: `ß` is `ss`, the `ﬁ` ligature is `fi`, and the
  fold finds part of one (`stras` in `Straße`, `i` in `ﬁ`) where Foundation's
  search does not. The tests pin that as the behaviour.
- **The current match.** It is an id, and the position in "3 of 12" is looked up
  from it among the matches, which are derived from `viewModel.transcript` each
  time the chat is drawn (not stored). So a reply that streams in, or a turn
  that starts to match, changes the count and nothing else: no scroll, no change
  of the current match. The first match is the newest. Return and ⌘G go toward
  the newest and wrap to the oldest, ⇧ the other way (a question for the owner
  in the PR). Typing keeps the current match while it still matches, and when it
  does not takes the first match after it in the conversation, else the newest,
  so the view does not wander as the query narrows. Typing that moves the
  current match scrolls to it; the transcript changing never does, because a
  jump unpins the follow.
- **Scrolling and #31.** The kit's JUMP rule acts when `scrollRequest` changes:
  it unpins, then `ScrollPosition.scrollTo(id:anchor:)`, instantly, from the
  action of `onChange(of: scrollRequest)`. The argument that this is not #31
  again is in the file's comments: the action runs from SwiftUI's run-loop
  observer and not inside `NSHostingView.layout()` (a stack dumped from inside
  it, 2026-10-09, four jumps), and the value it observes changes only when the
  caller asks. On a scratch harness that copies the kit (300 rows from 13 pt to
  several hundred, a `LazyVStack`): a jump to a row not yet realized put the
  row's middle at the viewport's middle in every case the content does not
  clamp, and 75 streamed deltas afterwards moved the viewport 0 pt. Three
  breakages of the kit, each seen to fail: without the row-exists guard the
  follow was left 238 and 243 pt behind after five appended rows (35 to 44 pt
  with it); without the unpin the next streamed rows took the view back to the
  bottom (659 pt); without the no-animation transaction the offset walked 27 to
  30 steps and was still moving 460 ms later, because the `.animation` on
  `isPinnedToBottom` animates the scroll made in the same update (instant with
  it). A scratch copy of `LayoutLoopProbe` that jumped to a random earlier turn
  every 600 ms, toggled a find-bar-sized sibling every 2.4 s and re-pinned every
  fifth step ran three 14 s runs in each of eleven configurations (2026-10-10).
  Most writes in one runloop pass, follow / unpin: 6-21 / 0-15 without the
  search driver, 6-20 / 0-17 with it, 11-28 / 0-25 for the pre-#32 control.
  **What that can show.** The control did not run away in this probe, here or in
  the repo's script before this change, so the probe can show that nothing grew
  and cannot show that the change is safe; the claim rests on the stack and on
  the absence of a feedback edge. And `scripts/verify-layout-loop.sh` never
  exercises JUMP: `LayoutLoopProbe` passes no request, so the rule's `onChange`
  cannot fire there. All it can show is whether the new modifier, property and
  `Sendable` bound disturb the default path, and its before and after cannot be
  compared as they stand: most writes in one pass (follow / unpin, 3 runs a
  config) were 6-19 / 0-15 before the change and 6-23 / 0-16 after, the second
  taken while other jobs held the machine (one-minute load average 12 to 22).
  Sequential passes of the script on two scratch copies of the tree, the kit's
  file as it was at `bd718b4` and as it is, disagreed with each other (the new
  kit higher in three passes, lower in the first) while the machine's load went
  from 2 to 42. What held up is a rotation of four copies run back to back,
  every one in every position, 80 runs of 10 s on a mostly quiet machine
  (median load 3.5): the old kit, a second copy of it as an A/A control, the new
  kit, and the new kit without the JUMP `onChange`. Mean follow peaks were 6.55,
  6.40, 6.75 and 6.35, and against the old kit the rank-sum p was 0.94 for the
  A/A copy, 0.94 for the new kit and 0.68 for the one without the `onChange`. No
  difference this probe can see, which at 20 runs a copy is not the power to see
  a small one.
- **The bar.** A sibling of the transcript in `ChatView`'s stack, outside the
  scroll view, one line and a fixed 34 pt tall, with a count in monospaced
  digits, inserted without animation: it moves the transcript's container once
  when it opens or closes, which FOLLOW handles as it does a window resize, and
  never again. The probe above toggles a sibling of that height.
- **The outline.** An always-present `.overlay` of
  `RoundedRectangle.strokeBorder`, out of hit testing, whose colour and width
  change: accent for an assistant's bubble (0.45 opacity and 1.5 pt for a match;
  full and 2.5 pt for the current one), the window's text colour for a user's,
  whose bubble is the accent colour itself. White was tried first and vanished
  against a light window where the bubble's edge meets it. A bubble's laid-out
  size, marked and unmarked, differs by 0.0 pt over 18 cases (2 styles, widths
  240, 320 and 480, texts of 2, 63 and 360 characters;
  `NSHostingView.fittingSize`, the repo's own bubble code copied into a
  harness). Rendered offscreen, light and dark: the bar's states and the
  outlines read clearly in both. One thing seen: a one-pixel tick on the right
  edge of an assistant bubble's ring in the offscreen render, at what is
  probably a fractional width, not a size difference.
- **Space.** `KeyMonitor` makes Space the talk key unless a text field has the
  keyboard, and `ControlsBar`'s Send Now has a bare-Space shortcut with the same
  exception. The find field is the same, or a search for two words toggles the
  microphone, so `handleSpaceKey` and Send Now's shortcut check
  `findFieldFocused`. It is a flag of its own and not `isRenamingChat`, so the
  two fields cannot overwrite each other's claim, and it has no
  empty-means-talk-key allowance, since the find field is empty when first
  focused. View code, not unit-tested; see "Not observed".
- **Keys in the field.** Return steps forward, ⇧Return back, Esc closes.
  `onKeyPress(.return)` sees a Return before `onSubmit` does, and handling the
  Shift-Return there keeps the submit from also firing; `NSApp.currentEvent` did
  not carry the Return's Shift by the time the submit action ran. Esc is
  `onKeyPress(.escape)`, as in `ChatTitleHeader`. Focus is set one runloop turn
  after the bar opens, as `beginTitleEdit` does. Checked with synthetic
  `NSEvent`s through `NSApp.sendEvent` (2026-10-10), in an app bundle launched
  through LaunchServices so that it was active, over the repo's `FindBar.swift`
  and `TranscriptFind.swift` and a stub chat: ⌘F with the draft field focused
  moved the keyboard to the find field; typing, a space and Delete edited the
  query; Return, ⇧Return and ⌘G stepped once each; Esc closed the bar and
  emptied the query; ⌘F again refocused it; with another window key, ⌘G did
  nothing.
- **The Edit menu.** Find…, Find Next and Find Previous (⌘F, ⌘G, ⇧⌘G) after
  Select All, in the scene's `.commands`, acting through `AppModel.keyChatFind`:
  the find bar of the chat whose window is the key window (`ChatView` mirrors
  `controlActiveState` into `TranscriptFind.isInKeyWindow` and registers its bar
  on appear; more than one chat can be on screen, File ▸ New Window, hence a
  list of weak references). Not `.searchable` (a field in the toolbar, without a
  count or stepping), and not a focused scene object or a focused value, which
  was the first design and which I built and ran: the Commands body saw the
  object, but SwiftUI refreshed the menu item's enabled state and action only
  when something asked the menu's delegate for `menuNeedsUpdate` (opening the
  menu does), so ⌘F, cold, did nothing and an action read the object as nil; the
  same ⌘F through the model opened the bar (synthetic key events, 2026-10-10;
  plain AppKit does validate a target at key-equivalent time, it is SwiftUI's
  lazily refreshed items that do not). That is also why the items are never
  disabled: Next and Previous are enabled with the bar shut and do nothing then.
  AppKit handed ⇧⌘G to the first item on the letter G, Find Next, whatever Shift
  said (a plain `NSMenu` and synthetic events, 2026-10-10), so Find Next reads
  Shift itself (`NSEvent.modifierFlags`, which a synthetic event does not set,
  so that is not checked). One more finding: a helper method on a `Commands`
  struct, called from a `CommandGroup`'s buttons, crashed the harness in
  `swift_task_isCurrentExecutor` the next time the body was evaluated (two runs,
  SIGSEGV); the commands are written inline in the scene, as `Toggle Barge-in`
  is.
- **Not observed.** The app was not launched (it reads and rewrites the
  developer's chat list). Not seen with a real keyboard, mouse or scroll: the
  Shift in ⇧⌘G, Space in the find field with the key monitor live (a gated mic
  running, and Send Now with an ungated one), the real jump-to-bottom button
  re-pinning after a jump (the harness presses a copy of its action), a user's
  scroll after a jump, ⌘F with the Display window in front, a second window, the
  bar in the real window in light and dark, and a streamed reply with the bar
  open on a long conversation.

*As implemented 2026-10-10 (ADR 0022):* `StatusCapsule.swift` and
`ApprovalCardView.swift` take their look from `NatterStyle` and nothing else is
migrated yet (`ControlsBar`, `QuickConfigBar`, `NatterApp.swift` and the transcript
files were left alone on purpose: other work is changing them). *(Iteration 2,
below, changed what this paragraph and the next three bullets describe, and
`QuickConfigBar`'s barge-in label now draws through the registry.)*
- **`StatusCapsule`.** The capsule is `.natterStyle(.status(statusKind))`: the glass
  tint, text colour, shape and padding come from the module's table, and the icon is
  built from `statusKind.icon` (a spinner, or a symbol with an optional repeating
  effect). What stays here is which kind to show: `ChatView.statusKind(for:awaitingApproval:)`
  (`nonisolated static`, pure) puts a failed turn first, a turn waiting on an approval
  next, and the pipeline's `ChatStatus` after that, where `.starting`, `.installing`
  and `.thinking` are one `.busy` look (since iteration 2, `.thinking` is a look of its
  own). It replaced three `switch`es (icon, tint, text
  colour) that each had to repeat that precedence. The label reads the same kind: `statusLabel`
  passes it to `ChatView.statusText(...)` (pure, `nonisolated static`), which says the waiting
  text exactly when the look is `.awaitingApproval`, so the words and the look cannot drift
  apart (it used to repeat the precedence by hand, next to `isFailed`, which is gone). The icon carries `.id(statusKind)`: one view per look, as the old per-case
  branches had, so an approval arriving while Claude speaks still cross-fades the icon
  (without the id, speaking and waiting-for-approval, and idle and failed, would update
  one view in place; checked by a scratch probe, since no render shows transitions).
  *(Since iteration 2 the id is `statusKind.icon`: see below.)*
- **`ApprovalCardView`.** The card is `.natterStyle(.card, .caution)`, its header icon
  is `Image(concept: .approvalPending)` in `Intent.caution.color`, and the three buttons
  are `.natterStyle(.action, …)`: Allow once primary and prominent, Always allow plain
  glass, Deny destructive glass. What each button does is unchanged and still decided
  only here (`model.decide(ask, …)`).
- **Same look, on purpose.** Both views draw the modifier chain they drew at 72a1d02
  with the same values. The inconsistencies that reproduces are marked
  `TODO(style-roles)` at the call sites and recorded in ADR 0022: the card's tint is
  0.22 where the status chip's caution is 0.35, a failed capsule is red text on red
  glass, the hint is `.tertiary`, the three approval buttons have no symbols, and
  fonts and the text hierarchy are still literals. *(Iteration 2 resolved all but the
  fonts: see below.)*
- **Checked by:** `StatusKindMappingTests` (below) for the precedence; `NatterStyleTests`
  for what each look is; and a scratch before/after render of 42 states (46 compared, with four
  housekeeping renders) in light and dark with an active key window (`Sources/NatterStyle/README.md` has the method and the
  result), and for the icon's view identity a scratch probe over every pair of looks. The views were not looked at in the running app.

*As implemented 2026-10-10 (ADR 0022, iteration 2; `Sources/NatterStyle/README.md` has the
commits, the before and after of each, and the evidence):* three files here change, and
nothing else.
- **`ApprovalCardView`.** The card's tint is the canonical `soft` (0.25, was 0.22). Each
  button has a symbol through `Label(_:concept:)`: Allow once `.allowOnce` (a check),
  Always allow `.approvalAllowed` (a shield with a check), Deny `.approvalDenied` (a shield
  with a cross); the button styles, tints and `model.decide(…)` calls are exactly as before.
  The hint "or say yes / no" is `.secondary` (was `.tertiary`), and "+N more" is
  `.natterStyle(.badge)`, a small neutral glass capsule. The header's lock is the filled
  `lock.badge.clock.fill` (the fill rule: a waiting approval is a live state). The card
  is not on the security checklist's `paths` block (`docs/SECURITY-REVIEW-CHECKLIST.md`):
  only how it looks changed, not what a button does.
- **`StatusCapsule`.** A failed capsule's label is primary text and only its icon is red
  (`natterStatusIconStyle`, on the icon, inside its `.id`); `ChatStatus.thinking` maps to the
  new `StatusKind.thinking` (purple glass at `soft` 0.25) and `.starting` and `.installing`
  stay `.busy`; the icon's id is `statusKind.icon`, so looks that share an icon (the
  spinner) share a view, exactly the partition the pre-migration code had. A scratch probe on the real
  view code over 14 input states, 182 ordered pairs: 0 differ from that partition, and the
  capsule itself is never replaced. The waiting capsule's lock is the filled one too.
- **`QuickConfigBar`.** One line: the barge-in picker's label is
  `Label("Barge-in", concept: off ? .bargeInOff : .bargeIn)` instead of a `systemImage:` that
  named `ear.slash` when off (not a symbol: see the hazard below, now resolved). The other
  three pickers and the folder button still name their symbols, unchanged: that is the controls
  row's own migration. `ControlsBar` and the transcript files were not touched.

*As implemented 2026-10-11 (ADR 0022, iteration 2b, the owner's "use Liquid Glass in the sidebar and
settings too"; `Sources/NatterStyle/README.md` has the commits, the before and after of each, the decisions
and the evidence):* two files change, and nothing else here.
- **`SettingsSheet`.** Cancel and Apply are `.natterStyle(.action, .glass)` and
  `.natterStyle(.action, .primary, .prominent)` in a `GlassEffectContainer(spacing: 8)`; Clear and Choose... are
  small glass buttons in one container beside the workspace path, and Remove (each tool permission's row) a small
  red glass one (`.destructive, .glass`). The eight section headers are `Label("…", concept:)` with
  `.natterStyle(.sectionHeader)`: the system's bold title and a light, hierarchical, secondary symbol in an 18 pt
  slot (Microphone, Barge-in and Model reuse the quick-config row's `micMode`, `bargeIn` and `model`). Footers are
  `.footnote` (were `.caption`), "Voice (engine default if empty)" is "Voice name" with the prompt "Engine
  default", and the fixed 600 pt height is `minHeight: 480, idealHeight: 600`. What each control does is the same
  code: `onApply`, `onRevoke(tool)`, `dismiss()`, `chooseWorkspace()` and the draft bindings are untouched, and the
  keyboard shortcuts (Escape cancels, Return applies) are still on the two buttons. No glass sits behind the Form.
- **`ConversationSidebarView`.** A row has no icon (the title starts 30 pt sooner), the context menu's Rename,
  Name Automatically and Delete have symbols (`pencil`, `sparkles`, `trash.fill`, from the registry; the buttons'
  actions, `role: .destructive` and `.disabled(conversation.titlingSlice == nil)` are the same code), and New Chat
  has `.help("New chat")`. The `List`'s selection pill and material are the system's. New Chat's symbol is still the
  literal `square.and.pencil`, deliberately (see NatterStyle's README); *update 2026-10-11: it is `newChat` now,
  see the F4 and F11 note below*. The delete confirmation dialog is unchanged.
- **Not touched:** `ControlsBar`, `QuickConfigBar`, `ChatView` and its toolbar, `ChatTitleHeader`, the transcript
  files, `EmptyConversationView` (other work is changing them: the F4 and F11 note below), and `Reset to defaults` in the
  settings sheet.
- **Checked by:** `NatterStyleTests` (58 tests, for the role and the concepts the two views draw); a scratch
  render of the real `SettingsSheet.swift` and the real `ConversationRow`, before and after, light and dark, with
  flat stand-ins for glass and no window ever shown; a scratch read of the real context-menu block as the `NSMenu`
  SwiftUI builds (before: no item had an image; after: all three do; the disabled state of Name Automatically as
  before). The views were not looked at in the running app.

*As implemented 2026-10-11 (natter#251):* `ReplySay.swift` moved to NatterSpeech,
so that `natter chat` can strip a reply with the same function. NatterSpeech's
README says why that module. Nothing about the bubble changed.
`ReplyMarkdown.swift` imports NatterSpeech and calls `ReplySay(reply).shown` as
before. The type's code is the same apart from `public` on the four names a
caller uses, and the grammar above still describes it. Its tests stayed in
`Tests/NatterCompositionTests`, with one added import each. Since this was
integrated with natter#242 (2026-10-11), `TranscriptCopy.swift` and
`TranscriptCopyTests.swift` import NatterSpeech too, for a reply's copy, which is
`ReplySay(turn.text).shown`. Since it was integrated with natter#135 (2026-10-11),
`ReplyReadAlong.swift` imports NatterSpeech as well, and `removedUTF8` is a fifth
`public` name.

*As implemented 2026-10-11 (natter#135, the read-along highlight):* while a reply is read aloud,
the bubble lights the sentence being spoken, so a longer reply can be found again by looking
(the owner, 2026-09-17: "if I can easily see the sentences being said, that's better than
nothing"). The highlight moves as playback moves and is not a progress bar: only the sentence
being said is lit. Where the sentence comes from and when the highlight moves and goes are
NatterClient's (its README); this module draws it.

- **What is lit.** `TranscriptView.assistantRow` hands `AssistantReplyView` the raw range being
  spoken (`speaking`, UTF-16 units of `ChatTurn.text`) for the row named by
  `ConversationViewModel.speakingChunk`, and nil for every other row, so every other row still
  compares equal and is not drawn again. A text segment gets `ReplyRendering.tint` (the accent
  colour at 25%) as the background of the run read from that range, with whatever the rendering
  added between its first and last scalar (a link's ` (host)`, ` | ` between cells); a code box
  gets the same tint on its plate. While narration plays, what is lit is the block it narrates
  (ADR 0021 decision 7): a fence's box, or a table's rows whole. Code and tables are never
  spoken themselves, so block granularity is the only granularity they have; nothing is lit
  inside a table cell by cell.
- **Colour only** (issue #31). Background colour, never a font, a weight or anything that could
  change a row's height, as measured on 2026-10-09 (the bullet above, "The highlight"); the
  offscreen renders of 2026-10-11 gave the same size, 376 by 195 points, lit four ways and
  unlit, light and dark. Nothing writes state, no `GeometryReader`, `PreferenceKey` or
  `.onGeometryChange` is in a row, and nothing animates.
- **The map** (`ReplySourceMap`, pure, `ReplyReadAlong.swift`). For each Unicode scalar a segment
  shows, the UTF-16 offset in the raw reply it was read from, or -1 for text the rendering
  added. What the rendering adds is marked with an attribute (`ReplyAddedText`) where it is
  made (the list prefix and quote mark and the breaks between blocks in `ReplySegments`, ` | `
  and the link note in `ReplyInline`) and taken off before anything is drawn
  (`withoutReplyMarks`; `blocks(for:)` and `segments(from:)` return what they always did, which
  the existing `Reply*` suites confirm). Every other run is looked for whole in the reply less
  its `<say>`s, from where the last one was found and within 4,096 scalars; a run that is not
  there as written (an entity or escape decoded, a soft break's trailing blanks dropped, a list's
  indent taken off a code line) is matched a scalar at a time, each within 64 of the last, and a
  scalar found nowhere near gets -1 rather than pulling the rest out of step. `ReplySay`'s
  removed spans (`removedUTF8`) carry the offsets across the `<say>`s. Foundation's source
  positions were not used, for the reasons under "Positions" above. Where it can be wrong: a
  run's text that also occurs in markup just before it (a link's destination, a table's
  delimiter row) is found there first. That puts one run's origin a few characters back, inside
  markup of the same sentence, so what is lit does not change; `ReplyReadAlongTests.generated`
  found no case where it did, over 60 generated replies.
- **Cost.** The map is made with the segments, once per text, in `ReplyMarkdownCache`
  (`rendering(for:)`; `segments(for:)` is its segments), so moving the highlight re-reads
  nothing: lighting a segment is a copy of its `AttributedString` with one attribute set, 5 to
  10 microseconds. Measured 2026-10-11 in a scratch test on an Apple-silicon Mac with a load
  average of 13: the map adds 0.11, 0.50 and 1.98 ms to the 1.4, 6.1 and 24.7 ms the reading
  takes at 1, 5 and 20 KB in a release build (0.43, 1.94 and 7.66 ms over 1.9, 8.4 and 33 ms in a
  debug build), so about 8% optimised. The cache's byte budget counts the text only; the map
  adds four bytes per shown scalar to an entry.
- **No scrolling**, decided on the issue: the highlight never moves the transcript. When the
  voice is behind the text (it usually is: text streams faster than it is read), the lit
  sentence can be above the viewport while the transcript follows the bottom.
- **Sofa distance / small sizes.** Nothing here has a small or degraded form of its own: the
  bubble is 0.65 of the window's width, and the highlight is the same tint on the same text at
  any size, wrapping with it. Nothing was added for it.
- **The layout-loop probe** (#31). `scripts/verify-layout-loop.sh` itself was not run: its probe is a SwiftUI
  `App` whose window would come up on the screen, and on this machine a scratch host with the
  `.accessory` policy became active (below), which takes the owner's keyboard focus; that the
  shipped probe would too is an inference, not observed, and was not risked. An offscreen copy was run
  instead on 2026-10-11 (a scratch package: `LayoutLoopProbe`'s instrumentation, drivers,
  siblings and pre-#32 control verbatim, the shared `TranscriptView` and this module's `Reply*`
  files and `AssistantReplyView` copied from the branch; a borderless window at -20000,-20000
  in an app with the `.prohibited` activation policy, which reported every run not key, not
  active and on no screen), with the script's five configurations, two 14 s runs each. The
  first try, with the `.accessory` policy, did activate for one 6 s run: the probe app was the
  active app, with no key window and nothing on screen. Peak writes in one pass (follow / unpin),
  over the ten runs of each arm: the shipped plain rows 2–5 / 0–5; Markdown rows with the voice
  simulated and no highlight 3–6 / 0–5; the same with the highlight moving, about 12 moves a
  run, 3–9 / 0–5 (one run at 9). The pre-#32 control: 2–12 / 0–7 with plain rows, and 51, 57
  and 71 follow writes in one pass with Markdown rows and the highlight, so the copy can still
  see the loop. No run died. A second arm put an `.onGeometryChange` on the rows (so its counts
  are not used) and sampled every 100 ms whether the lit sentence, placed by its character
  offset in its row, was inside the viewport: at a window 560 points tall it never left it (449
  samples at 120 ms a word, 487 at 300 ms a word); at 380 points tall and 300 ms a word it was
  off screen in 20 of 491 samples (4%), in every one of the four replies lit. The simulated voice
  is slower than the text, as a real one is; how often a real reply in a real window leaves its
  highlight above the viewport was not measured.
- **Not observed.** The app was not launched, so the highlight was not seen moving under a real
  voice, and how it reads from a sofa was not judged. The tint was rendered offscreen with
  `ImageRenderer` on a plain background, not on the bubble's material in a key window.

*As implemented 2026-10-11 (natter#269):* the bubble reads `<say>` with the speech filter's
grammar, not a copy of it.

- **What changed under `ReplySay`.** It is now the reply less the elements `SpokenReplyFilter`
  narrates (NatterSpeech's README, which also says why this shape and not a shared line
  classifier). The part B scan described above is a frozen oracle in NatterSpeech's tests.
  A random-reply fuzz holds the new `ReplySay` to it byte for byte while a reply arrives
  (`ReplySayReferenceFuzzTests`). Every `ReplySay*` suite here ran unchanged, and so did the
  agreement corpus.
- **Completeness.** The one known difference is closed. `TranscriptView.assistantRow` hands
  `ChatTurn.isComplete` to the cache's empty-bubble check and to `AssistantReplyView`
  (`isComplete`, a stored value that is part of its equality). `ReplyMarkdownCache` keys an
  entry by the text and completeness. So a finished reply that ends in `<`, `<s`, `<sa` or
  `<say` where a line's content starts shows it, as it is spoken. A growing one still holds it
  back.
- **Two lines in the row.** The edit to `TranscriptView.swift` is two lines in `assistantRow`,
  each a parameter. Nothing writes state and nothing reads geometry (issue #31). The bubble's
  background was not touched.
- **Copy and the read-along.** Copy follows the bubble: `TranscriptCopy.text(of:)` reads with
  the turn's completeness, so a finished reply's last begun tag is copied. The read-along map
  reads through `rendering(for:isComplete:)`, so its shown text and its removed spans come from
  the same `ReplySay`. For a reply still arriving, both are the bytes they were before (the fuzz
  above).
- **Search did not change.** ⌘F still searches `ChatTurn.text`, hidden `<say>` included.
  Whether it should search the shown text is the owner's open decision (natter#269).
- **Not observed.** The app was not launched. No view was rendered for this change. A row
  that first appears at the moment a reply completes was not watched.

## What it must never depend on

`NatterComposition`, `NatterProtocol`, `NatterClient`, `NatterApprovals`,
`NatterAgent`, `NatterSpeech`, `NatterPersistence`, `TranscriptViewKit`,
since 2026-09-27 `DiffViewKit` (the Changes window, ADR 0017), and
since 2026-09-24 `NatterSupport` (`architecture/modules.json`), which
`AppPreferences.swift` and `ChatStore.swift` always imported but reached only
transitively until every import had to be a direct edge, since
2026-10-03 `NatterCanvas` (the Display window's canvas tabs, ADR 0019; it
needs no WebKit import of its own, since a panel is hosted as an `NSView`), and
since 2026-10-10 `NatterStyle` (the style-role tokens, ADR 0022: a leaf with no
edges of its own, imported by `StatusCapsule`, `ApprovalCardView` and, since iteration 2, `QuickConfigBar`, and, since iteration 2b, `SettingsSheet` and `ConversationSidebarView`, and, since 2026-10-11, `ChatView` and
`EmptyConversationView`). It is one of only two targets allowed
`unsafeFlags` (the Info.plist embedding for TCC prompts) and the only
non-`Natter*`-named target required to be Swift 6 regardless (the naming
glob catches it anyway).

## Events it emits

None into the flight recorder; it is the top of the app-layer stack, holding
the composed `VoiceSession` and reading its recorder, not writing to it
itself. One line goes to the unified log instead: a Stop not confirmed within
the coordinator's deadline (`Logger` subsystem `local.natter.app`, category
`lifecycle`), because the wedged engine is the one holding the recorder
(ADR 0015).

*Added 2026-10-03 (natter#206 phase B):* canvas panel events go to the
unified log at debug level (`local.natter.app`, category `canvas`), as the
panel id and `CanvasPanelEvent.traceName` only. Not the flight recorder:
NatterApp cannot import NatterTrace, and `VoiceSession.noteExternal` would
add `.raw` lines, which CONVENTIONS §5 says may only go down. A typed canvas
`EventKind` is left for a later issue.

## Tests that cover it

`Tests/NatterCompositionTests`: `AppModelApprovalRecordingTests` (the
`AppModel` half of approval recording — this is the one test target allowed
to depend on an executable, `modules.json`'s `testExtra`),
`AppModelStopPhaseTests` (natter#43: `stop()` publishes `.stopping` before
it returns, and the confirmed stop clears it),
`AppModelStoreLocationTests` (a model reads from and writes to only the
stores it was given), `AppPreferencesAudioTests`, `LegacyRecordMeaningTests`,
since 2026-10-11 `AppPreferencesRecallTests` (all three in `AppSnapshotTests.swift`, which has no suite of that name), and
`ChatModelPersistsTests` (natter#22: a per-chat model pick round-trips
through `ChatStore` and `ConversationConfigRecord.makeConfig` to the
harness launch, and a relaunched `AppModel` shows the pinned model; the
launch from `AppModel` itself is not captured, since it builds its engine
with the live backends).

The Changes window has no test here: it is view code in an executable. The
diff walk and row identity under it are tested in `Tests/DiffViewKitTests`. The
window itself was checked on 2026-09-27 by rendering `ChangesView`, copied
verbatim with a stand-in view model, in a scratchpad harness (`NSHostingView`
plus `cacheDisplay`, light and dark). The app itself was not launched.
`GitWorkspaceTests` (2026-09-28, in `Tests/NatterCompositionTests`) runs
`GitWorkspace` against a real repository in a temp folder:
- a file rewritten outside any edit tool shows as modified;
- an untracked file shows as new;
- a clean tree and a non-repository are told apart;
- the auto-open counter ignores the first reading and counts a later change.

The same day, Hevi ran the first build and it showed the empty window.

`AppModel.init` takes all three of its stores (`permissions`, `store`,
`preferencesStore`) as optional parameters; the app passes none and gets the
Application Support files. Every test that builds an `AppModel` does so
through `TempAppSupport.makeModel`/`withModel`, which puts all three in a temp
folder. One left unset would read the developer's real file, and for the chat
list write it back one debounce later (verified in `AppModel.swift` and by the
tests above, 2026-09-24).

*Added 2026-10-03 (natter#206 phase B):* `AppModelCanvasTests` over
`StubCanvasHost` (see NatterComposition's README for the list), including
the `.security` `errorStatusOnlyChangesTheFixedState`. `TempAppSupport` now
builds every test `AppModel` over stub canvas panels. The Display window's
view code is untested here and was not rendered or launched for this change.

*Added 2026-10-03 (natter#214):* `AppModelDiffCanvasTests` over
`StubCanvasHost`: `show_diff` and `present` steps reach the Workspace
panel's `step` in order; a step before the tab appears is delivered when it
does; a git diff in a scratch repository reaches `render`; edits arrive
newest first; recovery re-renders and re-steps, and quit closes; and the
`.security` `errorStatusOnlyChangesTheFixedState` for the diff panels' own
consumer. `DiffTemplateDataTests` covers the layout, the statuses and the
omission rule. `TempAppSupport` gives every test `AppModel` stub diff panels
too. The template itself was rendered on 2026-10-03 in an offscreen window
from a scratch test (light and dark, a step highlighted) and looked as
intended; the app itself has not been launched with it.

*Added 2026-10-03 (natter#205):* `AppModelShowFileTests` and
`WorkspaceFileReadTests` (`.security`), in NatterComposition's README's
list. The `code` template was exercised only through `CodeTemplateTests`
(an offscreen web view under `swift test`). The app was not launched with
it, and the Display window was not looked at.

*Added 2026-10-03 (natter#215):* `AppModelPresentStepTests`, in NatterComposition's
README's list: a `present` step's focus for a graph, chart or timeline panel
reaches that panel's `step` unchanged and no other panel's. The app was not
launched with it, and a spoken `present` step was not seen lighting a node in
the Display window.

*Added 2026-10-04 (natter#228):* `CanvasPanelArchiveTests.swift`, also over
`StubCanvasHost` — `CanvasPanelArchiveTests` (close, archive, unarchive, the
cap with archived panels, a `show` to an archived panel, an archived elided
panel, `closeAll`), `CanvasPanelArchiveWhileLoadingTests` (a panel archived
before or while its `show`'s data arrives keeps that data and renders it once
when unarchived; archiving it again before that render makes no web view),
`CanvasPanelListOrderTests` (the list's order and
`shownAt`), `AppModelCanvasArchiveSelectionTests` (the selection rules with
the archive in the picture, over a real `AppModel`) and
`CanvasThemeTokenTests` (the tokens `CanvasTheme` sends are the ones
`DisplayKit/theme.js` and `theme.css` declare). The new sidebar, rows and
strip are view code and are untested, as the segmented control was; nothing
was rendered or launched. The tests ran and passed on macOS on 2026-10-04
(`scripts/swift-test-checked.sh`), and each was mutation-checked the same
day; natter#228's PR body (#229) has the table.

*Added 2026-10-03 (natter#223):* `WorkspacePrivateFoldersTests` (`.security`, 21
tests, against a real repository in a temp folder, asserting on everything the
tab would show and not only on paths): tracked, staged and deleted files, a
folder deleted outright, untracked files and the refresh fingerprint, links in
and out of the workspace, the read limit, a prefix sibling, a workspace inside
a private folder, both rename directions, a glob-character and an accented
folder (with the files a glob would wrongly hide), a `~` against a given home
(and a link into it), a private path that is one file, a private folder that is
itself a repository, a subfolder workspace, no HEAD (each half of the fallback
has an entry only its own pathspec keeps out), case drift (only on a
case-insensitive volume), an agreement test (the tab shows exactly the changed
paths `DenyList` does not cover), `shown` on hand-built entries,
`WorkspaceChanges` re-reading on a folders-only change, and `AppModel` binding
and rebinding the folders with the page's own payload checked.
`GitWorkspaceTests` pass `privateFolders: []`. The Display window itself was not
looked at.

*Added 2026-10-09 (natter#188):* the `Reply*` suites and `AssistantReplyViewTests`
in `Tests/NatterCompositionTests` (NatterComposition's README has the list): 68
tests, `ReplyLinkSchemeTests` and `ReplyLinkHostNoteTests` among them, which
guard link honesty and are deliberately not `.security`. They ran and passed on
macOS on 2026-10-09 and again on 2026-10-10 (`scripts/swift-test-checked.sh`,
19 of 19 test targets), and each was mutation-checked again overnight,
2026-10-09 into 2026-10-10: 63 one-line breakages of the
reading, the link rules, the underscore swap, the cache and the view's equality,
each failing at least one test (the list is in NatterComposition's README). The
bubble, the code box and the note's look are view code and untested; they were
rendered offscreen in a scratch harness, light and dark. The app was not
launched, a link was not clicked and a selection was not made.

*Added 2026-10-09 (ADR 0021, part B):* `ReplySayTests.swift` and
`ReplySayAgreementTests.swift` in `Tests/NatterCompositionTests`
(NatterComposition's README has the list): 39 tests in 7 suites, a parameterised
test counting once (the agreement tests are two tests of 52 cases); 42 tests in 8
suites since later the same day, when `ReplySayLinkTests` was added and the
agreement corpus moved to part A's final commit (two tests of 71 cases). They ran and
passed on macOS on 2026-10-10 (`scripts/swift-test-checked.sh`, 19 of 19 test targets, 1,298 tests, on the branch rebased onto bd718b4; 1,304 over df1fd89 with the later change), and each was mutation-checked the
same night: 38 one-line breakages of the strip, its line and fence rules, the
ranges it reports and the places the bubble's reading calls it, each failing at
least one test (the list is in NatterComposition's README). One earlier test
changed: `ReplyStreamingTests.anyText` asserted that any reply with a non-blank
character shows something, which is no longer true of a reply that is only a `<`
at its end (held back as the start of a tag). It now reads off the reply itself,
not off the strip, whether there is something to show (the reply without a final
`<`), and runs seven replies of that kind before its 2,000 random ones. The
empty-bubble row and the view are untested.

*Added 2026-10-09 (natter#242):* `TranscriptCopyTests` in
`Tests/NatterCompositionTests` (NatterComposition's README has the list) pins
`TranscriptCopy`: a message's copy, the conversation's Markdown and the Copy
Conversation enablement. The copy control, the context-menu item and the Edit
menu item are view code and untested. *Added 2026-10-11 (natter#242 with ADR 0021
part B):* `TranscriptCopySayTests` pins that a reply's copy and Copy Conversation
leave its `<say>…</say>` sections out, that a reply that was only spoken copies
nothing, and that a user's `<say>` is copied as typed. Mutation-checked the same
day: copying a reply's raw `ChatTurn.text` again fails three of its four tests,
and leaving out only a reply whose shown text is empty, not blank, fails the
spoken-only one.

*Added 2026-10-09 (natter#147):* `MessageDraftTests.swift` —
`MessageDraftReturnKeyTests` (bare Return sends; Shift-, Option- and
Control-Return insert a newline; Command-Return, keypad Enter and Caps Lock
send; marked text passes to the system) and `MessageDraftOutgoingTextTests`
(U+2028/U+2029 and carriage returns become `\n`; outer whitespace is trimmed and
inner newlines are kept; a newline-only draft sends nothing). Each test was
mutation-checked on 2026-10-09; the commit message lists the mutations. The
field itself is view code and has no test here.

*Added 2026-10-09 (natter#240):* `MessageDraftTests.swift` —
`MessageDraftHistoryTests` (Up in an empty field recalls the newest message;
Up again goes one older, and at the oldest does nothing but keeps the key; Down
while browsing goes one newer, and past the newest clears the field; Down while
not browsing, an edited recall, a non-empty unrelated field, a chat with no
messages, a newline-only field, a stale position and marked text all pass
through; Shift, Option, Command or Control pass through, while keypad and Caps
Lock flags still recall; Up walks past an empty message; only the chat's own
user messages are recalled). Each test was mutation-checked on 2026-10-09, one
rule broken per test; the commit message lists the mutations. The field itself
is view code and has no test here.

*Added 2026-10-11 (the recall setting):* five more `MessageDraftHistoryTests`
(with spoken messages left out, Up skips a spoken message, Down steps over it
and clears past the newest, and a chat of only spoken messages passes Up
through; with them included, Up and Down reach a spoken message; a message
with no recorded origin counts as typed), and `AppPreferencesRecallTests` in
`AppSnapshotTests.swift` (a file without the key decodes as included; off
survives a `PreferencesStore` save and load; an unreadable value costs only
that field). Each was mutation-checked; the commit message of 0e969a9 lists
the mutations. The toggle and the `ControlsBar` call site are view code and
have no test here.

*Added 2026-10-09 (natter#247):* `EmptyTranscriptViewTests` (in `Tests/NatterCompositionTests`; the functions are pure, so no `AppModel` is built), four suites over the placeholder's sentences and its visibility rule. `EmptyTranscriptHowToTalkTests` is one parameterized test with six cases: each mic mode, with and without a running session, gives its own sentence, and "Press Start" appears only where the session is not running. `EmptyTranscriptSummaryTests` pins the model, folder and mic mode in that order, and a missing or empty model or folder left out with no stray separator. `EmptyTranscriptFolderNameTests` pins the folder as the last path component, and no folder, or an empty path, as nothing rather than the current directory. `EmptyTranscriptIsShownTests` pins the show/hide rule: shown only while the transcript is empty and no partial text is showing. Each test was mutation-checked: the first set is in the commit message of 4feec59, and the visibility and folder-sharing checks are in the commit message of the review-fix commit on top of ee9d008. No test reaches `workspaceName`. The overlay wiring in `ChatView` (the plain `if`, the hit-testing, the placement) has no test and was checked by reading, and the look was not seen live.

*Added 2026-10-10 (natter#246, #187):* `ControlsRowArrangementTests` (the
one-row-or-two rule, pure) and `ChatViewWidthTests` (the chat reports no more
than the width it is offered, at the 660 pt the window floor leaves it and at
the 560 its column declares, in six states; the floor leaves at least 560; and
a control that the probe does see overflow), both in
`Tests/NatterCompositionTests`, both over `TempAppSupport`. Mutation-checked the
same day: `<=` to `<`, a gap dropped, the folder's or the pickers' width
ignored, the outcomes swapped, no width meaning one row each fail the first
suite; the old controls row put back, the rule forced to one row and the icon-only
pickers removed each fail all twelve scenario cases of the second ("needs 1194 to
1398 pt of 660", "1328 to 1756", "901"); a probe that always reports zero fails
the control; a floor lowered to 780 (540 left) and a declared minimum lowered to
300 (the chat needs 338 to 345) each fail the second suite. The arrangement's
look is view code, checked only by renders
(`NSHostingController` plus `CGWindowListCreateImage`, light and dark, at 1700,
1200, 1000 and 900 pt, before and after) in a scratch harness. A truncated
label such as "Hold to T…" is invisible to the width test.

*Added 2026-10-09 (natter#244):* `TranscriptSearchMatchingTests`,
`TranscriptSearchNavigationTests`, `TranscriptSearchFoldingTests`,
`TranscriptFindTests` and `FindCommandsTargetTests` in
`Tests/NatterCompositionTests` (NatterComposition's README has the list): 47
tests, none `.security`. They ran and passed on macOS on 2026-10-10
(`scripts/swift-test-checked.sh`, 19 of 19 test targets), and each was
mutation-checked the same day: 40 one-line breakages, 39 of which fail at least
one test and one of which is equivalent (the list is in NatterComposition's
README). The bar, the outline, the Edit items and the Space guard are view code
and untested. They were exercised in scratch harnesses; the app was not
launched, and "Not observed" in the note above says what needs a person.

*Added 2026-10-10 (ADR 0022):* `StatusKindMappingTests` (in `Tests/NatterCompositionTests`,
5 tests): a failed turn is shown as failed with or without an approval waiting; a waiting
approval overrides every status that has not failed, `.installing` included; and with
no approval each status maps to its own look, `.starting`, `.installing` and `.thinking`
sharing `.busy` (since iteration 2, 2026-10-10, `.thinking` has a look of its own and
`.starting` and `.installing` share `.busy`). What each look is has its tests in `NatterStyleTests`. `StatusLabelTests` (5
tests, same target) pins that the label follows the kind, not the count of waiting approvals,
and the wording of every status.

*Added 2026-10-11 (natter#135):* `ReplyReadAlongTests` in `Tests/NatterCompositionTests` (over
`ReplySourceMap` and `ReplyRendering`; NatterComposition's README has the list) and, through the
real pipeline, `VoiceSessionReadAlongTests`. The existing `Reply*` suites ran unchanged, which is
what shows the marks are off everything drawn. `TranscriptView.assistantRow`'s choice of row and
the tint's look are view code and untested; the bubble was rendered offscreen only.

## Open hazards

*Added 2026-10-11 (natter#135):* the read-along highlight does not scroll, by decision, so when
the voice is behind a long reply the lit sentence can be above the viewport (4% of samples in a
380-point window in the offscreen probe above; never in a 560-point one). The map finds positions
again rather than keeping them, so a decoded character the reply holds as an entity, or a run
that also occurs in the markup just before it, can be placed a few characters off; within one
sentence that lights the same text, and the generated test found no case where it crossed one.

*Added 2026-10-03 (natter#206 phase B):* carded,
`INV-CANVAS-status-never-speaks-or-approves` (`CanvasPanels.receive`).
Not carded, and worth knowing: `Projection.displayRequest` is latest-only, so
two `show`s that land in one coalesced frame, or a client catching up from
the replay ring, reconstruct only the last panel. In-process today each
socket call is one event and one frame, so it does not bite; a remote client
(natter#36) would need the display requests as a log.

*Added 2026-10-03 (natter#214):* the diff panels' event consumer
(`DiffCanvasPanel.receive`) is a second consumer under the same card; its
own `.security` test is in `AppModelDiffCanvasTests`. The diff panels'
heartbeat runs from the first time their tab appears until quit, hidden or
not. A git diff larger than the template's limit loses its largest files'
lines, not the panel.

Also not carded: a panel's heartbeat keeps running while its tab is hidden
or the window is closed. If the OS suspends a hidden WebContent process and a
heartbeat goes unanswered, natter kills, reloads and re-renders it. That is
harmless but wasted work, and it is unmeasured (2026-10-03); the 5 s / 2 s
timing is itself still a guess. *natter#228 (2026-10-04)* gives the user a way
out of it — archiving a panel closes its web view, so there is no heartbeat
left to run — but it does not change the default, and the waste is still
unmeasured.

*Added 2026-10-04 (natter#228):* the list, the rows, the archive placeholder
and the window-chrome change compile and their store is tested, but none of
them has been looked at on screen yet. That covers how the list reads in light
and dark, and whether the chrome change removed the empty band and the square
control. Claims in the natter#228 notes above about how the window looks are
read against the source, not observed. *Resolved 2026-10-05:* Hevi checked the
Display window in the installed app, light and dark, and confirmed it looks
right ("Checked. looks good"): the panel list reads well, and the empty band
and the square control are gone.

*Added 2026-10-10 (natter#246, #187):* none of the controls row's new behaviour
has been seen in the running app.
- **A mouse hold-to-talk press can move the pickers.** The Talk label is 19 pt
  narrower while the mic is open (118 pt idle, 99 pressed), so in the 19 pt band
  above each threshold, the one-row one included, pressing it flips the
  arrangement under the pointer; Stop turning into "Stopping…" (36 pt wider) does
  the same. The press itself is not lost: the buttons are the same views in
  either arrangement, so the `DragGesture` still reaches `onEnded` (argued from
  how `Layout` places subviews, not synthesized). Not fixed: reserving the idle
  width in `talkLabel` would, but touches the view that carries the gesture, and
  this could not be tested here.
- **The sidebar has no maximum.** Dragged wider than the window minus about
  340 pt it pushed the chat past the window's edge (800 pt in the scratch scene
  at a 900 pt window). *Resolved 2026-10-10:* the detail column now declares
  `WindowLayout.chatMinWidth` (see the window-floor notes above); in a 900 pt
  window the divider stops at 340 pt. Not yet seen in the app: a sidebar width
  saved by an earlier launch, restored into a smaller window, is expected to be
  shrunk the same way (the scratch scene did so for a live resize, not for a
  restore).
- **Not checked live:** natter#187 itself (the sidebar opening at an ordinary
  window width), resizing across each threshold while a reply streams, a mouse
  hold-to-talk near a threshold, toggling the sidebar at 900 pt, and dragging
  the sidebar to its widest (expected: it stops at 340 pt in a 900 pt window)
  or launching with a wide sidebar saved by an earlier run. The
  layout-loop probe (`scripts/verify-layout-loop.sh`) mirrors the transcript's
  siblings in `ChatView`'s `VStack`, not the controls row, so it does not cover
  this change; the layout reads and writes no state.

None carded yet against this module specifically before natter#206; several ledger rows
tagged `(app)` in `docs/invariants/INDEX.md`'s "to be carded" table
(N1, N3, R2, R3, R4, R6, R7, G6/H10, G7) name behaviour that lives here and
has not been carded.

*Added 2026-10-10 (ADR 0022):* `QuickConfigBar.swift:23` names `ear.slash` for the
barge-in picker when barge-in is off. It is not an SF Symbol on macOS 27.0.1 (absent
from the OS's own symbol list, `NSImage(systemSymbolName:)` returns nil), and a `Label`
given it renders its title with an empty icon slot, as it does for a deliberately bogus
name (scratch render, 2026-10-10). Not fixed here: that file belongs to the controls-row
work. Decided 2026-10-10 (ADR 0022, Decided 4): `ear` with a slash overlay, registered as `Concept.bargeInOff` and not drawn by any view yet; the fix in this file and the overlay drawing in `NatterStyle`'s adapter are iteration 2.
*Resolved 2026-10-10 (iteration 2):* the label is `Label("Barge-in", concept:)` and
`bargeInOff` is drawn by `ConceptIcon` as `ear` with a slash through it. Drawn offscreen
with no window shown (the real picker code before and after, light and dark): barge-in on is
byte-identical, barge-in off goes from an empty icon slot to the slashed ear. Not looked at
in the running app.

*Added 2026-10-11 (ADR 0022, iteration 2b):* none of the settings sheet's or the sidebar's new look has been
looked at on a window. What cannot be read from source or drawn offscreen, for a person to look at: the glass of
Cancel, Apply, Clear, Choose... and Remove (light and dark, and how the two beside the workspace path merge);
the sheet's real size (`minHeight: 480, idealHeight: 600`); that Delete in the sidebar's menu still looks
destructive (its role is not readable from the `NSMenu` on macOS 27.0.1) and how one filled glyph (`trash.fill`)
beside two outlines reads; the sidebar's row without an icon beside the system's selection pill; the "New chat"
tooltip. Two literals stay by design: New Chat's `square.and.pencil` (`ConversationSidebarView`), and
`pencil` and `sparkles` in `ChatTitleHeader.swift`. The sheet's `Reset to defaults` is still a borderless caption
button, the one button of the sheet the brief did not name. *Update 2026-10-11: the first of those two literals
is gone; the sidebar's New Chat draws `newChat` now (the F4 and F11 note below). The `ChatTitleHeader.swift` pair
stays.*

*As implemented 2026-10-11 (the UI audit's F4 and F11):* two visible changes, each drawn through `NatterStyle`'s registry as a command (`Concept.display`, `Concept.newChat`), and a third that moves a literal onto it. They were written over
868abd4 and restacked onto iteration 2b (4c8d842).
- `ChatView.swift`'s Display toolbar item: `plusminus` becomes `rectangle.on.rectangle.angled.fill`. The file gained `import NatterStyle`, which is why the change is two lines and not one; the label is `Label("Display", concept: .display)`.
- `EmptyConversationView.swift`: a New Chat button under the description, in `ContentUnavailableView`'s label/description/actions form (its `systemImage:` initialiser takes no `actions:`, and builds the title and description with the same `Label` and `Text`; checked in the macOS 27.0 SDK's SwiftUI interface, 2026-10-11), styled `.glassProminent` and drawn `square.and.pencil`, an outline because that glyph has no filled form. The view reads `AppModel` from the environment, which `NatterApp.swift` already injects on the detail column, so that file is unchanged. The button calls `AppModel.newConversation()`, the same call as the sidebar's New Chat button.
- `ConversationSidebarView.swift`'s New Chat button: `Label("New Chat", systemImage: "square.and.pencil")` becomes `Label("New Chat", concept: .newChat)`, one line, since the file has imported `NatterStyle` since iteration 2b. The glyph is the same, and `.glassProminent` and `.help("New chat")` are as they were. It was a literal until now on purpose (the iteration 2b note above).

Not looked at: nothing was rendered or shown on screen. The probes a person still needs to run are in the PR body.

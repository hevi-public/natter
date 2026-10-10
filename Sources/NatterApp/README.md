# NatterApp

> Verified against source: 2026-09-26, commit ac67319, by Claude (PR #180 over natter#43: every test that builds an `AppModel`, `AppModelStopPhaseTests` included, goes through `TempAppSupport`; natter#22's `ChatModelPersistsTests` added over e4bdad0, 2026-09-26); dependency section re-verified 2026-09-26 against eca8356 by Claude (direct-imports follow-up to natter#160); Changes window (ADR 0017) added 2026-09-27 over b009cdf by Claude; display-channel note added 2026-09-28 over bac1aae by Claude (natter#202 phase B, ADR 0018); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); natter#206 phase B notes added and restamped 2026-10-03 over e77d0c2 by Claude (the Display window and its canvas tabs); natter#214 notes added and restamped 2026-10-03 over 3a7f0e3 by Claude (both diff tabs render through the canvas `diff` template); natter#205 notes added and restamped 2026-10-03 over 81ae0e1 by Claude (`show_file`, `WorkspaceFile`, panel steps); natter#215 note added and restamped 2026-10-03 over 21ca1c0 by Claude (`AppModelPresentStepTests`); natter#228 notes added and restamped 2026-10-04 over db48282 by Claude, after a rebase onto `claude/canvas-d3-215`, a build and a full `scripts/swift-test-checked.sh` run on macOS (the panel list, close and archive, and archiving while a `show` is loading); how the window looks was not observed; natter#223 notes added and restamped 2026-10-03 over 864e000 by Claude (the Workspace tab reads under the private folders); restamped 2026-10-05 over e2e5fa1 by Claude (natter#232: the Display window's look confirmed by Hevi, dated in place); restamped 2026-10-10 over 72a1d02 by Claude (natter#246, #187: the controls row's arrangement, the window floor's width budget and the chat column's declared minimum, measured and rendered in scratch harnesses and held by two new suites; not seen in the running app)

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

## Public surface

Not a library — nothing here is `public`. The internally-significant types:
`AppModel`, `ChatStore` extension (mapping a persisted record onto
`ChatConfig`, using `ModelCatalog` and `TTSEngine`), `AppPreferences`,
`ModelCatalog`, `EventLoopWaker`, `KeyMonitor`, plus the view hierarchy
(`ChatView`, `TranscriptView` — composing `TranscriptViewKit`'s shared
modifier stack since PR 7.3 — `ApprovalCardView`, `ConversationSidebarView`,
`SettingsSheet`, `ControlsBar`, `QuickConfigBar`, `StatusCapsule`,
`StemControl`, `ChatTitleHeader`, `EmptyConversationView`).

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

## What it must never depend on

`NatterComposition`, `NatterProtocol`, `NatterClient`, `NatterApprovals`,
`NatterAgent`, `NatterSpeech`, `NatterPersistence`, `TranscriptViewKit`,
since 2026-09-27 `DiffViewKit` (the Changes window, ADR 0017), and
since 2026-09-24 `NatterSupport` (`architecture/modules.json`), which
`AppPreferences.swift` and `ChatStore.swift` always imported but reached only
transitively until every import had to be a direct edge, and since
2026-10-03 `NatterCanvas` (the Display window's canvas tabs, ADR 0019; it
needs no WebKit import of its own, since a panel is hosted as an `NSView`). It is one of only two targets allowed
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
stores it was given), `AppPreferencesAudioTests`, `LegacyRecordMeaningTests`
(both in `AppSnapshotTests.swift`, which has no suite of that name), and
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

## Open hazards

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

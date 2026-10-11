# NatterApp

> Verified against source: 2026-09-26, commit ac67319, by Claude (PR #180 over natter#43: every test that builds an `AppModel`, `AppModelStopPhaseTests` included, goes through `TempAppSupport`; natter#22's `ChatModelPersistsTests` added over e4bdad0, 2026-09-26); dependency section re-verified 2026-09-26 against eca8356 by Claude (direct-imports follow-up to natter#160); Changes window (ADR 0017) added 2026-09-27 over b009cdf by Claude; display-channel note added 2026-09-28 over bac1aae by Claude (natter#202 phase B, ADR 0018); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); natter#206 phase B notes added and restamped 2026-10-03 over e77d0c2 by Claude (the Display window and its canvas tabs); natter#214 notes added and restamped 2026-10-03 over 3a7f0e3 by Claude (both diff tabs render through the canvas `diff` template); natter#205 notes added and restamped 2026-10-03 over 81ae0e1 by Claude (`show_file`, `WorkspaceFile`, panel steps); natter#215 note added and restamped 2026-10-03 over 21ca1c0 by Claude (`AppModelPresentStepTests`); natter#228 notes added and restamped 2026-10-04 over db48282 by Claude, after a rebase onto `claude/canvas-d3-215`, a build and a full `scripts/swift-test-checked.sh` run on macOS (the panel list, close and archive, and archiving while a `show` is loading); how the window looks was not observed; natter#223 notes added and restamped 2026-10-03 over 864e000 by Claude (the Workspace tab reads under the private folders); restamped 2026-10-05 over e2e5fa1 by Claude (natter#232: the Display window's look confirmed by Hevi, dated in place); ADR 0022 notes added and restamped 2026-10-10 over 32babd0 by Claude (`StatusCapsule` and `ApprovalCardView` take their look from `NatterStyle`; `swift build`, the new tests and the architecture check ran on macOS 27.0.1, and the two views were rendered before and after in a scratch harness, on a2489b7; 0d8240f adds one `.id` and was not re-rendered, its effect on view identity was checked by a scratch probe; the app itself was not launched); ADR 0022 iteration 2 notes added and restamped 2026-10-10 over 218b52e by Claude (`ApprovalCardView`, `StatusCapsule` and `QuickConfigBar`: `swift build`, a full `scripts/swift-test-checked.sh` (20 of 20 targets) and `scripts/check-architecture.py` ran on macOS 27.0.1 / Swift 6.4; the view identity of the capsule and the card was checked by a scratch probe on the real view code with no window shown, and the barge-in picker was drawn offscreen before and after; glass cannot be drawn offscreen, so no tint was seen, and the app itself was not launched); ADR 0022 iteration 2b notes added and restamped 2026-10-11 over ae2d365 by Claude (`SettingsSheet` and `ConversationSidebarView`: a clean `swift build` whose warnings are those of a clean build of 868abd4, a full `scripts/swift-test-checked.sh` (20 of 20 targets), `scripts/check-architecture.py`, `scripts/check-invariant-refs.sh` and `scripts/gen-views.sh --check` ran on macOS 27.0.1 / Swift 6.4; the real sheet and the real sidebar row were drawn offscreen before and after, and the real context-menu block was read as the `NSMenu` SwiftUI builds from it, with no window ever shown; glass cannot be drawn offscreen, so none of the new glass was seen, and the app itself was not launched); ADR 0022's F4 and F11 notes added and restamped 2026-10-11 over 005d644 by Claude, restacked onto iteration 2b at 4c8d842 (`ChatView`'s Display toolbar item is `Label("Display", concept: .display)`; `EmptyConversationView` has a New Chat button, `Label("New Chat", concept: .newChat)`, that calls `AppModel.newConversation()`; `ConversationSidebarView`'s New Chat button draws `newChat` too; a fresh `swift build` and `scripts/swift-test-checked.sh` (20 of 20 targets) ran on macOS 27.0.1 / Swift 6.4; nothing was rendered and the app itself was not launched)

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

*Added 2026-10-10 (ADR 0022):* `StatusKindMappingTests` (in `Tests/NatterCompositionTests`,
5 tests): a failed turn is shown as failed with or without an approval waiting; a waiting
approval overrides every status that has not failed, `.installing` included; and with
no approval each status maps to its own look, `.starting`, `.installing` and `.thinking`
sharing `.busy` (since iteration 2, 2026-10-10, `.thinking` has a look of its own and
`.starting` and `.installing` share `.busy`). What each look is has its tests in `NatterStyleTests`. `StatusLabelTests` (5
tests, same target) pins that the label follows the kind, not the count of waiting approvals,
and the wording of every status.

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

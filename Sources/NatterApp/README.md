# NatterApp

> Verified against source: 2026-09-26, commit ac67319, by Claude (PR #180 over natter#43: every test that builds an `AppModel`, `AppModelStopPhaseTests` included, goes through `TempAppSupport`; natter#22's `ChatModelPersistsTests` added over e4bdad0, 2026-09-26); dependency section re-verified 2026-09-26 against eca8356 by Claude (direct-imports follow-up to natter#160); Changes window (ADR 0017) added 2026-09-27 over b009cdf by Claude; display-channel note added 2026-09-28 over bac1aae by Claude (natter#202 phase B, ADR 0018); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); natter#206 phase B notes added and restamped 2026-10-03 over e77d0c2 by Claude (the Display window and its canvas tabs); natter#214 notes added and restamped 2026-10-03 over 3a7f0e3 by Claude (both diff tabs render through the canvas `diff` template); natter#205 notes added and restamped 2026-10-03 over 81ae0e1 by Claude (`show_file`, `WorkspaceFile`, panel steps); natter#215 note added and restamped 2026-10-03 over 21ca1c0 by Claude (`AppModelPresentStepTests`); natter#228 notes added and restamped 2026-10-04 over db48282 by Claude, after a rebase onto `claude/canvas-d3-215`, a build and a full `scripts/swift-test-checked.sh` run on macOS (the panel list, close and archive, and archiving while a `show` is loading); how the window looks was not observed; natter#223 notes added and restamped 2026-10-03 over 864e000 by Claude (the Workspace tab reads under the private folders); restamped 2026-10-05 over e2e5fa1 by Claude (natter#232: the Display window's look confirmed by Hevi, dated in place); natter#188 notes added and restamped 2026-10-09 over 72a1d02 by Claude (assistant replies are read as Markdown, with honest links; rendered offscreen in a scratch harness, light and dark, but the app was not launched and a link was not clicked); natter#188 link rules revised and restamped 2026-10-10 over 3c22fa6 by Claude (a mail address in visible ASCII, a web host with a percent-escape not linked; probed and rendered in scratch harnesses, the app not launched); natter#244 notes added and restamped 2026-10-10 over bd718b4 by Claude (⌘F searches the open conversation; the bar, the keys and the Edit items were driven with synthetic key events in scratch harnesses, the app was not launched and nothing was typed on a real keyboard)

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
`StemControl`, `ChatTitleHeader`, `EmptyConversationView`). Since natter#188 an
assistant's bubble is an `AssistantReplyView`, over the pure `ReplyMarkdown`,
`ReplyBlock`, `ReplySegment`, `ReplyInline`, `ReplyLink`, `ReplyUnderscores`
and `ReplyMarkdownCache`. Since natter#244 a chat has a find bar:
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
- **What a reply is in practice.** `ClaudeCLIHarness` tells the agent to answer
  in one to three sentences of plain text, "No markdown, no lists, no code
  blocks", so most replies are plain text with at most a bare URL in them, and
  the block rendering is for the replies that do not obey. An underscore is never
  emphasis, so `__init__`, `snake_case` and `_private` stay as typed (next
  bullet). Other plain text that holds Markdown punctuation reads differently
  (verified 2026-10-09): `a*b*c` has an italic `b`, a backslash before other
  punctuation is dropped (`\*` reads `*`), and a line that starts with `#`, `-`,
  `1.` or `>` is a heading, a bullet, a number or a quote.
- **Underscores are text.** The agent is told to write plain text, and `__init__`,
  `snake_case` and `_private` turn up in plain replies, which Markdown reads as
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
  `ReplyMarkdownCache` keeps the result by the text (64 entries and 4 MB of text,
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
  - *Raw, not rendered:* the markers of emphasis, strikethrough and code spans,
    a heading's `#`s, list markers, the language after an opening fence and the
    fence lines, a table's pipes and delimiter row, backslash escapes, a link's
    brackets and destination, blank lines beyond one, the whitespace around a
    block. Entities and escapes are decoded, so a run can be shorter than its
    source. (A reply with a link reference definition is shown as written.)
  - *Rendered, not raw:* bullets and the em space per level of nesting, the
    number a list gives an item, ` | ` between a table's cells, ` (host)` after a
    link, and `\n` or `\n\n` between blocks. (A quote's `> ` is in both.)
  - *Positions.* None are kept. Foundation can attach one to every run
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

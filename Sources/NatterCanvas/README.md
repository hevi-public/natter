# NatterCanvas

> Verified against source: 2026-10-03, over 06f522c, by Claude (natter#206 phase A, ADR 0019 items 2, 4, 7 and 9; mutation-checked the same day); phase B notes added and restamped 2026-10-03 over a295276 by Claude (the `markdown` template, theming, `CanvasPanelPhase`, `JSONValue` moved to NatterProtocol); natter#214 notes added and restamped 2026-10-03 over 3a7f0e3 by Claude (the `diff` template, its JavaScriptCore tests, the large-diff measurement); natter#205 notes added and restamped 2026-10-03 over 81ae0e1 by Claude (the `code` template); natter#215 notes added and restamped 2026-10-03 over 21ca1c0 by Claude (the `graph`, `chart` and `timeline` templates, the shared kit files, the series colours; their `present` steps); restamped 2026-10-03 over 25d4379 by Claude (the DOM paste switch and the silent test-process exit, natter#222); natter#228 page-styling notes added and restamped 2026-10-05 over 2b3b484 by Claude (derived surfaces and the type scale, the chart and timeline at their own width, the chart's hover readout and end labels, graph cards; three statements this made untrue corrected in place, dated); natter#220 escape-corpus notes added and restamped 2026-10-09 over a046dff by Claude (one section, "The escape corpus (natter#220)", for `CanvasEscapeCorpusTests` with its WebTransport probe, `CanvasWebTransportEscapeTests`, `CanvasWebRTCEscapeTests`, `CanvasClipboardHangTests`, `CanvasLockdownSpikeTests` and `natter canvas-check media`, with `CanvasNetworkLayers` and `CanvasWebRTCVariant`; three open hazards; three statements made untrue by ADR 0019's 2026-10-09 amendment corrected in place, dated; the new suites mutation-checked the same day; this folds the earlier same-day stamps and notes of the agents who built them, over 456b132, a4dfb22 and the corpus branch); OneShot cancellation and the monitor's stop notes added 2026-10-09 over eededfa by Claude (natter#274: the natter#220 time-limit hang, reproduced and fixed; mutation-checked the same day), merged with the escape-corpus notes 2026-10-23 by Claude (the corpus's open heartbeat-hang hazard marked fixed in place, dated)

## Purpose

The page-facing half of the display canvas (ADR 0019 item 7): everything
that puts agent-supplied data into a `WKWebView` and keeps that web view
contained. natter keeps the data and the control; a page renders what it is
handed and reports status, nothing more (ADR 0019 item 1).

- `CanvasPanel` — one panel, one `WKWebView`, built by `CanvasConfiguration`
  with every layer of ADR 0019 item 2: a non-persistent data store, the
  content rule list, the `natter-canvas:` scheme handler, popups and AirPlay
  off, and the guarded private switches. No `WKProcessPool` per panel: the
  macOS 27 SDK says extra pools have no effect (spike, 2026-09-29).
  `load(document:)`/`load(template:)` arm exactly one navigation;
  `evaluate(_:arguments:)` takes a `StaticString` body and `JSONValue`
  (NatterProtocol's, since phase B) arguments, so script is never assembled from data; `render`/`step` are the
  template contract on top of it, with the template's size cap.
- `CanvasSchemeHandler` — serves `natter-canvas://app/kit/<path>` from the
  kit and `natter-canvas://app/panel/<name>` from in-memory documents, and
  404s everything else. Every response, 404s included, carries
  `CanvasPolicy.contentSecurityPolicy`. `KitPathResolver` decodes each path
  component on its own, refuses empty, `.`, `..`, `/`, `\` and NUL, and
  requires the symlink-resolved file to stay under the resolved root.
- `CanvasContentRules` — `CanvasPolicy.contentRuleListJSON` compiled once per
  process, in a store under the temporary directory (not
  `WKContentRuleListStore.default()`, which would write into the Library on
  every test run).
- `CanvasStatusBridge` / `CanvasStatusReceiver` — the page → natter channel.
  A template dispatches `natter-canvas-status` with a JSON-string `detail`; a
  relay user script in the named `natter` world (the only code that can see
  the handler) caps, parses and checks it and posts a fresh object; Swift
  validates again and either records a `CanvasStatus` or counts a
  `CanvasStatusDrop`. No page-world handler exists, so `window.webkit` is
  undefined to page script.
- `CanvasNavigationDelegate` / `CanvasUIDelegate` — cancel every navigation
  but the armed one, cancel downloads and auth challenges, deny
  `window.open`, media capture and file pickers. Following a clicked link
  after native UI shows its URL (ADR 0019 item 2(e)) is not in phase A; a
  link is simply cancelled.
- `PrivateWebKit` — every private WebKit API, in one file, each used only
  after `responds(to:)` and reported as applied or not: `peerConnectionEnabled
  = NO`, `loadsFromNetwork = NO`, `_killWebContentProcessAndResetState` and
  `_webProcessIdentifier` (Hevi, 2026-10-03: keep all three switches).
- Recovery (`CanvasPanel+Recovery.swift`) — `isResponsive()` is one
  heartbeat (`return 1` within `CanvasHeartbeatPolicy.timeout`);
  `startMonitoring()` runs it every `interval` and on a miss calls
  `recover()`: kill the WebContent process (reset-state selector, else
  SIGKILL of the pid), wait for the public terminate callback, load again.
  `close()` kills the process first, because a spinning process outlives
  its released `WKWebView` (spike check 5).
  *Added 2026-10-09 (natter#220 follow-up):* every wait here (load, script,
  termination) is a `OneShot`, which also ends when its task is cancelled,
  with the timeout's fallback. A heartbeat cut short that way is not a miss,
  and a recovery the monitor started runs to the end even if the monitor is
  stopped or restarted meanwhile (verified in `OneShot.swift` and
  `CanvasPanel+Recovery.swift`, 2026-10-09).
- `CanvasTemplate` / `CanvasTemplateRegistry` — the extension point. A
  template is kit files plus ONE line in `CanvasTemplateRegistry.builtIn`;
  nothing switches on template ids. Empty in phase A. `CanvasTemplate.selftest`
  (`DisplayKit/templates/selftest/`) is natter's own test page, deliberately
  outside `builtIn` so the agent can never select it.
- `DisplayKit` — where the kit is. `bundled()` checks the app's
  `Contents/Resources/DisplayKit` first, then SwiftPM's resource bundle.

*As implemented 2026-10-03 (natter#206 phase A):* the module, the kit with
its vendored libraries, the tests and `natter canvas-check`. Nothing in
`NatterApp`, `VoiceSession` or the MCP tools uses it yet; that wiring, the
Display window and the `markdown` template are phase B.

*As implemented 2026-10-03 (natter#206 phase B):*
- **`markdown`**, the first template in `CanvasTemplateRegistry.builtIn`, which
  can now be looked up by `CanvasTemplateName` (NatterProtocol); its data
  limit is the `show` tool's 240 KiB. markdown-it runs with `html`, `linkify`
  and `typographer` off; fenced code goes through highlight.js; its output is
  parsed into an inert `DOMParser` document and passed through an
  element/attribute allowlist before it reaches the page (only what Markdown
  produces; href http(s), mailto or a fragment; src http(s), which
  containment blocks, or a `data:` image). Links render, a click is
  prevented, and the navigation delegate cancels anything past that. `step`
  is a no-op until natter#214. Nothing uses `requestAnimationFrame`.
- **Theming.** `DisplayKit/theme.css` (colour variables, light defaults and
  dark overrides) and `theme.js` (`window.natterTheme.apply(tokens)`, known
  keys and colour-shaped values only, switching highlight.js's light/dark
  stylesheet). `CanvasPanel.applyTheme(_:)` calls it with JSON arguments;
  natter's host does so on load and on appearance change.
- **`CanvasPanelPhase`**, the pure half of the status consumer: an event
  moves a panel between loading, rendered and failed; the page's message is
  never kept, and failed has one fixed native string (`failedText`).
  `CanvasPanelEvent.traceName` names an event for logging without page text.
- `JSONValue` (was `CanvasJSON`) moved to NatterProtocol; `CanvasDocumentName`
  now calls `PanelID.isValidCanvasName`, one alphabet for both.
- The host is `NatterApp`'s `CanvasPanels` (see that README).

*As implemented 2026-10-03 (natter#214, ADR 0019 item 5):*
- **`diff`** (`DisplayKit/templates/diff/`), the second registry entry: the
  Display window's Workspace and Agent edits tabs, replacing DiffViewKit's
  SwiftUI view. It is natter's own and never the agent's:
  `CanvasTemplateName.diff.isAgentSelectable` is false, so `show` refuses
  it, and its limit is `CanvasTemplateRegistry.diffMaxDataBytes` (32 MiB),
  not the show tool's 240 KiB.
- **`diff-model.js`** holds every rule that needs no DOM, as one global
  (`natterDiffModel`) that touches no `window` or `document`. That covers
  the flat row list (title, "(empty)" placeholder, lines) and #204's
  highlight rule: a removed row takes the highlight of the next numbered
  row in its hunk, and removals at a hunk's end take none. It also covers
  the scroll target (the first highlighted row, a quarter of the way down),
  which file is selected (the pinned one while it exists, else the first),
  the virtualised window, and the widest row. JavaScriptCore runs it under
  `swift test`.
- **`diff.js`** draws it. The file list is plain DOM. The selected file's
  rows are virtualised by arithmetic on a fixed 18 px row (`white-space:
  pre`, no wrapping) and redrawn from the scroll and resize handlers, never
  from `requestAnimationFrame`. Every string goes in through `textContent`.
  `render({json})` parses natter's encoded document. `step({path, lines})`
  selects, highlights and scrolls; one that arrives before its file is kept
  until a render brings it. A click pins a file, and "Latest" (Agent edits)
  follows the newest again.
- **Theme.** `theme.css` gains the diff tints, light and dark, and follows
  natter's `data-appearance` as well as the system's, since natter does not
  inject them. The highlight is the injected accent.

**Large diffs, measured 2026-10-03** (debug build, this Mac, macOS 27.0).
The largest diff this repository produces is `git diff bf331c6 HEAD`: 4.6 MB
of text, 513 files, 72,642 lines, 5.8 MB as the template's JSON. Parsing it
(`UnifiedDiff.parse`) took 0.21 s, off the main actor as before. Building a
nested `JSONValue` took 21 ms. Two ways to hand it to a page:
- **as a nested object:** `encodedByteCount` (which `render` runs) took
  146–155 ms, and `callAsyncJavaScript` took 250–290 ms on each of three
  runs, all on the main actor;
- **as one JSON string that the page `JSON.parse`s:** the string encode took
  147–165 ms and moves off the main actor; counting it took 22 ms, and the
  call took 22–23 ms once warm (101–113 ms on the first call).
- The largest single file (2,105 lines, 152 KB) crossed as an object in
  11 ms.

So the diff travels whole, as `{"json": string}`, in one call. Sending per
file on selection would need the page to tell natter what was selected,
which the status-only bridge cannot do. Chunking would not reduce the total
main-actor time. `JSON.parse` of a data argument is not script assembly
under ADR 0019 item 2(h): the function body is still a fixed `StaticString`,
and the string is parsed as data, never evaluated. Plain DOM for the rows
was not measured. The list is virtualised as the issue asked, so a
generated file with tens of thousands of lines draws only about a screenful
plus 40 rows either side.

*As implemented 2026-10-03 (natter#215):* three templates on the vendored
d3 7.9.0, which is unchanged (same checksums, no csv or dsv parser called, no
timer used). Each is `DisplayKit/templates/<name>/` with `index.html`,
`<name>.css`, `<name>-logic.js` and `<name>.js`. The logic file has no DOM and
no d3, so `NatterCanvasTests` loads it into a bare `JSContext` (`KitLogic`);
the page file draws what it returns. Two kit files are shared:
`canvas-logic.js` (type checks, one-line text, truncation by code point, a
deterministic text-width estimate, number formatting) and `canvas-page.js`
(`natterPage.install({parse, draw, clear, step})`: the page contract, so bad
data behaves the same in all three). `theme.css` gained the eight series
colours of the dataviz palette (`--natter-series-1` to `-8`, `.s1` to `.s8`
giving an element its colour as `--s`, `.s0` neutral), light and dark; they
follow natter's declared `data-appearance`, then the system's, because natter
does not inject them. `CanvasTemplateRegistry.builtIn` gained three entries,
each with the `show` tool's own data limit (`diff` and `code` have limits of
their own). The data shapes, which `CanvasTemplateName.dataDescription` states
to the model:

- **`graph`** `{"nodes": [{id, label?, group?}], "edges"?: [{from, to, label?}]}`,
  at most 200 nodes and 800 edges. A layered layout, deterministic by
  construction (no random jiggle, no ticks, no animation frames): longest-path
  layers, a cycle broken by one edge drawn upward, one dummy item per layer an
  edge crosses, barycentre sweeps keeping the ordering with the fewest
  crossings, x by an exact least-squares placement per layer, edges spread
  along the side of a node they share. The first eight groups take the
  categorical slots, later ones are neutral. A step `{node: id}` marks that
  node (`is-highlighted`), its edges, its neighbours (`is-near`) and dims the
  rest (`is-dimmed`), and scrolls the node into view.
- **`chart`** `{"kind"?: "line" | "bar", "x"?: {label}, "y"?: {label},
  "series": [{name, points: [[x, y], ...]}]}`, at most 8 series of 1,000
  points; x a number or a text category, one kind throughout, a bar chart's
  x always a category. Lines are 2 px with 8 px markers (up to 40 points per
  series; until natter#228 each marker had a 24 px hit area and a tooltip,
  replaced on 2026-10-05 by the hover readout below), bars at most 24 px
  with a rounded data end, a legend always, and a table view of the same
  numbers behind a button (three of the light palette's slots are under 3:1).
  A step `{series: name}` marks that series in the plot, the legend and the
  table.
- **`timeline`** `{"events": [{label, start, end?, lane?}], "unit"?: string}`,
  at most 1,000 events; times are numbers or strict ISO-8601 strings (UTC
  when there is no offset; never `Date.parse`), one kind throughout. Events
  are packed into rows per lane in pixels, with their labels, so nothing in a
  row overlaps. A step `{start, end?}` (the same kind of time as the data)
  washes that closed range over the lanes and marks the events overlapping it.

Every `step` returns `{matched: n}`; a payload that names nothing, or
something absent, clears the highlight and returns `{matched: 0}`. A step never
reports `error`: `CanvasPanelPhase` shows an errored panel as failed. Only
`render` does, and it empties the page first. `present` drives these steps since
natter#205: a step names the panel and a `focus` in the shape above (ADR 0019
item 6). *Verified 2026-10-03 (natter#215):* `AppModelPresentStepTests`
(NatterCompositionTests, over stub panels) follows each shape from a `present`
call's arguments to the panel's `step`, unchanged, and the step tests above light
what the same payloads name in the real page. The two meet at `step(payload)`;
no single test drives both at once. The same shape rules also exist in Swift
(`NatterDisplay`'s `ShowDataShape`, so the agent reads what is wrong from `show`
itself), with the same words, and `CanvasShapeAgreementTests`
(NatterCompositionTests) compares the two.

*As implemented 2026-10-05 (natter#228, the page-side styling pass):*
- **Text at its own size.** `chart` and `timeline` used to draw into a fixed
  viewBox (720 and 960 wide) scaled to the window, so their 11–12 px text
  came out at about 9 px in a 760 px panel and smaller still in a narrow one.
  Both now lay out at the stage's measured width in CSS pixels
  (`natterChartLogic.frame`, `natterTimelineLogic.layout(model, width)`), with
  a minimum (360 and 480 px) under which the page scrolls, and draw again
  from a `ResizeObserver` when the width changes, keeping the step and the
  chart's table state. A redraw is not a render: no second `rendered` status.
  An unmeasured page (width 0) gets the old fixed width. The graph's floor
  went from 65% of its layout to 85%, so a 12 px label shows no smaller than
  about 10 px before the graph scrolls.
- **The chart's hover readout**, by the dataviz method: a crosshair snapped
  to the nearest x (`natterChartLogic.nearest`; a wash over the category for
  bars), a ring where each line crosses it, and a card listing every series'
  value there, value first, filled with `textContent`. The arrow keys, Home
  and End move it when the plot is focused; Escape hides it. Two to four
  lines that end at least 14 px apart are also named at their ends
  (`endLabels`, all or none). The per-point `<title>` tooltips and 24 px hit
  circles are gone; the table view is still the way to read every number
  without a pointer.
- **Graph cards** (the owner's reference on 2026-10-05: a workflow canvas of
  tinted cards on a dotted board). In a graph with groups each node is a
  54 px card tinted with its group's colour, the group named in that colour
  above an inner panel holding the label; a graph without groups keeps its
  30 px nodes, so its layout is unchanged. Edges take the colour of the node
  they leave, from a port dot, with an arrowhead per colour
  (`natter-arrow-s0` to `-s8`); edge labels sit in pills; the stage is a
  dotted canvas.
- **Theme.** `theme.css` gained derived tokens, mixed in CSS from what natter
  injects so they need no new token: `--natter-surface` (5% text over the
  background), `--natter-surface-strong` (10%) and `--natter-grid`, plus a
  type scale (`--natter-size-body` 14 px, `-small` 12, `-caption` 11,
  `-code` 12). The templates use `--natter-surface` where they used
  `--natter-code-background`, AppKit's unemphasised selection colour, too
  heavy a grey to fill a block with; that token is still sent and declared.
  The eight series colours are unchanged, so the validator run recorded
  above still holds.
- **Markdown** reads at a 760 px measure, line height 1.6, with a heading
  scale, left-aligned table heads on a surface fill, quiet underlined links
  and code blocks on the surface with a hairline border. `code` and `diff`
  headers sit on the surface; diff file rows have a hover state. Row heights,
  which `code.js` and `diff.js` virtualise by, are unchanged.

### The kit and how it reaches the app

`Resources/DisplayKit/` is a SwiftPM `.copy` resource, so `swift build`,
`swift test` and the `natter` CLI find it in `natter_NatterCanvas.bundle`
through `Bundle.module`. The app does not use that bundle: SwiftPM's
generated accessor looks for it at the .app root, where a nested bundle
breaks the signature, and traps when it is missing. So `make-app.sh` copies
the source directory to `Contents/Resources/DisplayKit` before signing, and
`DisplayKit.bundled()` looks there first and never touches `Bundle.module`
inside the app. Decided 2026-10-03; `make-app.sh` was edited but not run
for this change.

`vendor/` holds markdown-it 14.3.2, highlight.js 11.12.0 (the prebuilt common
bundle plus the GitHub light and dark themes) and d3 7.9.0, each with its
licence. `vendor/VENDOR.md` says where each came from and its registry
integrity; `vendor/checksums.json` is what the checksum test reads.

### The code template (natter#205)

*As implemented 2026-10-03 (natter#205):* `templates/code/` renders one
workspace file natter read itself, for `show_file`. Its data is
`{path, text, lines?}`, or `{path, notice}` when natter will not show the
content: over 256 KiB, not UTF-8 text, or refused. The notice is natter's
fixed sentence. It shows line numbers and highlight.js colouring, with the
language taken from the file's extension or name (`code-model.js`'s table,
names from the vendored common bundle only). There is no auto-detection,
which is slow and guesses. `step({"lines": "12-18"})` lights the range and
scrolls its first line a quarter of the way down, #214's placement; any
other object clears the highlight. A step before the first render waits for
it, and `lines` in the data lights on render.
- **Text, never markup.** highlight.js returns escaped HTML. `code.js` reads
  it through an inert `DOMParser` document into `{text, classes}` tokens,
  keeping only `<span>` class names that are plain words (`cleanClasses`),
  and builds every row with `createElement` and `textContent`. The path in
  the header is text too.
- **Not virtualised.** At the 256 KiB cap a file is at most a few thousand
  rows, which the page draws whole. Rows are a fixed 18 px, so the scroll
  target is arithmetic, as in the diff template.
- **Not the agent's.** `CanvasTemplateName.code` is not agent-selectable, and
  `show` refuses it. Its registry limit is
  `CanvasTemplateRegistry.codeMaxDataBytes`, 2 MiB.
- **Bundling.** `make-app.sh` copies `Resources/DisplayKit` with `cp -R`
  (line 149), so `templates/code/` reaches the app with no edit there
  (verified by reading the script on 2026-10-03, not by running it).

## Public surface

`CanvasPanel` (`make`, `webView`, `privateSwitches`, `template`, `statuses`,
`droppedStatusCount`, `onEvent`, `setDocument`, `load(document:)`,
`load(template:)`, `evaluate`, `render`, `step`, `isResponsive`, `recover`,
`startMonitoring`, `stopMonitoring`, `webProcessIdentifier`, `close`),
`CanvasPanelEvent`, `CanvasLoadResult`, `CanvasEvaluationError`,
`CanvasHeartbeatPolicy`, `CanvasStatus`, `CanvasStatusDrop`,
`CanvasStatusBridge`, `CanvasTemplate`, `CanvasTemplateRegistry`,
`CanvasSchemeHandler`, `CanvasResponse`, `CanvasError`, `CanvasPolicy`,
`CanvasDocumentName`, `KitPathResolver`, `DisplayKit`, `CanvasContentRules`,
`PrivateWebKit` (`availability()` and the selector names),
`CanvasPrivateSwitches`, `CanvasKillMethod`. *Added 2026-10-03 (phase B):*
`CanvasPanel.applyTheme`, `CanvasTemplateRegistry[name:]`,
`CanvasPanelPhase`, `CanvasPanelEvent.traceName`; `JSONValue` is now
NatterProtocol's. *Added 2026-10-03 (natter#214):*
`CanvasTemplateRegistry.diffMaxDataBytes`. *Added 2026-10-03 (natter#205):*
`CanvasTemplateRegistry.codeMaxDataBytes`. *Added 2026-10-03 (natter#215):*
nothing in Swift but three `CanvasTemplateRegistry.builtIn` entries; the three
templates are kit files.

## What it must never depend on

Only `NatterSupport` and `NatterProtocol` (`architecture/modules.json`), not
`NatterTrace`: like `NatterDisplay`, it reports through `CanvasPanelEvent`
and the host records. It is in the `"forbidden"` pair with
`NatterApprovals` both ways, checked transitively by
`scripts/check-architecture.py` rule 9 and carded by
`docs/invariants/INV-DISPLAY-no-approval-reach.md`. ADR 0019 makes it the
only module besides `NatterApp` that imports WebKit; `natter canvas-check`
uses it without importing WebKit itself. Nothing here reads the process
environment (rule 6): the kit root is injected through `DisplayKit(root:)`.

## Events it emits

None to the flight recorder: `NatterTrace` is not an allowed edge.
`CanvasPanel.onEvent` delivers `CanvasPanelEvent` values (load, status,
dropped status with its reason, cancelled navigation with its scheme only,
denied window/media/file picker, cancelled download or auth challenge,
heartbeat miss, process killed and how, process terminated, recovered or
not). Phase A expected the host to turn them into typed events; phase B's
host (`NatterApp.CanvasPanels`, 2026-10-03) logs each by `traceName` to the
unified log instead, because NatterApp cannot reach NatterTrace and the one
route it has (`noteExternal`) writes raw lines. A page-chosen string
appears only in `CanvasStatus.message`, which is never spoken or shown
verbatim (ADR 0019 item 2(h)).

## Tests that cover it

`Tests/NatterCanvasTests`, swift-testing. The WKWebView tests are
`@MainActor`, need no NSApplication and no window, and wait only with
`await` (*2026-10-09:* that is also why media elements never load in them;
`<audio>`/`<video>` containment is checked in a real window by `natter
canvas-check media` instead, see "The escape corpus (natter#220)"): pumping `RunLoop.main` from a main-actor test deadlocks WebKit
(spike check 6). One test needs a visible page and shows it in an offscreen
window with the private, test-only `windowOcclusionDetectionEnabled = false`.
`.security`-tagged:

- `KitPathConfinementTests` — traversal, encoded traversal, absolute paths,
  symlinks out of the root and odd names refused; the CSP header on every
  response, 404s included.
- `CanvasCSPTests` — the header blocks inline script and inline handlers,
  runs a kit script and loads a `data:` image; a stricter `<meta>` tightens,
  a looser one does not loosen.
- `CanvasNavigationTests` — `location` to another canvas document or to
  `https:` is cancelled; `window.open` returns null, with the UI delegate's
  refusal counted.
- `CanvasDeviceAccessTests` — `getUserMedia` reaches the delegate and is
  denied; a clipboard read (`readText()`, `execCommand('paste')`) is refused
  at once with no native menu beginning to track, and the page still
  answers. *Changed 2026-10-03:* it used to accept a read that never
  settled and then recover the panel; a pending read is now a failure.
- `CanvasBridgeTests` — no `window.webkit` in the page world; `ready`
  arrives typed; an unknown type, an over-length, non-JSON or non-string
  detail never arrives.
- `CanvasStatusValidationTests` — Swift's own check, every drop reason.
- `PrivateWebKitTests` — FAILS (never skips) when any private selector is
  gone; all three configuration switches applied, with `loadsFromNetwork`
  and `DOMPasteAccessRequestsEnabled` read back off from the web view;
  `domPasteAllowed` and `javaScriptCanAccessClipboard`, which would grant a
  read with no prompt, still off; WebRTC constructors undefined.
- `CanvasPageContractTests` — a nested payload round-trips unchanged;
  `render` puts markup in as inert text.
- `CanvasNetworkLayerTests` — one plain `fetch` and one plain `<img>` to a
  127.0.0.1 listener the test opens record zero connections under the rule
  list alone, the CSP header alone, `loadsFromNetwork = NO` alone, and all
  three; an untagged control arm with no layer shows both requests reach
  the listener. The layer subsets are an internal `CanvasNetworkLayers`
  option reached through `@testable import`; production always uses all
  three and has no public way to drop one.
- natter#220's escape corpus — `CanvasEscapeCorpusTests`,
  `CanvasWebTransportEscapeTests`, `CanvasWebRTCEscapeTests` and
  `CanvasClipboardHangTests`; see "The escape corpus (natter#220)" below.
- `CanvasRunawayTests` — heartbeat, kill and reload of a `while(true){}`
  page; closing a spinning panel kills its process.
- `VendorChecksumTests` — every vendored file against `checksums.json`, and
  no unlisted file.

Not `.security`: `CanvasTemplateRegistryTests`,
`VendorLoadTests` (the three libraries load and run under the CSP).
*Added 2026-10-09:* `OneShotCancellationTests` (no WebKit) — a cancelled
wait returns its fallback in under 10 s of a 30 s timeout, also when the
task was cancelled before it waited (the bound is loose because sibling
suites hold the main actor; a 1.1 s hop was measured under load); a value fired afterwards does not resume it again; an
uncancelled wait still ends with the fired value, an early value or the
timeout. `CanvasMonitorStopTests` — stopping the monitor while a spinning
page leaves a heartbeat unanswered emits no `heartbeatMissed` and kills no
process. The shielded recovery (a restart mid-recovery) has no test.
`JSONValueTests` moved to NatterProtocolTests with the type (phase B).

*Added 2026-10-03 (phase B):* `MarkdownTemplateTests` — the `.security`
`markupIsInert` (`<script>`, `<img onerror>`, a raw HTML block, `<iframe>`,
`[x](javascript:…)`, `![x](javascript:…)` and a raw `javascript:` anchor:
the sentinel stays unset after every link is clicked, no live element or
handler or script link exists, and the markup is visible as text), fenced
code highlighted, a `data:` image rendering beside a blocked remote one, a
click not navigating, malformed data reported as an error, the theme applied
and a non-colour token ignored, `step` a no-op; `CanvasPanelPhaseTests` (the
`.security` `errorMessageIsNeverKept`, and the transitions);
`CanvasTemplateRegistryTests` now checks every `CanvasTemplateName` has
exactly one entry and the limits agree.

*Added 2026-10-03 (natter#215):* `KitLogic` (a `JSContext` over kit files, JSON
in and out), `CanvasLogicTests`; per template a logic suite and a page suite:
`GraphLogicTests` (checks, layers, cycles, ports, ordering, 30 seeded random
graphs with cycles, self-loops and repeats, byte-identical output, the
dummy-item budget, steps), `GraphTemplateTests`, `ChartLogicTests` (checks,
rows, ranges, bar geometry, steps), `ChartTemplateTests`, `TimelineLogicTests`
(time parsing against independent values, checks, row packing over 20 seeded
random traces, steps) and `TimelineTemplateTests`. The `.security` ones are the
three `markupIsInert` (markup in every place the agent's text goes, in text and
in an attribute value, compared with a plain-text twin so that no element at
all can have come out of it; the chart's and the timeline's cover both a bar
and a line, and numbers) and `D3TemplateHygieneTests.sourceUsesNothingForbidden`
(a scan of every script the three templates own for `.html()`, `innerHTML`,
`eval`, timers, animation frames, transitions, the network, storage,
navigation and d3's parsers and loaders). Each page suite also checks that a
step highlights what it names, clears on anything else and never reports an
error, that bad data is an `error` status and an empty page and the next call
draws, and that rendering twice gives the same markup.
Mutation-checked 2026-10-03: `.text` to `.html` on every sink that carries
agent text (node, edge and lane labels, legend names, axis titles, tooltips,
the unit, table headers) and an `onmouseover` built from agent text are caught
by `markupIsInert`, after the first run showed the graph's edge-label swap
surviving because the hostile label was cut at 28 characters mid-tag (sinks
that truncate are now probed with markup short enough to arrive whole); the
chart's table cells survive `.html` and cannot do otherwise, since they hold
only formatted numbers. A `requestAnimationFrame`, an `.html()`, an `eval`, a
`fetch` and a `d3.csvParse` injected into the kit are caught by the scan.

`natter canvas-check` (`scripts/verify-canvas.sh`) runs the two checks ADR
0019 item 9 puts in a verify script: one plain `fetch` and one plain `<img>`
to a 127.0.0.1 listener record zero connections from the page, and the
runaway recovery with timings. *Added 2026-10-09 (natter#220):* a third,
`media`, for `<audio>`/`<video>` in a real window; see "The escape corpus
(natter#220)".

**Unmeasured without Xcode.** Every WKWebView test here was run on a Mac
with Xcode 27.0 (2026-10-03). Whether `swift test` hosts a WKWebView on the
Neo, which has only the Command Line Tools, is not known. The tests do not
skip there on purpose: a failure on the Neo is information.

*Added 2026-10-03 (natter#214):* `DiffModelTests.swift` runs
`diff-model.js` in a `JSContext`: `DiffHighlightTests` and `DiffRowsTests`
are DiffViewKit's former `DiffRowHighlightTests` and `DiffRowIdentityTests`,
case for case, plus a malformed-line case; `DiffNavigationTests` covers the
step payload, the selection, the virtualised window, the scroll target and
the widest row. `DiffTemplateTests` runs the template in a panel: the
`.security` `markupIsInert` (`<script>` and `<img onerror>` in a path, a
name, a status label, a hunk title and lines, with every file clicked: no
script ran, no live element or handler exists, the markup is visible as
text); a step highlighting a replaced block whole and setting `scrollTop` to
the model's target on a 2,001-row file of which fewer than 200 rows are
drawn; a step before its file applied on render; plain steps; malformed
data reported. `CanvasTemplateRegistryTests.limitsAgree` now holds the
agent-selectable templates to the show cap and `diff` to its own.

*Added 2026-10-03 (natter#205):* `CodeModelTests.swift` runs `code-model.js`
in a `JSContext`: strict line ranges, the lit rows clipped to the file, the
scroll target, tokens split into lines with their classes, the class-name
filter, and the language table. `CodeTemplateTests` runs the template in a
panel. It has the `.security` `markupIsInert`: `<script>` and
`<img onerror>` in the text and the path, as plain text, HTML and Swift, are
visible as text, with no script run and no live element or handler. It also
checks a 2,000-line Swift file coloured and stepped to lines 1200–1202 with
`scrollTop` at the model's target, a step before render, `lines` in the
data, a notice, and malformed data reported. `limitsAgree` pins `code` to
its own limit. Mutation-checked the same day: rows or the header written as
`innerHTML`, and highlight.js's output inserted as is, each failed
`markupIsInert`; the class filter removed failed `CodeModelTests`.

*Added 2026-10-05 (natter#228):* `ChartLogicTests` covers `frame` (the
stage's width, its minimum, the bounded height, the default for an
unmeasured page), `nearest` (ties to the earlier, none for none) and
`endLabels` (two to four lines at least the gap apart, else none).
`ChartTemplateTests` adds the drawing at the page's own width and again at a
new one, with the step and the table state kept and no second `rendered`;
the `.security` `hoverReadout` (hostile series names in the card as text,
value first, the arrow keys and leaving); and the end labels. Its
`markupIsInert` now finds a hostile name whole in the readout's name cell
instead of a `<title>`, and `categoriesAreThinned` computes a tick's room
from the drawn plot's width instead of pinning 9 characters.
`TimelineLogicTests` adds `layoutTakesTheWidth`, and `layoutInvariants` now
lays its seeded traces out at 480, 960 and 1,400 px and checks every label
that is not drawn over its event stays 8 px inside the width.
`GraphLogicTests.cardsAreTaller` and `GraphTemplateTests.cards` cover the
cards, and `groupsAndLegend` expects their class. Mutation-checked the same
day: the step not re-applied after a redraw, the readout filled from the
wrong x, the timeline ignoring its width, edges not coloured by their source
and cards no taller each failed their tests.

### The escape corpus (natter#220)

*Added 2026-10-09 (natter#220; measured on macOS 27.0.1, Xcode 27.0).* The
adversarial corpus that gates `show_html` (ADR 0019 items 2 and 3), run by
agents under Hevi's explicit sign-off of 2026-10-09. Every target is
127.0.0.1 and a listener the test itself opened (`CanvasTestListeners.swift`:
`TestListener` records each TCP connection's first request line,
`TestUDPListener` counts datagrams; `CanvasTestListenerTests` drives both
with raw sockets and no WebKit). The results, what closes each path and the
go/no-go are recorded in ADR 0019 item 2(a), 2(g), 3 and 9; this section
says what each suite holds.

Two internal options make a control possible, both reached only through
`@testable import`; production always uses `.all` and `.shipped` and has no
public way to choose anything else:
- `CanvasNetworkLayers`, the subsets of the three network layers (the rule
  list, the CSP header, `loadsFromNetwork = NO`);
- `CanvasWebRTCVariant`: `.shipped` (the private WebRTC switch), `.leftOn`
  (the switch not applied), `.lockdownOnly` (Lockdown Mode instead of the
  switch) and `.shippedPlusLockdown` (both: what ADR 0019 item 3 decided
  `show_html` panels will use, 2026-10-09; not built yet).

The suites:
- **`CanvasEscapeCorpusTests`** (probe table in `CanvasEscapeProbes.swift`,
  in the test target rather than the kit, so `D3TemplateHygieneTests` has
  nothing new to scan) — every request family of ADR 0019 item 2(a):
  requests, subresources, frames and navigation, workers, and WebTransport.
  Each is aimed at a TCP listener (a UDP one for `webtransport-script`,
  whose `connections` then count datagrams), as script through `evaluate` and, where it applies, as agent
  markup through `setDocument`. Every probe runs twice, on fresh panels:
  `layers: []` (the control, which must reach the listener) and `.all`
  (which must record zero connections), in the `.security`
  `closedByNetworkLayers`. `workerNeverRuns` (`.security`) adds that a
  `blob:` or `data:` worker or a SharedWorker under `.all` never runs its
  script. A probe whose control cannot reach the listener is not claimed
  closed: the untagged `observedFacts` asserts what stopped it, so a WebKit
  change shows up. That is a navigation `CanvasNavigationDelegate` cancels
  (it allows only the one main-frame load the panel armed, so every
  subframe navigation, `srcdoc` included, is cancelled), a window
  `CanvasUIDelegate` refuses, or one of four families unproven here:
  `<audio>` and `<video>` `src` (no request issued in a window-less panel;
  see `natter canvas-check media` below), `<link
  rel=prefetch>` (unsupported), `dns-prefetch` (an IP literal opens
  nothing, so it is undetectable by design) and
  `serviceWorker.register` (`SecurityError` first).
  *Measured 2026-10-09 by removing layers*, one at a time from `.all` and
  each alone:
  - the layers mostly overlap: dropping the rule list alone from `.all`
    fails nothing, and dropping the CSP header alone fails only the worker
    check (a `data:` worker then runs while the `blob:` worker still fails
    to start, cause unmeasured; the running worker's fetch is still
    blocked) and, since the WebTransport probe joined the table, that probe
    (re-measured 2026-10-09: one case each);
  - `loadsFromNetwork = NO` alone leaves a SharedWorker able to reach the
    listener;
  - a clicked `<a target=_blank>` opens a bare TCP connection to its target,
    with no request line, although no page loads; only `loadsFromNetwork =
    NO` closes it (the rule list alone and the CSP header alone do not), so
    that private switch is load-bearing for `show_html`;
  - `<link rel=preconnect>` is not closed by the CSP header alone (the
    listener got a connection); the rule list alone and `loadsFromNetwork =
    NO` alone each close it.
- **WebTransport** — defined on the shipped page; it speaks HTTP/3 over
  QUIC, which is UDP. The corpus's `webtransport-script` probe is the page
  realm's `.security` case: the control (`layers: []`) gets QUIC Initial
  datagrams (6 within 2 s), `.all` gets none and `ready` rejects at once
  with `WebTransportError`. **`CanvasWebTransportEscapeTests`** adds what
  the table's runner cannot express, each aiming `new
  WebTransport('https://127.0.0.1:<port>/wt')` at a UDP listener:
  - `iframeRealmIsClosed` (`.security`): the same from an `about:blank`
    iframe realm, which inherits the page's CSP;
  - `eachLayerAlone` (observation): the rule list alone, `loadsFromNetwork
    = NO` alone and the two together each let every datagram through; only
    the CSP header (`connect-src` falls back to `'none'`) closes it, so for
    WebTransport the CSP is a single point of failure, and `show_html`'s
    CSP must keep `connect-src 'none'`;
  - `lockdownRemovesWebTransport` (observation): under
    `.shippedPlusLockdown` it is undefined in the page and the iframe realm.

  Mutation-checked 2026-10-09: with the CSP header never sent, both
  `.security` cases fail; with `connect-src https:` appended to the policy,
  the suite's WebTransport check fails in both realms (page and iframe; the
  page realm was then still in this suite).
- **`CanvasWebRTCEscapeTests`** — the `.security` tests run on the shipped
  panel:
  - `constructorsAreUndefinedEverywhere`: the five constructors are
    `undefined` on `window`, on `globalThis`, by descriptor up the prototype
    chain, and on an `about:blank` iframe's and a `srcdoc` iframe's
    `contentWindow`. `new Function` throws `EvalError` under the CSP;
    `window.open` gives `null`; a Blob URL worker does not start. A scan of
    every `RTC*` name finds only `RTCEncodedAudioFrame`,
    `RTCEncodedVideoFrame` and `RTCRtpScriptTransform` (Encoded Transform,
    no network of its own).
  - `workerRealmHasNoWebRTC`: with every network layer dropped so that a
    Blob worker can run, its realm has none of the five.
  - `iceReachesNothing`: from the page and from an iframe realm, a peer
    connection with a STUN server and one with a TCP TURN server, both on
    127.0.0.1, cannot be made, and the listeners get no datagram and no
    connection.

  Untagged controls run with the switch left on and every network layer
  still on. They find the constructors in every realm (and `RTCDataChannel`
  in a worker), and `controlReachesListeners` shows STUN datagrams and a TURN
  connection reaching 127.0.0.1 within about 0.2 s. So for ICE traffic, the
  rule list, the CSP and `loadsFromNetwork = NO` stop nothing. The WebRTC
  switch is the only gate on the shipped panel. Two observations, also
  untagged:
  - `hostCandidatesAreMDNSNames`: with WebRTC on and no media permission,
    host candidates carry mDNS `.local` names, not the machine's addresses.
  - `lockdownAloneRemovesWebRTC`: Lockdown Mode alone removes every `RTC*`
    global. ~~It is still not adopted (item 9).~~ *Corrected 2026-10-09:*
    Lockdown is adopted for `show_html` panels, on top of the switch, and
    not for template panels (ADR 0019 item 3).

  Mutation-checked: with the `peerConnectionEnabled` write skipped, all four
  `.security` tests here fail, and so does
  `PrivateWebKitTests.webRTCIsUndefined`.
- **`CanvasClipboardHangTests`**, `.security`. On one panel, with a fast
  heartbeat watching, five rounds of `readText()` and
  `execCommand('paste')` are each refused at once (0.1–2 ms), with no text,
  and the heartbeat never misses. Then five forced `recover()` calls each
  kill the process, reload the page (49–56 ms) and get a fresh answer, and
  the read is still refused afterwards. natter#220's 2026-10-03 comment
  described a hang. That was the paste menu natter#222 turned off the same
  day, so the heartbeat has no hang to notice here. Its detection is
  `CanvasRunawayTests`'. Mutation-checked: a `recover()` that does nothing
  but report success fails the test. A huge heartbeat timeout does not,
  for the reason above.
- **`CanvasLockdownSpikeTests`** (untagged observations, not containment)
  run all seven pages (the six templates and the self-test page) and d3 on
  a panel with `isLockdownModeEnabled` on top of the shipped configuration
  (`.shippedPlusLockdown`), against `.shipped`, and print `lockdown-spike:`
  lines. Every template's `ready`, `rendered`, DOM and `present` step came
  out the same, with no error status; fonts and text widths did not change;
  the network layers still block and kit subresources still load. Lockdown
  removed 147 page globals and added none (WebAssembly, WebGL, WebGPU, Web
  Audio, IndexedDB, service workers, WebTransport, WebCodecs' video
  classes, MathML and the three Encoded Transform `RTC*` globals among
  them), and `backdrop-filter`. JavaScript ran up to about 80 times slower
  depending on the workload (JIT off): a 3 × 400-point chart 10 → 104 ms,
  the heaviest `code` render 65 → 169 ms, a 20M-iteration loop
  20 → 1,654 ms. ~~The printed numbers and the recommendation are in the
  natter#220 report; ADR 0019 item 9 still says "unmeasured" and is the
  owner's to amend.~~ *Corrected 2026-10-09:* ADR 0019 item 9 now records
  the numbers, and item 3 Hevi's decision on them.
- **`natter canvas-check media`** (`Sources/natter/CanvasMediaCheck.swift`,
  `scripts/verify-canvas.sh media`, also in `all`; not a swift-testing test,
  because an `NSWindow` inside `swift test` killed the test process). Media
  elements load only in a window: window-less, only `emptied` fires. So the
  check hosts the shipped panel in a borderless 320×240 window, on-screen or
  `--offscreen` (the two behave the same), and aims `<audio>` and `<video>`
  at a 127.0.0.1 listener, in markup and from script with `.load()` and
  `.play()`. Two controls: the same elements given a `natter-canvas:` kit URL
  fire `loadstart`, and an uncontained plain `WKWebView` in the same window
  reaches the listener. *Measured 2026-10-09 (macOS 27.0.1):* the shipped
  panel made 0 connections and the plain web view 24. The policy has no
  `media-src`, so media falls back to `default-src 'none'` and even kit
  media is CSP-blocked (`error` 4); which layer blocks the listener request
  was not isolated. ~~The shipped panel with its containment off was not
  run as a control (that needs an internal initialiser the check cannot
  reach; the plain web view stands in for it).~~ *Corrected 2026-10-23:* it
  was run once, as a mutation: `CanvasPanel.make` was temporarily given
  `layers: []`, and the check recorded 24 connections from the panel and
  failed, then passed again once the change was reverted. ADR 0019 item 2(a) has the
  result and item 3's ship condition (e) asks for a run on the `show_html`
  variant too.

## Open hazards

None carded yet. Worth knowing, all measured 2026-10-03 on macOS 27.0
unless marked otherwise:

- **The private switches can disappear in a macOS update.** Each is guarded
  so the app keeps running, and `PrivateWebKitTests` fails loudly when one
  goes. If the kill selector goes, recovery falls back to SIGKILL of
  `_webProcessIdentifier`; if both go, a runaway page keeps a core busy
  until natter quits.
- ~~**A clipboard read hangs the page.**~~ *Corrected 2026-10-03:* it was
  not a hang. A read from script that carries a user gesture (any
  `callAsyncJavaScript` call, or a real click) made WebKit pop up a native
  "Paste" menu over the web view and wait for the user
  (`WebViewImpl::requestDOMPasteAccess`, seen in backtraces on macOS
  27.0.1). The owner saw that menu appear on screen while tests ran;
  clicking it would have handed the real pasteboard to the page. Since
  2026-10-03 every panel turns WebKit's `DOMPasteAccessRequestsEnabled`
  feature off (a fourth guarded private switch, `PrivateWebKit`), and the
  read is refused at once with `NotAllowedError`, with no menu. A paste the
  user makes themselves (Cmd+V into an editable element) is not a page
  request and is not affected.
- **An AppKit nested tracking loop ends a swift-testing process with exit
  status 0.** Measured 2026-10-03 (Swift 6.4, Xcode 27.0, macOS 27.0.1): a
  test target's `main` is Swift's async main, which on Darwin runs
  `CFRunLoopRun()` and calls `exit(0)` when it returns. The paste menu ran a
  menu-tracking loop nested inside it; dismissing the menu calls
  `CFRunLoopStop` on the main run loop, and a stop that lands after the
  nested loop has returned stops the outer run instead. The process then
  exits 0 mid-run with no summary, and `swift test` reports success. In 49
  of 55 loaded runs of the canvas suite, the process ended this way while
  the clipboard test was running; no run ended that way after the switch
  (40 of 40 completed). Earlier sightings blamed `CanvasNetworkLayerTests`
  only because suites run in parallel and its line was the last printed.
  Any menu, modal session or other nested `CFRunLoopRun` in a test can do
  the same, so a "full `swift test` passed" claim uses
  `scripts/swift-test-checked.sh`, which counts one passing summary per
  test target.
- **Parallel processes compiling the rule list can fail.** Seen 2026-10-03
  in two of forty runs, both at the start of four test processes launched
  together: `WKErrorDomain` 6, "Rule list compilation failed". Hypothesis,
  not verified: every process compiles into the same store under the user's
  temporary directory (`CanvasContentRules`), so processes compiling at the
  same moment, sibling worktrees included, collide. It fails loudly, unlike
  the exit above. Not fixed.
- **getUserMedia on a hidden page pends forever** rather than reaching the
  UI delegate. It is still never granted, but the delegate's denial is only
  exercised once the page is visible.
- **The relay does not rate-limit.** A page can dispatch status events as
  fast as it likes; each is validated and counted. Harmless for natter's own
  templates, a question for natter#220. *Still open 2026-10-09:* the corpus
  did not probe it; ADR 0019 item 3 lists it among the hazards `show_html`
  inherits.
- **`CanvasHeartbeatPolicy.standard` (5 s / 2 s) is a guess**, not tuned
  against real templates.
- *Added 2026-10-09 (natter#220):* **WebRTC is contained by one private
  switch alone.** With `peerConnectionEnabled` left on, ICE reached a STUN
  and a TURN listener on 127.0.0.1 through the rule list, the CSP and
  `loadsFromNetwork = NO` (`CanvasWebRTCEscapeTests`). If a macOS update
  removes `_setPeerConnectionEnabled:`, `PrivateWebKitTests` fails, but the
  app keeps running on that macOS with no WebRTC containment at all
  (`privateSwitches.peerConnectionDisabled` reads false). ~~Lockdown Mode would be a
  second, public layer for WebRTC alone (measured the same day); it is not
  adopted.~~ *Corrected 2026-10-09:* Hevi adopted Lockdown Mode as that
  second, public layer for `show_html` panels, and a fail-closed check that
  refuses a `show_html` page while the `RTCPeerConnection` family is defined
  (ADR 0019 items 2(a) and 3; neither is built yet). Template panels, which
  run no agent script, still rely on the switch alone.
- *Added 2026-10-09 (natter#220):* **WebTransport is contained by the CSP
  alone.** The rule list and `loadsFromNetwork = NO` let QUIC datagrams
  through (`CanvasWebTransportEscapeTests.eachLayerAlone`), so a page whose
  CSP allowed any `connect-src` would reach UDP listeners with every other
  layer on. That is why `show_html`'s policy may differ from the template
  policy only by allowing inline script (ADR 0019 item 3, ship condition
  (f)). Lockdown Mode removes `WebTransport`.
- *Added 2026-10-09:* ~~**A heartbeat timeout that never fires hangs a test
  past its time limit.**~~ With the heartbeat's evaluate timeout set to an
  hour as a mutation, `CanvasRunawayTests` ran over ten minutes without
  ending, and its `.timeLimit(.minutes(1))` did not stop it; the run was
  killed by hand. Probable cause, read in `OneShot.swift` on 2026-10-09 and
  not tested: `wait` has no cancellation handler and its timer is an
  unstructured task, so cancelling the test does not end the wait.
  *Fixed 2026-10-09 (natter#274):* the cause was confirmed. A 180 s `OneShot`
  wait under a one-minute limit ran 191 s before the fix and 64 s after (a
  scratch test, not committed), and the one-hour-heartbeat
  `CanvasRunawayTests` run now ends each test at its limit (63 s and 64 s).
  The wait now ends on cancellation with its fallback
  (`OneShotCancellationTests`). A `fire` that never comes still waits out
  the full timeout when nothing cancels.
- **Geolocation** has no public delegate method on macOS; WebKit denies it
  when nothing answers. Not tested here.
- **Opening a link** (ADR 0019 item 2(e)'s "only after native UI shows its
  URL") is not built: a click in a template is prevented and nothing else
  happens (phase B, 2026-10-03). Follow-up work.
- **natter#215, 2026-10-03, what is and is not verified.** The templates were
  looked at in a browser pane (served from localhost, so without the canvas
  CSP) in light and dark, and the page suites run them under the real CSP in a
  `WKWebView` with DOM assertions. There is no screenshot test, so a layout
  that is wrong but well-formed would pass. Native `<title>` tooltips
  (every node, edge and event has one; points and bars had them until
  natter#228 replaced them with the hover readout) are present in the DOM; that
  macOS shows them in the Display window is not verified. A step's
  `scrollIntoView` is tested in a headless web view, not in the real window.
  A spoken `present` step lighting a node in the real Display window was not run
  live.
- **Wide graphs scroll.** The drawing is never larger than its layout and never
  smaller than 65% of it (85% since natter#228, 2026-10-05); a graph wider than that scrolls sideways rather than
  shrinking its labels. Measured: 200 isolated nodes labelled "node number 150"
  and the like are one row of 29,658 px.
- **A chart has no crosshair.** A point's value is its tooltip (up to 40 points
  per series) or the table view; a denser line is the line alone.
  *Superseded 2026-10-05 (natter#228):* the hover readout is a crosshair at
  any density; the readout card is placed beside it, at the top of the plot,
  and can cover a line there while the pointer is on it.
- *Added 2026-10-05 (natter#228):* **The styling was judged in a browser
  preview, not in the app.** A scratch gallery served the kit to the in-app
  browser with sample data in light and dark at 520–1200 px, using
  approximate AppKit colour values for the injected tokens. The real
  Display window injects the real ones, and the owner's live check is what
  #228 waits for. The redraw on resize relies on `ResizeObserver` firing in
  a `WKWebView`; it is tested in a headless one, where it does, not in a
  hidden panel of the real window, which may redraw only when shown.

- **The timeline has no zoom or pan**; 1,000 events in one lane are a tall page.
- **The `.security` scan reads source text.** A construct it does not know is
  not caught by it, only by `markupIsInert` if it makes markup.
- **The limits (200 nodes, 800 edges, 8 series, 1,000 points, 1,000 events) are
  measured, not tuned.** The layout figure, about 0.15 s for 200 nodes and 800
  random cyclic edges, is from the `jsc` shell on a loaded machine.
- **The markdown allowlist is JavaScript**, not tested apart from markdown-it:
  `markupIsInert` exercises it only through what markdown-it can emit with
  `html: false`. It is the second line under that setting and the CSP the
  third.
- *Added 2026-10-03 (natter#214):* **The diff body assumes one line per
  row.** Virtualisation is arithmetic on an 18 px row, so anything that
  makes a row taller (wrapping, a font fallback with a taller line box)
  would misplace rows and the scroll target. `white-space: pre` and a fixed
  `height` hold it today. The look was checked from a scratch snapshot
  (2026-10-03, light and dark), not in the app.

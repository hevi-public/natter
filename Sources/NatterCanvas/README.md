# NatterCanvas

> Verified against source: 2026-10-03, over 06f522c, by Claude (natter#206 phase A, ADR 0019 items 2, 4, 7 and 9; mutation-checked the same day); phase B notes added and restamped 2026-10-03 over a295276 by Claude (the `markdown` template, theming, `CanvasPanelPhase`, `JSONValue` moved to NatterProtocol); natter#214 notes added and restamped 2026-10-03 over 3a7f0e3 by Claude (the `diff` template, its JavaScriptCore tests, the large-diff measurement); natter#205 notes added and restamped 2026-10-03 over 81ae0e1 by Claude (the `code` template); restamped 2026-10-03 over 25d4379 by Claude (the DOM paste switch and the silent test-process exit, natter#222)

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
`CanvasTemplateRegistry.codeMaxDataBytes`.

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
`await`: pumping `RunLoop.main` from a main-actor test deadlocks WebKit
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
- `CanvasRunawayTests` — heartbeat, kill and reload of a `while(true){}`
  page; closing a spinning panel kills its process.
- `VendorChecksumTests` — every vendored file against `checksums.json`, and
  no unlisted file.

Not `.security`: `CanvasTemplateRegistryTests`,
`VendorLoadTests` (the three libraries load and run under the CSP).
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

`natter canvas-check` (`scripts/verify-canvas.sh`) runs the two checks ADR
0019 item 9 puts in a verify script: one plain `fetch` and one plain `<img>`
to a 127.0.0.1 listener record zero connections from the page, and the
runaway recovery with timings.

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
  templates, a question for natter#220.
- **`CanvasHeartbeatPolicy.standard` (5 s / 2 s) is a guess**, not tuned
  against real templates.
- **Geolocation** has no public delegate method on macOS; WebKit denies it
  when nothing answers. Not tested here.
- **Opening a link** (ADR 0019 item 2(e)'s "only after native UI shows its
  URL") is not built: a click in a template is prevented and nothing else
  happens (phase B, 2026-10-03). Follow-up work.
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

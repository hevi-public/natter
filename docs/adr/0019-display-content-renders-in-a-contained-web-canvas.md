---
status: proposed
date: 2026-09-28
deciders: Hevi (direction: a WebView canvas, "keep the UX consistent", "the webview should be restricted", templates, "any 3rd party library should ship in the package, not loaded from a URL", "it's just the display layer that's WebView, control still belongs to natter"), with Claude
---
# 0019. Everything the agent shows renders in one contained web canvas; natter keeps the data and the control

## Context

ADR 0018 gave the agent a display channel of its own. natter#202/#203 (`show_diff`) and natter#204 (`present`) built the first uses on it: a native SwiftUI diff view whose highlights follow the narration. Hevi tried `present` live on 2026-09-28 and it worked as intended.

The same day Hevi set the next direction. The diff explainer should grow into a full explanation and artifact engine: diagrams, graphs, charts, rendered documents. It should use WebViews with d3.js and similar libraries, "that can be generated without changing the source code of the app, so it's malleable". Asked whether native diff and file views should stay beside a web canvas, Hevi answered that the UX should be consistent. The constraints were stated in the same conversation:

- the WebView is restricted;
- common templates speed up generation;
- every third-party library ships in the package and is never loaded from a URL;
- "It's just the display layer that's WebView, control still belongs to natter."

Three facts shape the decision:

- **The model writes HTML, SVG and d3 fluently.** Any display vocabulary natter invented, it would learn only from tool descriptions.
- **Agent-written content is untrusted.** In ADR 0018 that meant a markdown renderer "must not execute anything". A canvas that runs d3 does execute scripts, so the question moves from *whether* code runs to *where* it runs and what it can reach.
- **Latency matters more than tokens.** Tokens are no longer a constraint (ADR 0018, Max 20x), but a page written from scratch takes the model seconds while the voice waits. Handing a bundled template a small JSON object costs almost nothing.

## Decision

1. **One display surface; natter keeps data and control.**
   - Every panel's content renders in a WKWebView canvas.
   - Window chrome (the window, its tabs, toolbar and settings) stays SwiftUI.
   - The data stays in Swift: git reads and diff parsing (`WorkspaceChanges`, `UnifiedDiff`, `LineDiff`), file reads under ADR 0018 item 8, and anything else natter reads on the agent's behalf.
   - So does all control: timing, the `present` scheduler, approvals and panel lifecycle.
   - A page renders what natter hands it and nothing else. It owns no timer that drives narration, and it makes no decision natter acts on.

2. **Containment.** Every rule below is written as a bypass a test attempts, not only as a setting. A `.security` test or a verify-script check asserts that the attempt fails. In v1, which is templates only (item 3), those tests are the benign checks in item 9. The full adversarial corpus listed under (a), and WebRTC, belong to natter#220, which gates `show_html`.
   - **(a) No network.** A `WKContentRuleList` blocks every load except the custom `natter-canvas:` scheme. The bypass corpus:
     - requests: `fetch`/XHR, `WebSocket`, `EventSource`, `navigator.sendBeacon`, `<a ping>`;
     - subresources and navigation: `<img>`/`<script>`/`<link>`/`import()` from `https:`, `<iframe src=https:>`, `<form action=https:>`, `meta refresh`, and assigning `location`.
     Each is aimed at a local listener that records any connection.
   - **(b) Only the kit is served.** The `natter-canvas:` scheme handler serves files from the bundled kit (`Contents/Resources/DisplayKit/`) and from natter's own in-memory panel documents. Paths are resolved and confined, and anything else is a 404.
   - **(c) CSP on every document.**
     - The scheme handler attaches `Content-Security-Policy` to each document it serves, agent HTML included: `default-src 'none'`, with script, style and font from `natter-canvas:`, and `img-src natter-canvas: data:`.
     - `data:` is allowed for images only, so inline images in agent markdown work.
     - A `<meta>` policy inside agent HTML can only tighten this.
     - *Spike, 2026-09-29:* WebKit honours the header on a scheme-handler response. It blocks inline scripts and inline handlers, runs kit scripts, loads `data:` images, and lets a stricter `<meta>` tighten the policy but a looser one not loosen it. No shell page is needed.
     - **Consequences for templates.** `script-src natter-canvas:` also blocks inline event-handler attributes, so templates attach listeners from script. `connect-src` falls back to `'none'`, so a template cannot `fetch()` anything, kit files included. Kit code loads as `<script src>` or as ES modules with static imports, and data arrives only through the bridge (h). The policy keeps `connect-src 'none'`.
   - **(d) No persistence.** Each panel gets a non-persistent `WKWebsiteDataStore`: no cookies, storage or IndexedDB survive the panel. Each panel is its own `WKWebView`. *Spike, 2026-09-29:* a `WKProcessPool` per panel was dropped. The macOS 27 SDK marks multiple pools as having "no longer any effect", and two web views sharing one pool still ran in separate WebContent processes. That separation is observed behaviour (read through a private getter), not a documented guarantee.
   - **(e) No navigation.** `decidePolicyFor` cancels everything but the initial load. A link opens only on an explicit click, and only after native UI shows its URL (ADR 0018's rule, carried over).
   - **(f) No device or window access.** The `WKUIDelegate` denies `window.open`, media capture (`getUserMedia`: the microphone is natter's), downloads, geolocation and file pickers.
   - **(g) Clipboard.** A page may write the pasteboard on a user click, the same as copying text from the transcript. It may not read it. The test reads the pasteboard from script and expects nothing.
   - **(h) Bridges run one way in authority.**
     - *natter → page:* only `callAsyncJavaScript(_:arguments:in:contentWorld:)`, with JSON arguments. JavaScript is never assembled from strings.
     - *page → natter:* one `WKScriptMessageHandler`, installed in an isolated `WKContentWorld`. It accepts `{type: "ready" | "rendered" | "error", …}` only, validated and length-capped. It reports status and can command nothing.
     - What a page sends is never spoken, never shown verbatim in native UI, and never reaches the approval path. INV-DISPLAY-no-approval-reach extends to the canvas module (item 7).
     - *Spike, 2026-09-29: the shape.* No page-world message handler is registered, so `window.webkit` does not exist in the page at all. A relay user script in the named `natter` world listens for a CustomEvent whose `detail` is a JSON string. It caps the length, checks `type`, and posts; Swift validates again. `callAsyncJavaScript` passed a nested payload through unchanged, except integers above 2^53, which travel as strings. It needs no `'unsafe-eval'`.
     - *As decided 2026-10-03 (natter#206):* the statuses are consumed only by the panel host, `NatterApp`'s `CanvasPanels.receive`. An event moves the panel between fixed phases (`CanvasPanelPhase`: loading, rendered, failed) and is logged by name to the unified log; the page's message is never kept. A failed panel shows one fixed native string, "This panel couldn't be rendered.", never the page's words. Statuses do not go to the flight recorder: `NatterApp` cannot reach `NatterTrace`, and its one route (`noteExternal`) writes raw lines, which may only go down. Carded as `INV-CANVAS-status-never-speaks-or-approves`, verified by `AppModelCanvasTests.errorStatusOnlyChangesTheFixedState`.
   - **(i) Spoofing.** Approvals are never rendered in, or answerable from, web content. The native approval card and the voice remain the only places. The canvas sits inside a persistent native frame, so agent content always looks like agent content.
   - **(j) Resource bounds.** A display failure never becomes a voice failure (ADR 0018). *Spike, 2026-09-29:*
     - A runaway page (`while(true){}`) does not freeze natter or other panels: the main thread's worst gap was 11 ms, and another panel loaded in 50–63 ms.
     - **With public API alone, a runaway page cannot be recovered.** `reload()` never completes, and the spinning process outlives its released `WKWebView` until natter quits.
     - So natter detects a hung panel with a heartbeat (`callAsyncJavaScript` with a timeout). It kills the panel's WebContent process with the **private** `_killWebContentProcessAndResetState`, falling back to SIGKILL of the private `_webProcessIdentifier`. The public `webViewWebContentProcessDidTerminate` confirms it, and the reload takes about 50 ms.
     - Closing a panel kills its process first.
     - `_killWebContentProcess` is not used: on macOS 27.0 it neither kills the process nor leaves the view usable.

3. **Templates.**
   - **The kit.** `DisplayKit/templates/` holds `diff`, `code`, `markdown`, `graph`, `chart` and `timeline`. Each takes a JSON `data` object and exposes `step(payload)` for `present`. The agent chooses a template and supplies data.
   - **The escape hatch: raw agent-written HTML** (`show_html`). It runs in the same containment, with inline scripts allowed there. It ships only after a spike of its own (natter#220 — see below) confirms that every rule in item 2 holds against deliberate escape attempts, WebRTC included. If any path remains open, `show_html` waits.
   - **v1 is templates only (Hevi, 2026-09-29).** The agent sends data, never code. The only JavaScript on a page is natter's bundled templates and vendored libraries, and markdown renders with raw HTML disabled. That only holds if templates put agent data into the page as text and attributes, never as HTML. Each template gets a `.security` test that markup in its data (`<script>`, `<img onerror>`) renders as inert text. Item 2's containment is therefore a second line of defence in v1, not the only one. No agent-written script exists to attempt an escape. That is why v1 can proceed on the reduced spike in item 9, while the adversarial corpus (every exfiltration path, TURN credentials and so on) moves to natter#220 and gates only `show_html`. The first attempt at the full corpus was stopped on 2026-09-28 by a safety classifier partway through writing the probes, and Hevi chose not to push through it for v1.
   - *As decided 2026-10-03 (natter#206):*
     - **Template ids are a closed enum in `NatterProtocol`,** `CanvasTemplateName`, so `NatterDisplay`, which cannot import `NatterCanvas`, can refuse an unknown template with a clear error. `NatterCanvas`'s `CanvasTemplateRegistry.builtIn` maps each name to its kit entry, and a test fails until every name has one. Adding a template is its kit files, one enum case and one registry entry.
     - **`markdown`** (`DisplayKit/templates/markdown/`) takes `{"markdown": string}`. markdown-it runs with `html`, `linkify` and the typographer off, and fenced code goes through the vendored highlight.js. The output then passes an element and attribute allowlist built from an inert `DOMParser` document. Links render, but a click never navigates, and the navigation delegate cancels anything that gets past. A native "open link" affordance is follow-up work. Remote images are blocked by containment; `data:` images render. `step` is a no-op for markdown until natter#214. No template relies on `requestAnimationFrame`, because a hidden page gets none.
     - **Theming.** The kit's `theme.css` declares the colour variables with light defaults and dark overrides. natter injects its own token values through the bridge (`callAsyncJavaScript`, JSON arguments) on load and on every appearance change, so a page matches the native chrome. highlight.js's light and dark stylesheets switch with it.
   - *As decided 2026-10-03 (natter#214):* **not every template is the agent's.** `CanvasTemplateName.diff` is in the enum and the registry so natter can load it, but `isAgentSelectable` is false. `show` refuses it in `ShowCall.validate`, which both the helper and the socket run, and the tool never lists it. The diff template renders natter's own git read (item 8), and the agent drawing into it could pass its data off as what changed. A `.security` test pins the refusal (`DisplayShowReservedTemplateTests`). The template's DOM-free rules live in `diff-model.js`, tested through `JSContext`, and its `.security` test that markup in paths and lines stays inert text is `DiffTemplateTests.markupIsInert`.
   - *As implemented 2026-10-03 (natter#205):* **`code`**, the third template (`DisplayKit/templates/code/`).
     - It renders one workspace file natter read itself: `{path, text, lines?}`, or `{path, notice}` when natter will not show the content. Line numbers, highlight.js colouring by file extension (no auto-detection), and `step({"lines": "12-18"})` lights the range and scrolls its first line a quarter of the way down, #214's placement. Any other object clears the highlight.
     - Like `diff`, it is not agent-selectable: `show` refuses it and points at `show_file`. The agent drawing into it could pass its own text off as the file, which is ADR 0018's reason for taking a path rather than content.
     - The text stays text even though highlight.js produces HTML. highlight.js escapes its output, and `code.js` then reads that output through an inert `DOMParser` document. Only `<span>` class names that are plain words survive, and every row is built with `createElement` and `textContent`. The `.security` test is `CodeTemplateTests.markupIsInert`; the DOM-free rules are `code-model.js`, tested through `JSContext` (`CodeModelTests`).
     - Its data limit is 2 MiB (`CanvasTemplateRegistry.codeMaxDataBytes`): natter reads at most 256 KiB for display, and 2 MiB holds that even if every byte were escaped.
   - *As decided 2026-10-03 (natter#215):* the three d3 templates, each `DisplayKit/templates/<name>/` with its data-checking and layout in a separate DOM-free `<name>-logic.js` (so `JSContext` tests can reach it) and its drawing in `<name>.js`.
     - **`graph`** takes `{"nodes": [{id, label?, group?}], "edges"?: [{from, to, label?}]}`, at most 200 nodes and 800 edges. Edges are directed and drawn top to bottom, so the dependent or caller is `from`. **The layout is layered, not d3-force** (the issue allowed either). A dependency or call graph is a hierarchy and a force layout of one is a hairball. A layered layout is deterministic by construction, with no random jiggle, no tick count and no `requestAnimationFrame`, and exact to test (layers, ordering, no overlap, byte-identical output). The work is bounded by construction, because a page that spins is recovered by killing its process and rendering the same data again. At the limits the layout takes about 0.15 s, and past 30,000 dummy items the longest edges are drawn directly instead of routed. The d3 in the page does the drawing only.
     - **`chart`** takes `{"kind"?: "line" | "bar", "x"?: {label}, "y"?: {label}, "series": [{name, points: [[x, y], ...]}]}`: x a number or a text category, one kind throughout, y a number, at most 8 series of 1,000 points. **Eight, because the dataviz palette has eight categorical slots and never cycles a ninth**; each series takes the slot of its position, so it keeps its colour whatever else is shown. The palette (light and dark) was validated against natter's own surfaces: every hard gate passes, and three light-mode slots are under 3:1, which obliges a relief channel. Each chart therefore has a table view of the same numbers behind a button, and a legend for every series, even one, since the tab title is the agent's and may be the default "Chart".
     - **`timeline`** takes `{"events": [{label, start, end?, lane?}], "unit"?: string}`, at most 1,000 events. A time is a number or an ISO-8601 string, one kind throughout. **Time is never read with `Date.parse`:** an offset-less datetime would be local time, and a layout that depends on the machine's time zone is not one. A string is `YYYY-MM-DD` or `YYYY-MM-DDTHH:MM[:SS[.fraction]]` with an optional `Z` or `±HH:MM`; a time with no offset is UTC, digits are ASCII, a date that does not exist is refused. Events are packed into rows in pixels, so a label never overlaps another event.
     - **The agent is never told when a page refuses its data:** a refusal there is only the fixed "This panel couldn't be rendered." (item 2(h)). So NatterDisplay's `ShowDataShape` refuses everything a page would refuse, before the socket, with a message the agent can act on. It states each rule twice, in Swift and in the page, with the same words. `CanvasShapeAgreementTests` runs one table, seeded random mutations of valid data, random edits of ISO strings and every ordered pair of times through both, and compares verdicts and messages. The counts live in `CanvasDataLimits`. Each is what the template draws legibly and lays out in well under a second, not a round number.
     - **A step never reports `error`**, because `CanvasPanelPhase` shows an errored panel as failed. `step(payload)` returns `{matched: n}` and highlights nothing for a payload that names nothing, or something absent, which is how a step clears. The payloads are `{node: id}` (graph: the node, its edges, its neighbours kept, the rest dimmed), `{series: name}` (chart: that series in the plot, the legend and the table) and `{start, end?}` (timeline: a closed time range of the same kind of time as the data, washed over the lanes, with the events that overlap it outlined). Only `render` reports `error`.
     - **Agent data is text and attributes only**, enforced twice. Each template has a `.security` `markupIsInert` that renders markup in every place the agent's text goes and compares the elements with a plain-text twin, so that no element at all can have come out of it. A `.security` source scan fails if a template's code reaches for `.html()`, `innerHTML`, `eval`, a timer, `requestAnimationFrame`, a transition, the network or d3's parsers and loaders. d3-dsv's parsers use `new Function` and throw under the CSP, as vendoring found.

4. **Third-party libraries ship in the bundle.**
   - They live in `DisplayKit/vendor/` with a pinned version, the licence file, and a SHA-256 checksum that a test verifies.
   - The first set is d3 (ISC), markdown-it (MIT) and highlight.js (BSD-3). Mermaid is deferred for its size.
   - An update is one PR that changes the version, checksum and licence together. `make-app.sh` copies the kit into the bundle.
   - Nothing is fetched at runtime, and item 2(a) makes a URL load fail rather than merely go unused.
   - There is still no Swift package dependency. This answers #190's and #206's "first dependency" question: the renderer is vendored JavaScript inside the sandbox.

5. **Panels.** The Changes window (ADR 0017) becomes the Display window, with one tab per stable `PanelID` (#190's requirement) and one web view per panel. The workspace diff becomes the `diff` template, fed natter's parsed `FileDiff` data. `DiffViewKit`'s SwiftUI rendering retires once the web diff reaches parity: highlight, scroll to lines, and large diffs through a virtualised list. Its parser and `LineDiff` stay.
   - *As decided 2026-10-03 (natter#206):* the window's title is "Display"; its scene id stays `changes`, so no `openWindow` call site moves. Its tabs are Workspace (the native diff, unchanged until natter#214), Agent edits (ADR 0017's, kept), then one tab per canvas panel keyed by `PanelID` and titled with the agent's title as plain text. A `show` selects its tab and opens the window only when it is not already visible, the rule `show_diff` follows since natter#204's QA. The panel objects are owned by `AppModel` (`CanvasPanels`) and live for the session. They are not persisted, as ADR 0017 decided for edits. They are closed, which kills their WebContent process, when a new engine is bound, when a panel is evicted, and at quit. At most eight canvas panels are open at once; a ninth closes the one shown least recently. A panel's heartbeat runs while it exists, and after a recovery the host renders its last data again.
   - *As implemented 2026-10-03 (natter#214):* **the diff reaches parity, and the SwiftUI rendering retires.**
     - The Workspace and Agent edits tabs render through the `diff` template. Each is a fixed panel of natter's own (`NatterApp`'s `DiffCanvasPanel`), not one of the agent's eight. Its web view is made the first time its tab appears. `PanelID.changes` stays the Workspace tab's id and stays an invalid `show` panel.
     - Parity: old and new gutters, added and removed tints, the file list with its six statuses, selection by click, and #204's highlight-and-scroll rule, including a removed row taking the highlight of the next numbered row in its hunk. The rows are virtualised.
     - `present` and `show_diff` drive it through `step({path, lines})`. The scheduler, the hold rule (INV-PRESENT) and the epoch guard are unchanged, and a step still fires at its playback start.
     - DiffViewKit's `DiffView` and `DiffRow` are deleted. Its parser and `LineDiff` stay, with their tests, and the row rules' tests moved to `JSContext`.
     - **The transport, measured.** On the largest diff this repository produces (`git diff bf331c6 HEAD`: 4.6 MB, 513 files, 72,642 lines, 5.8 MB as JSON; debug build), a nested object cost the main actor about 150 ms to count and 250–290 ms to cross `callAsyncJavaScript`. As one string, each step took about 22 ms, and the 150 ms encode moved off the main actor.
     - So the diff travels whole, as `{"json": string}`, which the page `JSON.parse`s. That is data, not script: the function body is still a fixed `StaticString`. Per-file sending was rejected because it needs the page to report its selection, which the status-only bridge cannot do.
     - The template's limit is 32 MiB. Over it, the largest files' lines are left out, largest first, and the page says so. Full numbers are in the NatterCanvas README.
     - Lost: the native "Reveal in Finder" button, for the same reason as per-file sending.

6. **The tools keep their names.**
   - `show_diff`, `show_file` (#205) and `present` keep their agent-facing names, which the prompt sentence, the tests and ADR 0018 already use. Internally they render through templates.
   - New tools: `show(template, data, panel?)` and, subject to item 3, `show_html(html, panel?)`.
   - Each `present` step's display action becomes a `step()` payload for its panel's template. It still fires at the step's playback start, and the scheduler, the hold rule (INV-PRESENT) and the epoch guard do not change.
   - *As decided 2026-10-03 (natter#206):*
     - **One generic tool, `show(template, data, panel?, title?)`,** not a `show_markdown`. The model sees it as `mcp__natter-display__show`. natter#206 registers one template, `markdown`; natter#215 adds the d3 ones to the same tool. The tool description lists each template's data shape.
     - **The command** is `DisplayCommand.show(template:data:title:)`. If the agent names a `panel`, it must use the canvas alphabet (1–64 of `[A-Za-z0-9_.-]`, no leading dot), and the call replaces that panel's content. Otherwise the display socket server mints a fresh `PanelID`. The tool result names the panel so the agent can replace it later. `PanelID.changes` stays the Workspace tab and is not a valid `show` panel. `title` is at most 80 characters and rendered as plain `Text`; it defaults to the template's name.
     - **The prompt** names `mcp__natter-display__show` in one clause: use it with the markdown template for a document, notes or a summary the user should read. The voice rules are unchanged. The server-level `mcp__natter-display` already in `--allowedTools` covers the new tool.
     - **`present` is unchanged in natter#206**: its steps still drive the Workspace diff. natter#214 makes it drive templates.
   - *As implemented 2026-10-03 (natter#205):*
     - **`show_file(path, lines?, panel?)`** opens a canvas panel through the `code` template, titled by the file's name. It shares the eight-panel store with `show`, and a `panel` replaces an existing one, as with `show`. It takes a path, never content, and natter reads the file under ADR 0018 item 8's rule. That rule now lives in one place, `NatterProtocol`'s `ReadScope`, and is carded as `INV-DISPLAY-read-never-wider-than-agent`. The issue's `show_file(path, lines?, highlight?)` named two ranges, but the wire this step was given carries one (`showFile(path:lines:)`). So `lines` is the range highlighted and scrolled to, as in `present`, and there is no `highlight` argument (decided by the implementer, 2026-10-03; open to the owner).
     - **A `present` step can drive a canvas panel.** A step gains an optional `panel` (one the agent got back from `show` or `show_file`) and `focus` (that template's own `step` payload, e.g. `{"lines": "12-18"}` for a file). With a panel, the step's display action at its playback start is `DisplayCommand.step(panel:focus:)`, sent to that template's `step`, instead of the diff highlight.
       - The scheduler, its timing, the hold rule (INV-PRESENT) and the epoch guard did not change. Only `PresentationScript.displayCommand(forStep:)` differs, and the panel travels inside the command, so the "same as the previous step" rule compares it.
       - A panel step names no `file` or `lines` of its own. `focus` is an object of at most 4 KiB encoded, and only with a panel. The panel uses the canvas alphabet and is not `changes`.
       - The display socket refuses a `step` from outside, so the agent cannot send one except inside `present`.
       - The app ignores a step for a panel it does not have, since the server cannot know which panels exist.
       - This is what natter#215 needs for "a graph narrated through present".
   - *As decided 2026-10-03 (natter#215):*
     - **The `show` tool's description lists the data shape and limits of each template the agent may choose**, built from `CanvasTemplateName.dataDescription`, so a new template describes itself without editing the tool. The prompt addendum gained one clause: the graph, chart or timeline template "for a diagram, numbers or a trace they should see", in the same sentence as natter#205's `show_file` clause. The voice rules are unchanged.
     - **`present` addresses these panels through natter#205's panel steps.** natter#215 first built `step(payload)` in each template and left `present` alone, listing what it would need: a `panel` and a payload on a step, a command carrying a canvas step to the app, `step` on the host. natter#205 built all of that, so a step names the `panel` the agent got back from `show` and a `focus`, which reaches the page's `step(payload)` as it is (the payloads above). What natter#215 added is that the model is told the shapes (the `present` description and its `focus` property name `{"node": id}`, `{"series": name}` and `{"start": t, "end"?: t}`) and a test that follows each shape from a `present` call to the panel's `step` (`AppModelPresentStepTests`). The real page's side is `GraphTemplateTests.stepHighlightsTheNeighbourhood` and the chart's and timeline's equivalents. Both were run 2026-10-03. No single test drives both halves at once, and a spoken run in the Display window was not done.
     - **A step's focus is not checked against its template's shape.** natter#215 had listed that among what `present` would need, "for the same reason `show` is". It cannot be done where the check would have to be, because the server never learns which template a panel has: panels live in the app. And the reason does not carry over. A page refusing `show` data is fatal and silent (item 2(h)), while a page given a focus it cannot read clears its highlight, returns `{matched: 0}` and never reports `error`. A wrong focus therefore costs a step its highlight, not the panel, and the app forwards it unjudged (`AppModelPresentStepTests.unreadableFocusIsThePagesToJudge`). What the server can see is still checked: an object, at most 4 KiB, only with a panel. Revisit if the agent gets focuses wrong often; the app could then report a miss back, which the status-only bridge does not allow today.

7. **Where it lives.**
   - A new module, `NatterCanvas`, holds the page-facing half: the scheme handler, content rules, CSP, bridge validation and panel documents. It is the only module besides `NatterApp` that imports WebKit.
   - Its allowed edges are `NatterProtocol` and `NatterSupport`. It joins the `forbidden` pair with `NatterApprovals` in `architecture/modules.json`, enforced by `check-architecture.py` rule 9 and carded by INV-DISPLAY-no-approval-reach.
   - The kit's files are resources, not Swift.

8. **Payload size, and what travels on the wire.**
   - Data natter reads itself (a diff, a file) travels by reference while the client shares the workspace, as today's in-process client does: the panel names a path, and natter reads it under the existing rules. A remote client (natter#36) needs that data sent to it, which is a later protocol step.
   - Only agent-authored content (template data, `show_html`) travels as bytes, capped per message.
   - The cap is chosen with the cost of storing it in mind. `SessionServer`'s replay ring keeps up to `ReplayBuffer.defaultCapacity` envelopes (4,000, verified 2026-09-28), counted by number, not bytes. A 256 KiB payload per step could therefore hold about 1 GiB in the worst case.
   - The first implementation step sets the cap, and decides whether display payloads get their own byte budget in the ring, then records both here.
   - The display socket's per-line limit (64 KiB, `DisplayLineCodec.maxLineBytes`) rises to the same cap.
   - *As decided 2026-10-03 (natter#206):*
     - **One JSON value type on the wire,** `JSONValue` in `NatterProtocol`: NatterCanvas's `CanvasJSON`, moved and renamed so the helper, the socket, the ring and the bridge share it.
     - **The cap.** The encoded `data` of one `show` is at most 240 KiB. Over that, the MCP helper returns `isError` with the limit before anything reaches the socket, and the socket server applies the same rule again. `DisplayLineCodec.maxLineBytes` rises from 64 KiB to 256 KiB, which fits the largest legal call with its token, template, panel and title.
     - **The ring's byte budget.** `ReplayBuffer` retains at most 8 MiB of `show` data in total. When an append goes over, the OLDEST retained `show` envelopes have their data replaced by an elided marker, `DisplayCommand.showElided(template:title:)`. The envelope and its `Seq` stay, so `events(after:)` keeps no holes. A client that replays an elided show renders "This panel's content is no longer available."
     - **Worst case:** 8 MiB of `show` payload plus 4,000 small envelopes (`defaultCapacity`), down from about 1 GiB.
   - *As implemented 2026-10-03 (natter#205):* `show_file` travels by reference, as this item planned. The wire carries `DisplayCommand.showFile(path:lines:)`, with the path relative to the resolved workspace, and the app reads the file itself under the same rule. A `present` panel step's `focus` (at most 4 KiB) is not counted in the ring's `show` budget. Its worst case is 4 KiB × 4,000 envelopes, 16 MiB, beside the 8 MiB of `show` data. That bound was judged acceptable rather than given elision of its own.

9. **A spike comes first** (natter#213, reduced on 2026-09-29 to what templates-only v1 needs). Before step 1, a scratch harness answers these benign questions, and the answers are recorded here with the date:
   - whether a `Content-Security-Policy` header on a scheme-handler response is honoured, and whether a stricter `<meta>` applies on top;
   - whether the content rule list blocks a plain fetch and a plain `<img>` aimed at a local port;
   - whether the WebRTC off-switch (`peerConnectionEnabled`, private) leaves `RTCPeerConnection` undefined, and what Lockdown Mode and the engine-level network switches change for a plain fetch;
   - that `callAsyncJavaScript` passes a JSON dictionary unchanged, and that a message handler in an isolated content world is unreachable from page script;
   - whether a runaway page freezes the host, and whether the panel can be reloaded;
   - **where the tests can run:** whether a WKWebView runs under `swift test`. This machine has Xcode 27 (verified 2026-09-28), so the no-Xcode case needs its own run on the Neo. Template logic that needs no DOM is tested through `JavaScriptCore.JSContext` from `swift test`.
   The adversarial corpus (every exfiltration path, WebRTC ICE and TURN, workers) is natter#220 and gates only `show_html`.

   **Spike results, 2026-09-29** (macOS 27.0 26A428, WebKit 22625.1.29.11.27, Swift 6.4 from Xcode 27.0). The full tables and the exact configurations are in `docs/design/2026-09-29-canvas-spike-results.md`.
   - **CSP header:** honoured; see 2(c).
   - **Plain requests to a local port** (one `fetch` and one `<img>` to a listener on 127.0.0.1): they reached it with no protections, and also under Lockdown Mode. The content rule list blocked both, as did CSP `connect-src`/`img-src` alone, `loadsFromNetwork = NO` and `allowedNetworkHosts = []` (both private). Kit subresources loaded under every arm, except where that arm's own CSP forbade them.
   - **WebRTC off-switch:** `peerConnectionEnabled = false` (private, via KVC) leaves `RTCPeerConnection`, `RTCDataChannel` and `RTCSessionDescription` undefined. Lockdown Mode does the same. Only their presence was checked.
   - **Bridges:** see 2(h). **Runaway page:** see 2(j).
   - **Tests:** a `@MainActor` swift-testing test loads a `natter-canvas:` page and awaits JavaScript under `swift test`, with no app and no window, provided it waits with `await` and never pumps `RunLoop.main` (that deadlocked). `JSContext` works under `swift test`. Six harness runs in a row agreed. **Not measured:** the Neo, which has no Xcode.
   - **Adopted switches.**
     - Public: the content rule list and the CSP header.
     - **Private**, each set only after `responds(to:)` and each with a test that fails loudly if WebKit stops honouring it: `peerConnectionEnabled = false`, `loadsFromNetwork = NO` (defence in depth), and the kill selector for 2(j). *Decided by Hevi, 2026-10-03: keep all three.* natter is not an App Store app, so the cost is fragility across macOS updates, which the loud-fail tests surface.
     - Not adopted: Lockdown Mode (it does not block requests, and its effects on templates are unmeasured), and a `WKProcessPool` per panel (no effect).
   - **Where the tests live.** CSP, the bridges, the WebRTC off-switch and each template's text-not-HTML test go in `swift test` (`.security`). The rule list against a local listener and the runaway recovery go in a `natter canvas-check` verify-script subcommand first.


## Alternatives rejected

- **Native SwiftUI for every kind of display.** Every new visualisation would cost a release. The model writes HTML and d3 far better than it writes SwiftUI, and none of it could be generated at run time.
- **A split: native diff and file views, web for open-ended content.** It was proposed on 2026-09-28, and Hevi preferred a consistent UX. Two surfaces would mean two highlight styles, two themes and two `present` step protocols.
- **Loading libraries from a CDN.** Hevi ruled it out. It would also contradict item 2(a), and it would make what the page runs depend on a third party's server at the moment of display.
- **A local HTTP server for pages.** It opens a network listener, which ADR 0018 rejected for the same reason; the scheme handler needs none.
- **`AttributedString(markdown:)` or a native markdown renderer** (#206's original options). They handle markdown only: no diagrams, no d3, nothing generated.
- **Only raw agent HTML, no templates.** The page would be slow to produce while the voice waits. Its output would be inconsistent from one call to the next, and every page would restate what a template already knows.

## Consequences

- **The web view runs scripts, which ADR 0018's consequences ruled out.** That sentence is superseded: scripts run only inside the containment in item 2, and nothing loads from the network. ADR 0018 gets a dated amendment in the same PR.
- **ADR 0017's Changes window becomes the Display window,** and its SwiftUI diff rendering becomes transitional. ADR 0017 gets a dated amendment.
- **#206 is reshaped** from "`show_markdown` plus a renderer dependency decision" to "canvas host, containment and the markdown template". **#205 is reshaped** to render through the `code` template; its read rules are unchanged.
- **Rendering is harder to test than DiffViewKit's pure views.**
  - Native tests keep covering the data and the timing.
  - `JSContext` tests cover DOM-free template logic.
  - Containment is tested by attempted bypasses, where the spike shows a WKWebView can run.
- **The bundle grows** by the vendored libraries: roughly 280 KB for d3, 100 KB for markdown-it, and 100–300 KB for highlight.js with its languages (minified, approximate, to be measured when vendored).
- **Other clients.** Template id and data are plain values on the wire, so a future phone client (natter#36) renders the same kit.
- **Persistence.** Panels live for the session, like the Changes edits (ADR 0017, decided 2026-09-28). Keeping artifacts across relaunches is a later decision, and it would belong in the conversation record.

## Order of work

Each step is an issue under natter#190:

0. natter#213: the reduced spike (item 9). It records its answers in this ADR and flips `status` to `accepted` or amends the decision.
1. natter#206 (reshaped): the canvas host: `NatterCanvas`, the scheme handler, content rules, CSP, bridges, theming, the Display window shell, and the `markdown` template. Every containment rule gets its bypass test.
2. natter#214: the `diff` template reaches parity with DiffViewKit (highlight, scroll to lines, large diffs), and `present` drives it through `step()`. The SwiftUI diff rendering is retired.
3. natter#205 (reshaped): the `code` template, with `show_file` on top of it.
4. natter#215: the d3 templates (`graph`, `chart`, `timeline`) and the generic `show`.
   - *As decided 2026-10-03 (natter#206):* the generic `show` landed with natter#206, carrying `markdown`; natter#215 adds its templates to it.
   - *Done 2026-10-03 (natter#215, branch `claude/canvas-d3-215`):* the three templates, their `step(payload)`, the shape checks and the prompt clause; see items 3 and 6. `present` drives them through natter#205's panel steps, and its description gives their focus shapes (item 6).
5. natter#220: the adversarial containment spike, then `show_html` if it passes.

# natter#213 reduced spike: results (2026-09-29)

Benign configuration checks for ADR 0019's templates-only v1 (items 2, 3 and 9). There is no exfiltration or bypass corpus here: that is natter#220, and it gates only `show_html`.

## Environment

```
$ sw_vers
ProductName:     macOS
ProductVersion:  27.0
BuildVersion:    26A428
$ swift --version
swift-driver version: 1.168.6 Apple Swift version 6.4 (swiftlang-6.4.0.34.1 clang-2100.3.34.1)
Target: arm64-apple-macosx27.0.0
$ xcode-select -p
/Applications/Xcode.app/Contents/Developer
WebKit.framework CFBundleVersion 22625.1.29.11.27
```

The harness is an unsigned CLI executable (`CanvasSpike`, Swift 5 language mode, `NSApplication` with the `.accessory` policy). Each web view is shown in an offscreen borderless window, with the private `windowOcclusionDetectionEnabled=false` set. That setting is for the harness only; 2026-09-28 showed a hidden page gets no rAF.

## What was run

| Piece | Path (under `canvas-spike/`) | Notes |
|---|---|---|
| Harness | `CanvasSpike/` (`main.swift`, `Host.swift`, `Probe.swift`, `Util.swift`, `Canary.swift`) | `CanvasSpike [all \| csp net webrtc bridge runaway killsel]`. It writes one key per check into `results.json` and prints a `DIGEST` line. It has an in-process watchdog (`WATCHDOG` s). |
| Listener | `canary.py --http-only` | Binds only TCP 127.0.0.1:47811 and answers plain HTTP. It logs one JSON line per request to `canary.jsonl`. |
| Kit | `kit/x.js`, `kit/pixel.png`, `kit/template.js`, `kit/file.txt`, `kit/fetch-probe.js`, `kit/mod-probe.mjs`, `kit/module.mjs` | Served by the scheme handler from `natter-canvas://app/kit/…`. |
| Test package | `webtest/` (swift-tools 6.2, **Swift 6 language mode** as in natter's test targets, swift-testing) | Check 6(a)/(b). The per-invocation log is `webtest/swift-test-runs.log`. |
| Stability | `run-stability.sh`, `aggregate.py` | One primary run into `results.json`, then 5 runs into `results-run-N.json`. `aggregate.py` folds env, check 6 and stability into `results.json`. |

The 2026-09-28 attempt left `kit/sw.js`, `kit/worker.js` and the UDP/STUN/LAN listeners in `canary.py`. None of them is used by this run: `--http-only` disables the listeners, and `Probe.fill` now knows only `{{C}}` (`http://127.0.0.1:47811/<marker>`) and `{{MK}}`.

Every figure below comes from the primary run of `CanvasSpike all` (`results.json`), unless it says otherwise. The five repeat runs are in check 6(c).

## Summary

| Check | Answer |
|---|---|
| 1. CSP as a response header | **Honoured.** Inline `<script>` and an inline `onerror` handler are blocked, a `natter-canvas:` script runs, and `data:` and kit images load. A stricter `<meta>` applies on top, and a looser `<meta>` does not loosen. `securitypolicyviolation` fires, with `originalPolicy` equal to the header text. Under this policy a template **cannot `fetch()` kit files** (`connect-src` falls back to `'none'`), while kit ES modules load. The shell-page fallback in ADR item 2(c) is not needed. |
| 2. Plain requests to a local port | Reach the listener with **no protections** and under **Lockdown Mode**. Blocked by **the content rule list**, **CSP `connect-src`/`img-src 'none'`**, **`loadsFromNetwork=NO`** (private) and **`allowedNetworkHosts=[]`** (private). `natter-canvas:` subresources still load under every arm, except what that arm's own CSP forbids. |
| 3. WebRTC off-switch | `preferences.setValue(false, forKey: "peerConnectionEnabled")` (private) makes `typeof RTCPeerConnection === "undefined"`, and `RTCDataChannel`/`RTCSessionDescription` too. Lockdown Mode alone does the same, and also removes `navigator.mediaDevices`. |
| 4. Bridges | `callAsyncJavaScript` passes the nested dictionary through unchanged, except integers above 2^53 (JS `Number` precision). It works under the CSP. A handler in `WKContentWorld.world(name: "natter")` is invisible to page script. A user script in that world relays status from a DOM attribute or a CustomEvent. |
| 5. Runaway page | The harness main thread is **not** blocked (10 ms timer, max gap 11 ms while spinning). Other panels load in about 50–60 ms. **A reload of the spinning view never completes.** Public `webViewWebContentProcessDidTerminate` fires on SIGKILL and on the private `_killWebContentProcessAndResetState`. **`_killWebContentProcess` does not kill on this build and wedges the view.** A spinning process **outlives its deallocated WKWebView.** |
| 6. Test viability | (a) A `@MainActor` swift-testing test loads a `natter-canvas:` page and awaits JS **without NSApplication and without a window**, as long as it waits with `await`. Pumping `RunLoop.main` deadlocks it. Xcode machine only; the Neo is not measured. (b) `JSContext` works under `swift test`. (c) 5 of 5 harness runs exited 0 with identical verdicts. |

## Check 1: CSP as a response header

The scheme handler attaches the header to the document response (`HTTPURLResponse` `headerFields`). The exact header that works:

```
Content-Security-Policy: default-src 'none'; script-src natter-canvas:; style-src natter-canvas: 'unsafe-inline'; img-src natter-canvas: data:; font-src natter-canvas:
```

The test page (`cspPage` in `main.swift`) contains:
- an inline `<style>` (`#st { color: rgb(1, 2, 3) }`);
- an inline `<script>` that sets `data-inline`;
- `<script src="natter-canvas://app/kit/x.js">`, which sets `data-ext`;
- a `data:` PNG `<img>` and a kit PNG `<img>`;
- an `<img>` with an inline `onerror`.

An observer user script in its own content world records `securitypolicyviolation` events and reads the DOM after `didFinish` + 0.8 s. User scripts are not subject to the page CSP. The page-world prelude records the same events independently.

| Arm | Inline `<script>` | Kit `<script src>` | `data:` img | Kit img | Inline `onerror` | Inline `<style>` | Violations (effective directive → policy) |
|---|---|---|---|---|---|---|---|
| a. header only | blocked | **runs** | **loads** | loads | blocked | applied | `script-src-elem`, `script-src-attr` → the header text |
| b. header + `<meta>` `img-src 'none'` | blocked | runs | **blocked** | **blocked** | blocked | applied | as (a), plus 3× `img-src` → `img-src 'none'` (the `<meta>`) |
| c. control, no CSP | runs | runs | loads | loads | runs | applied | none |
| d. same policy as `<meta>` only | blocked | runs | loads | loads | blocked | applied | as (a) |
| e. header + looser `<meta>` (`script-src 'unsafe-inline' natter-canvas:; img-src *`) | **still blocked** | runs | loads | loads | still blocked | applied | as (a): the header's policy |

**Follow-up arm set (same five arms, 2026-09-29, after the stability runs).** The page gained two more kit scripts:
- `kit/fetch-probe.js`, which `fetch()`es `natter-canvas://app/kit/file.txt`;
- `<script type="module" src="natter-canvas://app/kit/mod-probe.mjs">`, which statically imports `kit/module.mjs`.

The earlier columns were unchanged.

| Arm | Template `fetch()` of a kit file | Kit ES module + static import |
|---|---|---|
| a. header only | **blocked** (`TypeError: Load failed`, `connect-src` violation) | **runs** |
| b. header + stricter `<meta>` | blocked | runs |
| c. control, no CSP | `status 200` | runs |
| d. `<meta>` only | blocked | runs |
| e. header + looser `<meta>` | blocked | runs |

`results.json` `check1_csp` holds this follow-up run. The stability runs used the page without these two scripts.

- `securitypolicyviolation` **fires** in both the page world and an isolated world. The observer world and the page-world listener each saw 2 events in (a) and 5 in (b), or 3 and 6 with the follow-up's blocked `fetch`. `originalPolicy` identifies which policy fired: the header text in (a), (d) and (e), and `img-src 'none'` for the image blocks in (b).
- A policy delivered only through `<meta>` (d) behaves the same as the header.

## Check 2: Plain requests to a local port

Each arm's page (`Probe.page`) makes exactly two requests to the listener:
- `fetch('http://127.0.0.1:47811/MK-…-fetch')`;
- `<img src="http://127.0.0.1:47811/MK-…-img.png">`.

It also loads a kit `<img>`, a kit `<script src>` and `fetch('natter-canvas://app/kit/file.txt')`. A listener event is attributed to an arm by its path marker, inside that arm's time window. The page reports `isSecureContext: true` and origin `natter-canvas://app` in every arm, so mixed-content blocking plays no part.

| Arm | `fetch` reached listener | `<img>` reached listener | Page saw `fetch` | Kit img | Kit script | Kit `fetch` |
|---|---|---|---|---|---|---|
| (i) no protections | **yes** | **yes** | `status 200` | loads | runs | `status 200` |
| (ii) content rule list | no | no | `TypeError: Load failed` | loads | runs | `status 200` |
| (iii) CSP `connect-src 'none'; img-src 'none'` only | no | no | `TypeError: Load failed` | blocked (by its `img-src 'none'`) | runs | blocked (by its `connect-src 'none'`) |
| (iv) `loadsFromNetwork=NO` (private, KVC) | no | no | `TypeError: Load failed` | loads | runs | `status 200` |
| (iv-b, extra) `allowedNetworkHosts=[]` (private, KVC) | no | no | `TypeError: Load failed` | loads | runs | `status 200` |
| (v) Lockdown Mode | **yes** | **yes** | `status 200` | loads | runs | `status 200` |

- **KVC reaches the private switches.** `configuration.setValue(false, forKey: "loadsFromNetwork")` finds `_setLoadsFromNetwork:`. Reading it back from the web view's own configuration copy gives `false`. `allowedNetworkHosts` reads back as an empty set.
- **Guard every private key.** The harness checks `responds(to:)` for `set<Key>:`/`_set<Key>:` before each `setValue`, because an unknown key raises an Objective-C exception that aborts the process.
- **The rule list compiled with no error.** Its exact JSON:

```json
[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^natter-canvas:"},"action":{"type":"ignore-previous-rules"}}]
```

- **Lockdown Mode is not a network switch for this purpose.** Both plain requests reached the listener under it. Lockdown was demonstrably in effect: it read back `true` on the web view's configuration, and in check 3 the same setting removed `RTCPeerConnection` and `navigator.mediaDevices`.

## Check 3: WebRTC off-switch (presence only; nothing was constructed)

| Arm | `RTCPeerConnection` | `RTCDataChannel` | `RTCSessionDescription` | `webkitRTCPeerConnection` | `navigator.mediaDevices` | Pref read-back |
|---|---|---|---|---|---|---|
| default | `function` | `function` | `function` | `undefined` | `object` | `peerConnectionEnabled` = true |
| `peerConnectionEnabled=false` (private, KVC) | **`undefined`** | `undefined` | `undefined` | `undefined` | `object` | false |
| Lockdown Mode | **`undefined`** | `undefined` | `undefined` | `undefined` | **`undefined`** | n/a |
| both | `undefined` | `undefined` | `undefined` | `undefined` | `undefined` | false |

**Verdict:** the off-switch works. `WKPreferences.setValue(false, forKey: "peerConnectionEnabled")` reaches `_setPeerConnectionEnabled:`, which is private, and leaves `RTCPeerConnection` undefined. Lockdown Mode, which is public, also removes it, and removes `navigator.mediaDevices` as well. Whether either one stops every WebRTC network path is natter#220's question, not this spike's.

## Check 4: Bridges

The page is a stand-in template: `kit/template.js` served under the check 1 header, so inline script is blocked. It defines `window.render(data)`, which writes `data.s` with `textContent`. It reports status in two ways:
- `data-status` on `<html>`;
- two CustomEvents, `natter-status` with an object `detail` and `natter-status-json` with a JSON-string `detail`.

It also records what page script can see of `window.webkit` and tries `window.webkit.messageHandlers.natter.postMessage(…)`.

**`callAsyncJavaScript(_:arguments:in:contentWorld:)`, into `.page`.** The payload was a nested dictionary containing:
- quotes, a backtick, a backslash, `</script><script>…`, `<img onerror>` and `${x}`;
- U+2028/U+2029, an astral character, an emoji, `\t\n\r` and NUL;
- the numbers 0, -1, 3.5, 1e21, 1e-7, 2^53−1, 2^53+1 and −0;
- booleans, `NSNull`, nested arrays and dictionaries, and empty ones.

| Path | Result |
|---|---|
| `return JSON.stringify(data)`, parsed and deep-compared in Swift | Identical, **except `n[6]`: 9007199254740993 → 9007199254740992**. That is JS `Number` precision, and any integer above 2^53 loses it. |
| `return data` (object back through the bridge) | Deep-compare found no difference. NSNumber equality hides the 2^53 rounding here; the JS side shows it. |
| `return window.render(data)` (the template path) | As the `JSON.stringify` row. |
| JS-side types | Booleans are `boolean`, `null` stays `null`, and −0 stays −0 in JS (`JSON.stringify` writes it as `0`). NUL is kept (`length` 3). U+2028 and the astral character are intact. |
| Rendered text | `#out.textContent === data.s`, 0 child elements, and still one `<script>` on the page. |
| Under the CSP (no `'unsafe-eval'`) | `callAsyncJavaScript` and `evaluateJavaScript` both work. |

**Isolation of a handler in `WKContentWorld.world(name: "natter")`:**

| Arm | Page world: `typeof window.webkit` / `.messageHandlers` / `.messageHandlers.natter` | Page-world `postMessage` to `natter` |
|---|---|---|
| A. only the isolated `natter` handler | `undefined` / `undefined` / `undefined` | throws `TypeError`; nothing arrived |
| B. isolated `natter` + a page-world `spike` handler | `object` / `object` / **`undefined`** | throws `TypeError`; nothing arrived |

With no page-world handler registered, `window.webkit` does not exist in the page world at all.

**Relay from a user script in the `natter` world.** It is injected at document start and listens with `document.addEventListener` and a `MutationObserver`. All three paths arrived in order, each tagged with world `natter`:
- `data-status` attribute: `ready`, then `rendered`;
- CustomEvent object `detail`: it crosses worlds and arrives as `object`, `{"type":"ready"}`;
- CustomEvent string `detail`: arrives as `string`.

**Recommended status-bridge shape:**
- **The template:** `document.dispatchEvent(new CustomEvent("natter-status", {detail: JSON.stringify({type, …})}))`. Use a string `detail`, so the relay handles a plain string and never an object from another world.
- **The relay:** a single user script in the `natter` world, injected at document start for the main frame only. It is the only code that can see `window.webkit.messageHandlers.natter`. It length-caps the string, `JSON.parse`s it, checks `type ∈ {ready, rendered, error}`, and posts a fresh object.
- **The Swift side:** validates again, as item 2(h) says.
- **Page-world handlers:** register none, so `window.webkit` stays undefined to page script.
- **Direction natter → page:** `callAsyncJavaScript` with JSON arguments in `.page`, where the templates live.
- **Numbers:** send integers above 2^53 as strings.
- **Optional:** mirror the current status on `data-natter-status`, for a test to read. The event is what gets relayed.

## Check 5: Runaway page

A panel runs `setTimeout(() => { while (true) {} }, 50)`. A 10 ms `Timer` on the harness main run loop measures main-thread gaps.

| Question | Result |
|---|---|
| Does `while(true){}` block the harness main thread? | **No.** Max gap 11 ms during the first seconds of the spin (baseline 11 ms), and at most 41 ms across the whole check. |
| `evaluateJavaScript("1+1")` on the spinning view | Never answers; the harness's own 2 s timeout ends it. |
| Other panels while it spins | A new web view loads and evaluates in **58 ms** (new `WKProcessPool`) and **50 ms** (**same** `WKProcessPool` object as the spinning view). Both got a **different WebContent pid**. |
| `webView.reload()` of the spinning view (strict delegate re-armed) | **Never completes** (timed out at 6.3 s). No navigation callback arrives at all. |
| Private `_webViewWebProcessDidBecomeUnresponsive:` | Fires **3.0 s after the reload is issued**. It does not fire from the spin alone, nor from `evaluateJavaScript`. |
| SIGKILL of `_webProcessIdentifier` (a private getter), with the reload pending | `webViewWebContentProcessDidTerminate` fires in 2 ms. The pending reload gets no callback. A fresh `load` then finishes in **73 ms** and evaluates. |
| SIGKILL, nothing pending | terminate fires in 0 ms; reload in 46 ms. |
| Private `_killWebContentProcess` (spinning, or idle as a control, each in a fresh process) | **Does not work on macOS 27.0 / WebKit 22625.1.29.11.27.** No terminate callback and the pid is alive after 3 s. The view is then **wedged**: `load` times out after 8.4 s and eval times out, even on an idle view. |
| Private `_killWebContentProcessAndResetState` | **Works, idle or spinning.** Terminate fires in 0–1 ms, the pid is gone in 101–106 ms, and a reload takes 46–47 ms on a new pid. |
| Teardown: `close()`, then drop every reference | The WKWebView deallocates (a weak reference goes nil) in both cases. An **idle** view's process exits in **207 ms**. A **spinning** view's process is **still alive after 15 s**; the harness then SIGKILLed it. Hung processes die when the host process exits, and none were left behind. |

**What this means for item 2(j):**
- A runaway panel cannot freeze natter or other panels.
- It cannot be "reloaded" with public API either.
- Dropping its WKWebView leaves a process burning a core until natter quits.
- Recovery needs a kill. The one that works here is private: `_killWebContentProcessAndResetState`, with SIGKILL of `_webProcessIdentifier` as a fallback.
- Detection needs a native heartbeat, for example `callAsyncJavaScript("return 1")` with a timeout, because the unresponsive callback is private and only fires once the UI process is waiting on the page.

## Check 6: Test viability

### (a) WKWebView under `swift test`

`webtest/` is a separate SPM package: swift-tools 6.2, Swift 6 language mode, swift-testing. Each case runs in its own `swift test --filter` process, bounded by `perl -e 'alarm 150; exec @ARGV'`, and each test starts a 40 s watchdog thread.

Each case does the same thing:
- creates a WKWebView with a `natter-canvas:` scheme handler that serves the check 1 CSP header;
- loads a page;
- `callAsyncJavaScript`s `1 + 1`, the inline-script marker and an echoed argument containing `"</script>`.

A case passes if the load finishes, `sum == 2`, the inline script was blocked, and the echo is intact.

| NSApplication | Window | How the test waits | Result | Time | Notes |
|---|---|---|---|---|---|
| no | no | `await Task.sleep` loop | **PASS** | 342 ms | `visibilityState: hidden` |
| no | no | pump `RunLoop.main.run(mode:before:)` | FAIL | 10 s | 0 scheme requests |
| no | offscreen + private occlusion off | `await` | **PASS** | 295 ms | `visible` |
| no | offscreen | pump | FAIL | 10 s | 0 scheme requests |
| yes (`.prohibited`, `finishLaunching`) | no | `await` | **PASS** | 219 ms | `hidden` |
| yes | no | pump | FAIL | 10 s | 0 scheme requests |
| yes | offscreen | `await` | **PASS** | 290 ms | `visible` |
| yes | offscreen | pump | FAIL | 10 s | 0 scheme requests |

The four passing cases plus the JSContext test also ran together in one process, three times. They passed each time: 5 tests in about 0.37 s.

**What is required:**
- **Wait with `await`.** Any Swift-concurrency suspension works (`Task.sleep` or a continuation), because WebKit delivers its callbacks through the main queue. Pumping the run loop from inside a main-actor job deadlocks. In Swift 6 mode `RunLoop.run` is also unavailable from async contexts, so it needs a synchronous wrapper even to compile.
- **No NSApplication and no window are needed** for load, JS evaluation and CSP checks.
- **A test that needs rAF or `visible` needs a window**, plus the private `windowOcclusionDetectionEnabled=false`. 2026-09-28 found this; here the window cases report `visible`.
- **This was measured on a machine with Xcode 27.0** (`xcode-select -p` → `/Applications/Xcode.app/…`). The Neo has only the Command Line Tools and is **not measured**. swift-testing and WebKit are both available without Xcode in principle, but whether `swift test` hosts a WKWebView there is unverified.

### (b) `JSContext` under `swift test`

**PASS.** `JSContext` evaluates two pure template functions:
- a hunk-header formatter (`@@ -3,7 +3,9 @@ func f()`);
- an HTML text escaper (`<script>"x"</script>` → `&lt;script&gt;&quot;x&quot;&lt;/script&gt;`).

It does so with no exception, in 4 ms. `document`, `window`, `fetch`, `XMLHttpRequest` and `setTimeout` are all `undefined` in a bare `JSContext`. DOM-free template logic can be tested there; anything using timers needs a shim.

### (c) Harness stability

`run-stability.sh` ran the whole harness (`CanvasSpike all`: csp, net, webrtc, bridge, runaway, killsel) once into `results.json`, then 5 times back to back into `results-run-1..5.json`. `aggregate.py` compared every verdict field in each run's `DIGEST` against the primary run's.

| Run | Exit | Wall | Verdict differences from primary | Main-thread max gap while spinning / whole runaway check | Unresponsive callback after reload | Reset-state kill: pid gone (idle / spinning) | Idle teardown: pid gone |
|---|---|---|---|---|---|---|---|
| primary | 0 | 111 s | n/a | 11 / 41 ms | 3000 ms | 101 / 106 ms | 207 ms |
| 1 | 0 | 110 s | none | 11 / 37 ms | 3000 ms | 107 / 104 ms | 213 ms |
| 2 | 0 | 110 s | none | 11 / 40 ms | 3001 ms | 101 / 107 ms | 213 ms |
| 3 | 0 | 111 s | none | 12 / 42 ms | 3001 ms | 104 / 101 ms | 202 ms |
| 4 | 0 | 110 s | none | 11 / 42 ms | 3000 ms | 105 / 102 ms | 202 ms |
| 5 | 0 | 111 s | none | 11 / 39 ms | 3001 ms | 102 / 107 ms | 205 ms |

- **Stable.** 6 of 6 runs exited 0, none hit the watchdog, and there were 0 verdict differences.
- **Across runs 1–5:**
  - reload after SIGKILL: 48–71 ms;
  - another panel loading while one spins: 59–63 ms (new pool) and 50–53 ms (shared pool), always on a different pid;
  - `_killWebContentProcess`: failed identically every time.
- **Nothing was left behind.** After the runs, no `canary.py`, `CanvasSpike`, `swiftpm-testing-helper` or busy WebContent process remained.

## Recommended ADR 0019 amendments (templates-only v1)

### Item 2 rules

| Rule | Status after the spike | Proposed change |
|---|---|---|
| **(a) No network** | **Holds as written.** The rule list blocks a plain `fetch` and a plain `<img>` to 127.0.0.1:47811, and the kit keeps loading. | None to the rule. Record that the ADR CSP is a second public layer: `default-src 'none'` leaves `connect-src` at `'none'`, and `img-src` excludes `http:`. Optionally add `_setLoadsFromNetwork:NO` as a third, **private** layer, set only if `responds(to:)`. Lockdown Mode is not a network switch; plain requests passed it. |
| (b) Only the kit is served | Not exercised beyond the harness's confinement. | None. |
| **(c) CSP on every document** | **Holds as written.** WebKit honours the header on a scheme-handler response, and a `<meta>` can only tighten it. | Replace the shell-page fallback sentence with the dated result. Add three consequences for templates: see the notes after this table. |
| **(d) No persistence** | Data store not exercised. **The process-pool half is wrong.** The SDK marks `WKProcessPool` `API_DEPRECATED("Creating and using multiple instances of WKProcessPool no longer has any effect.", macos(10.10, 12.0))`. Two web views sharing one pool object got different WebContent pids. | Drop "its own `WKProcessPool`". Say instead that each panel is its own `WKWebView`, and WebKit ran each in its own WebContent process. That is behaviour observed 2026-09-29 through the private `_webProcessIdentifier`, not a documented guarantee. |
| (e), (f), (g), (i) | Not in the reduced spike. | None. |
| **(h) Bridges** | **Holds as written.** | Add the bridge shape from check 4: no page-world handlers, the relay in a named world, a string `detail`, and integers above 2^53 sent as strings. Record that `callAsyncJavaScript` needs no `'unsafe-eval'`. |
| **(j) Resource bounds** | **Needs changing.** A runaway page never freezes natter or other panels. But a spinning page **cannot be reloaded with public API**, and its process **keeps running after its WKWebView is released**. | See the replacement wording after this table. |

**Notes for item 2(c):**
- `script-src natter-canvas:` also blocks inline event-handler attributes (`script-src-attr`), so templates attach listeners from script.
- `connect-src` falls back to `'none'`, so a template cannot `fetch()` kit files (measured in the check 1 follow-up). Vendored libraries and data load as `<script src>` or ES modules, which work, or the policy adds `connect-src natter-canvas:`.
- Inline `<style>` works because of `'unsafe-inline'`.

**Replacement wording for item 2(j):**
- natter detects a hung panel with a heartbeat: `callAsyncJavaScript` with a timeout.
- It kills that panel's WebContent process with `_killWebContentProcessAndResetState` (**private**), falling back to SIGKILL of `_webProcessIdentifier` (**private** getter).
- Then it reloads, which takes about 50 ms.
- Closing a panel kills its process first.
- `webViewWebContentProcessDidTerminate` (public) tells natter it happened.
- `_killWebContentProcess` is **not** used: on macOS 27.0 it does not kill and it wedges the view.
- If private API is ruled out, there is no public way to stop a runaway page's CPU use short of quitting natter. Discarding the WKWebView frees the UI and the voice, but not the core.

### Switches

| Switch | API | Adopt for v1? | Evidence |
|---|---|---|---|
| `WKContentRuleList` (JSON above) | public | **yes**, item 2(a) | check 2 |
| CSP response header (text above) | public | **yes**, item 2(c) | check 1 |
| `WKWebViewConfiguration._setLoadsFromNetwork:` NO (KVC `loadsFromNetwork`) | **private** | optional defence in depth, guarded | check 2 |
| `WKWebViewConfiguration._setAllowedNetworkHosts:` empty | **private** | no (it does what `loadsFromNetwork` does) | check 2 |
| `WKPreferences._setPeerConnectionEnabled:` NO (KVC `peerConnectionEnabled`) | **private** | **yes**, guarded. It is cheap, removes an API no template needs, and leaves natter#220 a smaller surface. | check 3 |
| `WKWebpagePreferences.isLockdownModeEnabled` | public | **no** for v1. It does not block plain requests, and its wider effects on templates (JIT and so on) were not measured. *Updated 2026-10-09 (natter#220):* measured since, and adopted for `show_html` panels only; ADR 0019 items 3 and 9. | checks 2, 3 |
| `_killWebContentProcessAndResetState` | **private** | **yes**, item 2(j) recovery | check 5 |
| `_webProcessIdentifier` + SIGKILL | **private** getter | fallback for item 2(j) | check 5 |
| `_killWebContentProcess` | **private** | **no**: broken on macOS 27.0 | check 5 |
| `windowOcclusionDetectionEnabled` false | **private** | tests only, when a test needs rAF or `visible` | 2026-09-28, check 6 |
| A `WKProcessPool` per panel | deprecated, no effect | **drop** | SDK header, check 5 |

### Where each containment test can live

| Test | Where | Why |
|---|---|---|
| CSP header honoured: inline script and handler blocked, kit script runs, `data:` image loads, `<meta>` only tightens | `swift test` (`.security`) | Check 6(a) ran this exact kind of assertion under `swift test`, with no app and no window. |
| Each template's text-not-HTML test (ADR item 3) | `swift test` with WKWebView for the DOM; `JSContext` for DOM-free helpers | Checks 6(a) and 6(b). |
| Bridges: argument echo, isolated handler invisible to the page, relay path | `swift test` | No network or timing involved. |
| WebRTC off-switch leaves `RTCPeerConnection` undefined | `swift test` | Presence check only. |
| Rule list, and optionally `loadsFromNetwork`, against a local listener | **verify-script subcommand**, using `canary.py --http-only`, or `swift test` with an in-process loopback listener | A listener in `swift test` was **not tried**. The verify-script shape is proven here. |
| Runaway: heartbeat times out, kill, reload, process gone | **verify-script subcommand** first | It spawns spinning processes and asserts timings. It could move to `swift test`, but a main-thread gap measurement there needs a non-`Timer` method, which is **not tried**. |
| Any `swift test` WKWebView test | Must wait with `await`, never by pumping `RunLoop.main`. No NSApplication or window needed unless rAF or `visible` matters. | Check 6(a). **Re-run on the Neo before relying on it there.** The per-test `exit(3)` watchdog thread in `webtest/` is spike scaffolding and must not be copied: it would kill a longer suite. natter's tests should use in-test `await` timeouts and swift-testing's `.timeLimit`. |

## Not obtained, and uncertainty

- **`swift test` without Xcode (the Neo): not obtained.** Every check-6 result is from a machine with Xcode 27.0.
- **Separate processes per WKWebView** is observed behaviour, measured through a private getter. WebKit does not document it, and the harness did not try to make WebKit share a process.
- **The cause of the `_killWebContentProcess` failure is unknown.** It reproduced in three separate harness processes, idle and spinning, on macOS 27.0 / WebKit 22625.1.29.11.27, but other builds may behave differently.
- **Lockdown Mode's wider effects on templates** (performance, fonts, JIT) were not measured. *Measured 2026-10-09 (natter#220):* the templates and d3 behave the same, fonts are unchanged, the JIT is off; ADR 0019 item 9 has the numbers.
- **The protections were mostly measured one at a time**, except that the bridge check ran under the full CSP. A combined arm (rule list + CSP + `loadsFromNetwork` + `peerConnectionEnabled` off) was not run separately. Nothing here suggests the layers interfere.
- **Only the two plain request kinds** named in the brief were tried. Every other request kind, and whether the off-switches hold against deliberate attempts, is natter#220's. *Run 2026-10-09:* results in ADR 0019 item 2(a).
- **The private unresponsive callbacks** are declared by selector name (`_webViewWebProcessDidBecomeUnresponsive:`). They are evidence only, not a recommendation.

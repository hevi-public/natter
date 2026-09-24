# gpui/: a Rust + GPUI frontend for natter

> Verified against source: 2026-09-24, branch `claude/gpui-sidebar` (ADR 0015, ADR 0016), by Claude

A second window onto natter, written in Rust with [GPUI](https://github.com/zed-industries/zed/tree/main/crates/gpui),
Zed's UI framework, through [gpui-kit](https://github.com/longbridge/gpui-kit)'s component library. The Swift engine is
not ported. It runs in a `NatterHost` child process, and this window only draws and sends commands over the host's
stdin/stdout pipes (ADR 0015, `Sources/NatterHost/README.md`).

```
natter-gpui (this) ──HostCommand──▶ NatterHost (Swift) ──▶ VoiceSession: audio, STT/TTS, claude, approvals
                  ◀──HostMessage──
```

## Run it

```sh
swift build --build-system native --product NatterHost   # from the repo root, once per engine change
cd gpui
cargo run -p natter-gpui                                 # open mic, Kokoro voice
cargo run -p natter-gpui -- --mic ptt --engine apple     # device flags persist in this window's preferences
cargo run -p natter-gpui -- --headless                   # no microphone or speakers: typed only
```

- **Finding `NatterHost`:** it walks up to the checkout and takes the newest of `.build/debug/NatterHost` and
  `.build/out/Products/Debug/NatterHost`. `NATTER_HOST_BIN` overrides that.
- **Workspace:** the checkout, unless `--workspace` is given.
- **Data:** stores and the engine log go in `~/Library/Application Support/Natter-GPUI/` (override with
  `NATTER_GPUI_DATA`), never in Natter.app's folder. Quit Natter.app first when using a real microphone: two
  voice-processing engines contend for it.
- **Permissions:** run from a terminal, macOS attributes microphone, speech-recognition and folder permissions to that
  terminal app.

In the window:

- **The sidebar** lists this window's conversations, newest first. **New Chat** starts one; clicking one switches to
  it. Its engine is rebuilt, and the detail pane says "Opening…" until the first frame of the new one arrives.
  Switching never starts the engine, the same as in the SwiftUI app.
- **Start** begins a session.
- **Space** talks: it holds the mic open in `ptt` mode, toggles it in `toggle` mode, and sends now in `open` mode. Space
  goes to the message field while it has focus; click the conversation to talk again.
- **⌘B** cycles barge-in.
- Approvals are answered on the card or by voice, never by a key.

Quitting tells the host to shut down: it refuses any parked ask and exits on its own, within 3 s. A crashed window has
the same effect, because the pipe closes.

## Layout

| Crate | What it is |
|---|---|
| `natter-host-proto` | Serde mirror of `NatterHostProtocol`, plus `ViewMirror` (frame ordering by `(engineGen, seq)`, transcript patches, resync) |
| `natter-gpui` | The window: `host.rs` (spawn, pipes), `chat.rs` (the view), `presentation.rs` (status/label rules copied from the SwiftUI app) |

## Tests

```sh
cargo test                                               # everything below except e2e
cargo run -p natter-gpui --example snapshots -- <dir>    # PNGs of the view in scripted states (Metal, no screen needed)
cargo run -p natter-gpui --example e2e -- <dir>          # real NatterHost + real claude, driven by clicking the view
```

- **`natter-host-proto/tests/fixtures.rs`** decodes and re-encodes every Swift-generated fixture in
  `Tests/NatterHostProtocolTests/Fixtures/host-protocol/`. A Swift-side shape change fails here until the mirror
  follows.
- **`natter-gpui/tests/ui.rs`** renders the view in a headless window, dispatches real clicks and keys, and checks the
  commands sent:
  - the card answers the ask it shows (security checklist Q11);
  - New Chat, selecting a conversation, and "Opening…" while a swap is in flight;
  - no key answers an approval;
  - Space push-to-talk;
  - Space while typing;
  - resync on a patch with no base.
- **`examples/e2e.rs`** is the GPUI twin of `scripts/verify-host.sh`. It needs `claude` signed in. It covers a typed
  turn, an approval denied by clicking Deny (the command must not run), New Chat and switching back (the first
  transcript must return), and shutdown (the host must be gone).

No CI job yet: building gpui needs Xcode's Metal compiler and takes several minutes cold. On a Mac with Command Line
Tools only, gpui's `runtime_shaders` feature is the way around the Metal compiler (not tried yet).

## What is not here (yet)

- **Settings sheet, quick-config bar, rename/delete, title regeneration, permission-rule list.** The host already runs
  `AppModel`, which has all of them. What is missing is the commands and views, which is the next step.
  - Device flags on the command line (`--mic`, `--engine`, …) stand in for the settings sheet: the host applies them
    to its preferences at startup.
  - Conversation flags (`--model`, `--capability`, `--workspace`) set the base for new chats only.
- **AirPods stem control.**
- **The SwiftUI app's rescue path (`EventLoopWaker`):** not ported. Each frame's apply lag (engine emit → this window)
  is measured instead and logged to stderr above 250 ms, with a summary when the engine goes away. Whether GPUI
  sidesteps the SwiftUI freeze family is an open question this is meant to answer, not a claim.
- **A `.app` bundle with its own permission identity.**

## Dependencies

`gpui-kit` is pinned exactly (`=0.6.6`, which carries `gpui-pre` 0.3.6, a snapshot of zed@bcf6582): GPUI is pre-1.0
and changes weekly. Bump it deliberately, in its own PR, with the UI tests and the snapshots re-checked.

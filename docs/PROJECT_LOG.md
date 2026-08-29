# Project log & roadmap

A running record of what this project became and where it's headed.
Started 2026-08-24 as "a test project for Apple speech APIs"; two days later it
is a voice-driven Claude Code client with a sandboxed coding mode.

## What exists today

### The stack

```
mic ─ AVAudioEngine (voice processing / AEC, device-change recovery)
   ─ SpeechAnalyzer/SpeechTranscriber (on-device, macOS 26 API)
      ─ turn-taking: eager send (0.8s pause) + continuation repair
         + barge-in (mic energy ~350ms, transcript backstop), switchable
           live to speech-only or off (mic paused while Claude speaks)
         ─ claude -p (persistent stream-json session, resumable, per-chat
            model / workspace / capability / private-folder restrictions)
            ─ sentence-chunked TTS (persistent Kokoro MLX worker ~170ms/sentence)
               ─ AVAudioPlayerNode (fixed-format, same engine → AEC works)
```

### Deliverables

- **`speechtest` CLI** — `voices`, `speak` (Kokoro/Qwen3-TTS/Apple engines),
  `transcribe` + `listen` (classic SFSpeechRecognizer and modern
  SpeechAnalyzer side by side), `chat` (full voice conversation, all flags).
- **SpeechChatApp** — SwiftUI macOS app (SwiftPM executable, no signing
  needed): multi-conversation sidebar, persisted transcripts, resumable
  claude sessions, Liquid Glass design, live partial line, quick controls
  (barge-in / mic mode / model / capability / workspace), settings sheet,
  auditory cues (session / turn / tool-approval families).
- **`SpeechChatCore`** — shared engine library behind both, governed by
  [ChatEngineAPI.md](ChatEngineAPI.md) (the contract that let parallel
  workflow agents build against each other without drift).

### Security model (all enforced below the model, all adversarially tested)

Per conversation: pinned **workspace** directory; **capability level**
(read-only / edit-workspace / full-agent-with-Seatbelt-sandboxed-shell);
**private folders** deny list (Documents, Desktop, .ssh, … at every level;
sandbox `denyRead` for shell). Verified by planting a secret and attacking it.

### Battle scars worth remembering

- Voice processing gives a **9-channel mic format** — extract channel 0 or
  speech becomes silence.
- **Never rewire a running AVAudioEngine** (killed the mic tap; fixed-format
  player + per-file conversion instead). Found and fixed *by the app's own
  full-agent session* — the project's first self-repair.
- **Device changes (earphones!) stop the engine silently** — handle
  `AVAudioEngineConfigurationChange`, reinstall the tap, restart.
- **The recognizer re-emits audio it already finalized** — with punctuation,
  casing, and word-level drift. Every text path must go through the fuzzy
  dedup gate (4+ identical leading words = re-emission); the last dup hid in
  the stalled-volatile promotion for three fix generations.
- Send only **finalized** STT text; volatile text is display-only.
- `claude -p` inherits the configured default model
  (`~/.claude/settings.json` → claude-fable-5 here) — headless ≠ downgraded.
- The **engine-debug.log flight recorder** (~/Library/Application
  Support/SpeechChat/) ended the guessing: both remaining field bugs were
  diagnosed from traces, not theories.

## Deliberately disabled / deferred

- **Smart pause** (linguistic endpointing): code kept behind
  `ChatEngine.smartPauseEnabled = false` — disabled at the user's request
  2026-08-25 while stall bugs were being chased. Candidate to re-enable.
- **Speaker filtering**: the mic hears the whole room (Rain World deaths
  included). Push-to-talk rejected; voice fingerprinting is the plan of
  record *only if* noisy-environment use becomes real. Quiet room assumed —
  with `BargeInMode.off` (2026-08-28) as the manual escape hatch for when it
  isn't, which may be enough to keep fingerprinting deferred indefinitely.

## Plan forward (rough priority)

1. **Live with it** — daily use of voice coding in full-agent mode; the
   flight recorder catches what field use surfaces. Keep coding chats
   one-task-per-conversation for cost hygiene.
2. **iPhone / iPad clients** — thin native SwiftUI clients over a LAN
   WebSocket server mode in SpeechChatCore (no Tailscale at work; native
   apps have no HTTPS-mic restriction). Mac Mini runs claude + TTS; devices
   do mic + playback (+ on-device STT on the M1 iPad Air). Free Apple ID
   suffices for sideloading; watch for MDM cert blocks on managed devices.
3. **Re-evaluate smart pause** with the stall bugs gone — possibly as a
   per-chat toggle with a trimmed dangler list.
4. **Copilot as a second backend** behind the ClaudeStream-style wrapper —
   research its allowlist/trust flags at integration time.
5. **If TTS latency itches again**: raw-PCM handoff from the worker, or a
   streaming-synthesis model (Marvis-class) for mid-sentence audio start.
6. **If the room gets loud**: voice-fingerprint speaker filtering.

## Session log

- **2026-08-24** — CLI scaffold; both STT APIs + TTS round-trip verified.
  Premium voices. Live transcript display fixes. Local MLX TTS (Qwen3-TTS,
  then Kokoro as default). `chat` v1 (per-turn claude -p), then streaming
  rewrite (persistent stream-json, sentence-chunked TTS, barge-in).
  Continuation repair + eager send. Persistent TTS worker (~20× faster).
  claude-session bridge Q&A: caching, costs, licensing.
- **2026-08-25 (workflows)** — Workflow 1 (11 agents): SpeechChatCore
  extraction + SwiftUI app; 5 review findings fixed. Workflow 2 (11 agents):
  multi-chat + resumable sessions + Liquid Glass; 4 findings fixed
  (orphaned subprocesses, lost saves, stale settings, scroll jank).
- **2026-08-25 (security + voice coding)** — capability levels, workspace
  pinning, Seatbelt sandbox, private folders; all verified adversarially.
  Full-agent voice coding shipped and E2E-tested by voice. The app then
  **debugged itself** (audio rewiring bug) via its own voice session.
- **2026-08-25 (bug hunt)** — audit of in-app agent's contributions (model
  picker, smart pause, UI fixes); flight recorder added; device-change
  stall root-caused and fixed; smart pause disabled per user; duplication
  eliminated at the true source; auditory cues (sent / failure / recovery).
- **2026-08-28 (barge-in modes, [#18](https://github.com/hevi-public/natter/issues/18))**
  — turn-taking config became two enums that own their policy
  (`MicMode.isGated` / `endpoints(micArmed:)`, new `BargeInMode`), replacing
  the `energyBargeIn` Bool and the pattern-matching scattered across the
  engine, the app and the CLI. `BargeInMode.off` takes the mic out of
  interrupting entirely and holds the gate shut while reply audio plays, so
  the recognizer never hears Claude at all. Changeable LIVE
  (`ChatEngine.setBargeIn`) — the only config field that doesn't cost an
  engine swap, because it's the one you reach for mid-reply. Probed against
  a genuinely noisy room (music playing): the control run had the music
  hijack an utterance through continuation repair twice, the `.off` run
  played all five sentences untouched and dropped the echo that would have
  self-barged (`barge-in off: mic ignored [spk=1 turn=0]`). Manual escape
  hatch while [#4](https://github.com/hevi-public/natter/issues/4) (AEC/noise
  false barge-in) and [#17](https://github.com/hevi-public/natter/issues/17)
  (interrupted-TTS recovery) are open.
- **2026-08-28 (approval cues, [#23](https://github.com/hevi-public/natter/issues/23))**
  — the tool-approval loop became audible end to end. It used to make exactly
  one sound (the ask) and then go silent through the two moments that actually
  need feedback: a soft `Ping` now starts 1.5s after the question and repeats every 2.5s
  while the ask is parked, and
  `resolve` opens with `Glass` (approved) or `Funk` (denied) before the
  subprocess round trip, on all three answer paths. The hold cue rides the
  0.25s tick above its `!inTurn` guard (a parked ask holds the turn open) and
  is bounded at 2 min — NSSound bypasses the audio graph, so AEC does not
  cancel it and the live mic hears every tick. That bound is a duration, not
  a tick count, so retuning the rhythm cannot silently change how long the
  app waits on you. Two silences kept on purpose:
  an auto-approval was never parked, and teardown has no one left to tell.
  `Earcons.Cue` went hierarchical at the same time
  (`.session` / `.turn` / `.approval`), which is what makes the four approval
  sounds read as one family instead of the ninth entry in a flat list; the
  Settings toggle stopped enumerating cue names it could no longer fit.
- **2026-08-28 (delete a chat, [#27](https://github.com/hevi-public/natter/issues/27))**
  — the sidebar's Delete stopped being a one-click cliff: it now routes through
  a confirmation dialog that names the chat and says what goes with it, and
  deleting the last chat seeds a fresh one instead of leaving the app
  chat-less mid-session (the state `AppModel.init` already refuses to launch
  into). The engine half of the issue turned out to be done already — and the
  reason is worth keeping: there is only ever ONE `ChatEngine`, belonging to
  the selected conversation, so a non-selected chat has nothing running and
  `delete` was already stopping the selected one before removing the record.
  "Block or stop first" was therefore never open; the dialog just says so when
  the target is mid-session (matched case by case, so a `.failed` engine isn't
  described as running). Per-chat cleanup needed nothing new either:
  transcript and settings live INSIDE the `Conversation` value, TTS audio is
  temp-only and caller-deleted, `engine-debug.log` is app-wide, and tool
  permissions are global per tool name by design. claude's own session
  transcripts under `~/.claude/projects/` are deliberately left alone — the
  path encoding is an undocumented CLI detail, the directory is shared with
  the user's own Claude Code sessions for that workspace, and a resumed chat
  can fork into a chain of files `claudeSessionID` doesn't track, so a partial
  reach into another tool's store would buy nothing.
- **2026-08-28 (AI chat titles, [#12](https://github.com/hevi-public/natter/issues/12))**
  — the sidebar's 40-character truncation of the first user message is now a
  *fallback*; a small model reads the opening
  exchange and names the chat in 3–5 words, a follow-up to the manual rename
  in [#11](https://github.com/hevi-public/natter/issues/11). Two things worth
  remembering:
  - **The titler is its own process.** Asking the conversation's
    `ClaudeStream` would put the request in the visible transcript and spend
    session context, so `ChatTitler` runs a short-lived `claude -p` — no
    `--resume`, no MCP servers, tools disallowed, cwd pinned to the temp dir
    so no project `CLAUDE.md` or hooks load. Pinned to Haiku regardless of the
    chat's model picker; `--model` is not optional, since headless `claude -p`
    otherwise inherits the configured default (fable-5 here).
  - **`titleSource` needed three cases, not two.** The issue proposed
    `auto | user`; that re-titles on every reply and every relaunch, because
    the trigger rides the transcript sink and restored turns come back
    complete. `.generated` is the state that makes it fire once.
  Measured cost is not the "few hundred tokens" the transcript slice suggests
  — the CLI's own ~22k-token preamble dominates: ~$0.047 for the first call in
  a cache window, ~$0.015 after. `MAX_THINKING_TOKENS=0` in the child cut a
  212-token thinking pass (and ~1s) off a four-word answer. Every failure path
  keeps the truncated title and is invisible; a chat that fails is not retried
  automatically for the rest of the session, because the trigger fires on every
  streaming delta and a fast failure would otherwise respawn in a tight loop.
  Field-tested the same day, which surfaced the one thing the plan missed: with
  no in-progress state, clearing a name put the truncation back on screen for
  the ~3s the call takes and then swapped it — indistinguishable from a glitch.
  A published "Naming…" state (header spinner, sidebar row) fixed it, and the
  header gained a `sparkles` button beside the pencil so naming is a gesture
  and not only a context menu. `sparkles` rather than a robot glyph: it is the
  platform's own "generate this for me" mark, which keeps the pencil next to it
  unambiguously the manual edit.

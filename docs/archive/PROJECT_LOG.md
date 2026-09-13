# Project log & roadmap

> **Archived 2026-09-13 (PR 8.4): historical, superseded, retired.** Split
> per the verification design §4.5: "Security model" and "Battle scars"
> belong in `docs/invariants/` as cards where a property and a test exist
> for them (see `docs/invariants/INDEX.md`); "Plan forward" belongs in
> GitHub issues and the vault, which are the intent store now; "Session log"
> is exactly what this archive is for. This file is retired going forward —
> new entries of any of these three kinds go to their new home directly,
> not here.
>
> Successors: `docs/invariants/`, GitHub issues / the vault,
> `docs/design/2026-09-12-rearchitecture-plan.md`.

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
- **`NatterComposition`** — the composition layer behind both since PR 8.1, which
  is what is left of `SpeechChatCore`: `actor VoiceSession` (the host of the event
  loop), `ChatConfig`, the agent-backend factory and `InProcessComposition.make`.
  Everything else it used to hold lives in the fourteen `Natter*` modules
  (`architecture/modules.json` is the map). `ChatEngineAPI.md` was the contract that
  let parallel workflow agents build against each other without drift; the public
  surface it describes is `VoiceSession`'s now.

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
7. **Grow the dev loop** (`scripts/dev-loop.sh`, v1 landed 2026-08-29) — the
   review/fix cycle first, where a code-review agent with a fresh context
   reviews the open PR and hands findings back to the implementing session.
   Then the project board as the real state machine, a dedicated macOS user
   for blast radius, live mic-and-speaker verification, and only then a
   launchd timer.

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
- **2026-08-29 (dev loop v1)** — `scripts/dev-loop.sh`: oldest `ready`-labelled
  issue to an open PR, headless, unattended, run by hand. Labels stand in for
  the project board (`ready` → `in-progress` → `in-review`/`needs-input`); one
  global lockfile, stolen once older than the leash, because the audio hardware
  a later version needs is exclusive and one crash would otherwise wedge the
  loop forever. macOS has neither `timeout(1)` nor `flock(1)`, so both are
  hand-rolled — the leash puts the agent in its own process group so the kill
  reaches an orphaned `swift build`. The **script** opens the PR, never the
  agent, so the success path and the leash-fired draft path share one piece of
  code. A red gate is retried by **resuming the same session** rather than
  starting a fresh one: the agent that wrote the code holds the context for why
  it looks that way. Gates on `swift build` + `verify-narration.sh` only —
  `verify-typed.sh` and `verify-session.sh` judge by byte-slicing a flight
  recorder a running `SpeechChat.app` also writes to, so unattended they fail
  confidently and wrongly. v1 stops at "PR opened"; no review cycle, no board,
  no dedicated user, no timer.
  First real run the same day: took [#46](https://github.com/hevi-public/natter/issues/46)
  to [#48](https://github.com/hevi-public/natter/pull/48) in 11.5 minutes unattended,
  gate green first time, no draft. The failure paths (leash, retry, no-commits)
  are tested only in isolation.
- **2026-08-31 (audible thinking, [#54](https://github.com/hevi-public/natter/issues/54))**
  — the agent going quiet mid-turn now sounds: a soft `Blow` repeats while it
  works, escalating once to `Sosumi` if the think runs unusually long. Silence
  meant four different things at once (working, finished, never heard you,
  crashed) and in sofa mode there was no way to tell them apart. Rides the tick
  loop and the `.approval(.waiting)` pattern; nothing new was invented.
  - **The issue asked to confirm whether the cue existed but misfired. It never
    existed.** `Earcons.Cue` had no thinking member; the only cue near the
    boundary was `.turn(.sent)`, a one-shot at t=0 that by construction cannot
    fire for the post-reply case. The vault's claim that thinking already had a
    sound traces to background prose in the 2026-08-27 sound-cues *prompt* —
    an assumption written into a brief, never a fact about the code.
  - **The grace period had to be split in two, and only measurement showed
    why.** `speaking` flaps per sentence, so an ungraced cue would fire in
    every inter-sentence gap. But a single 4s grace then cued on *every*
    ordinary turn, 1.3s before the reply it was announcing — the same
    metronome, relocated to the head of the turn, because first-token latency
    measured 5.3s and 12.1s. The wait before a turn has said anything already
    has a cue (`.sent` at t=0) and gets 9s; every later stretch gets 4s,
    because there the last thing heard was speech, which reads as "your turn"
    — the exact mistake this issue is about. `turnAudioFinishedCount > 0`
    already means "has the user heard an answer", so it needed no new state.
  - **Derived from `inTurn`, not from `status`, and re-derived every tick.**
    `status` is a display value several paths write, and driving conversation
    state off playback is the bug in [#50](https://github.com/hevi-public/natter/issues/50).
    Re-deriving in the tick also avoids a single-writer `rearm…()` helper:
    thinking is entered and left from a dozen sites, and a forgotten call there
    is a cue that runs over speech or never stops.
  - **Sounds were chosen by measurement, not by ear.** The two cues it must
    never be confused with — `Ping` (waiting on you) and `Tink` (your turn) —
    are both sharp-attack bright blips (~2ms to peak, centroid 1179Hz/731Hz).
    `Blow` is the opposite on both axes (~98ms attack, 462Hz, the darkest in
    the set). `Morse`, the obvious "soft tick" candidate, sits at 834Hz right
    between the two it would have to be told apart from.
  - **A parked approval suppresses it**, since that state is also
    thinking-shaped but it is the *user* being waited on, and
    `.approval(.waiting)` already says so. Verified: 30s parked, 9 hold pings,
    zero thinking cues.
  - **It never stops while the app is genuinely blocked** — the one deliberate
    departure from the approval hold cue, which bounds itself to two minutes so
    a walked-away-from prompt stops feeding the energy calibration. Going quiet
    here would hand back the silence the issue is about, and unlike an
    unanswered prompt this state ends when the subprocess does. The slow late
    rhythm and the low volume carry the cost instead.
  - **`scripts/verify-thinking.sh` needed a probe seam.** The escalation is 45s
    into an unbroken think and no probe can summon that from a live model:
    `sleep 60` gets backgrounded and the turn *ends* at 14.7s (correct
    behaviour, useless fixture), and pushing harder reaches for tools that need
    approval — which suppresses the cue. `SPEECHCHAT_THINK_CUE_SCALE` scales
    the whole ladder, parity with `SPEECHCHAT_NO_NARRATOR`, and the engine-start
    line reports it so a slice can never silently lie about which timings ran.
    The silence contract runs unscaled, because that one is about the real
    numbers. A run the agent was simply too fast to exercise reports
    INCONCLUSIVE rather than failing — agent latency is not what is under test.
  - **Review caught the feature reintroducing its own bug.** The first version
    held the cue back while `finals` / `volatileText` were non-empty, meaning
    "the user is mid-utterance, don't play into a live mic". In gated mic modes
    those buffers cannot drain during a turn: the recognizer's post-close tail
    lands in them *after* the send, and `flushGatedSend` is reachable only from
    below the tick's `guard !speaking, !inTurn`. So in `--mic ptt` and
    `--mic toggle` the cue deferred in 1s steps for the entire turn — silence,
    the exact thing being fixed, in two of three mic modes. Now keyed on
    `lastVoiceAt`, a timestamp that expires on its own and cannot wedge. The
    probe never saw it because it drives typed stdin, so no recognizer tail
    exists; a live-mic probe (as `verify-permission.sh voice` does with `say`)
    would be the way to cover it.
  - **The 1.4s cue outlived the gap it was filling.** `Blow` runs 1.4s and
    `Earcons.play` was fire-and-forget, so a cue fired 0.3s before the reply
    kept sounding under its opening words. Holding the cue back when audio is
    queued (`turnSentenceCount > turnAudioFinishedCount`) turned out to fix
    only half of it — measured, the cue lands *before* the model has emitted
    the sentence at all (cue 8.89s, first delta ~9.3s, playback 9.53s), so
    there is nothing to predict from. The working cue is now retained and cut
    at `spokenStart`. Both mechanisms earn their place: the trace shows
    `think cue deferred (speech queued)` when synthesis is already running and
    `think cue cut (reply starting)` when it is not.
  - **`stopWorking()` returns three cases, not a Bool.** "Nothing to cut" and
    "it had already finished" look identical from outside, and only that call
    can see `isPlaying`. Collapsing them made the probe's overlap check
    non-deterministic — it failed on runs where the cue had legitimately ended
    a fraction early. The trace has to be able to state which happened, or the
    check is guessing.
- **2026-08-31 (thinking cue, first ping, [#63](https://github.com/hevi-public/natter/issues/63))**
  — living with [#54](https://github.com/hevi-public/natter/issues/54) for an
  afternoon said the cadence was right but the first ping came too late: 9s of
  nothing still read as the ambiguous gap the feature exists to close. The ping
  now lands at 5s.
  - **The two asks in the issue contradicted each other, and #54's own
    measurements are why.** It wanted the grace at 4–6s *and* kept "an ordinary
    short turn must stay completely silent". Measured first-token-to-speech here
    is 5.3 5.5 5.5 5.9 6.4 7.3 7.3 9.4 12.1 — so 9s reaches 2 of those 9 turns
    (the complaint), 6s reaches ~6, and 5s reaches all of them. Any value that
    fixes the complaint fires on ordinary turns; the silence contract could not
    survive the change that was being asked for. Resolved the way the issue's
    own second bullet suggested: **decouple the first ping from the start of the
    rhythm.** One ping at 5s, repeats not until 11s. An ordinary turn gets
    exactly one, and usually not even that — `speechImminent` defers it when a
    sentence is already queued and `stopWorking()` cuts it when the reply
    starts. Measured after: ping at 5.3s, reply at 5.6s, audible for 0.23s.
  - **`thinkingCueFirstRepeatAt` is an absolute offset, not "one interval after
    the ping".** Expressed relatively, retuning `thinkingCueInterval` downwards
    would quietly pull the second ping forward and put the metronome back — the
    two would move together when the entire point is that they are independent.
    At today's numbers 5+6=11 makes the `max` a no-op; it exists for the retune.
  - **The probe's contract changed, deliberately and visibly.** "stayed silent"
    became "no repeats on a short turn" (at most one ping) plus a new "ping
    lands early" check, because a loosened assertion that still reads as the old
    one is worse than no assertion. #54's wording is now wrong about this and
    #63 supersedes it.

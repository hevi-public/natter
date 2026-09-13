# Turn-taking debugging handoff (2026-08-25)

> **Archived 2026-09-13 (PR 8.4): historical, superseded, not maintained
> further.** This is an investigation diary — the reasoning and dead ends
> matter more than any single "current status" line in it, which is exactly
> why it belongs in the archive rather than being deleted (CONVENTIONS.md
> §2). Round 5 (App Nap / priority clamp) and round 16 (TCC `EPERM`, the
> 4-char barge-in gate) are named as candidate invariant cards in
> `docs/invariants/INDEX.md` (`INV-APPNAP-clamp`, `INV-TCC-eperm`,
> `INV-BARGE-4CHAR-gate`) but have not been written yet — this PR carded the
> properties that already had enforcing code AND a test in their final
> module home; these have not moved there yet. Rounds 13–14 (the rescue
> path) are the source of the two committed field traces under
> `docs/traces/` and their replay tests
> (`Tests/NatterReplayTests/LegacyTraceReplayTests.swift`). The "Test
> recipes (headless)" section is superseded by the `scripts/verify-*.sh`
> headers themselves, which now state their own usage.
>
> Successors: `docs/invariants/`, `docs/traces/` + `Tests/NatterReplayTests/`,
> `scripts/verify-*.sh` headers.

> **STATUS 2026-08-26 (read this first): the freeze is FIXED and
> field-confirmed, and the UI rescue works.** Jump to **Round 14** for the
> confirming trace. Endpointing/calibration (the original subject of this doc,
> below) was solved in rounds 1-3 and has been stable since. The ONE open bug
> is narrow: a reply is sometimes spoken but its bubble never appears — and
> the trace proves that is NOT MainActor starvation. Round 14 names the three
> things to check, in order.
>
> **Newest round is 15 (2026-08-27), and it is not about the freeze:** two
> earcons were added, and proving them established that `clde turnDone` and
> the last `play end` have no reliable order — it varies by TTS backend. Any
> future end-of-turn work needs that.
>
> **Round 16 (2026-08-27 evening) diagnosed today's two new bugs — read it
> before touching either:** the bundle-only `EPERM` claude deaths are a
> persisted macOS TCC denial of iCloud Drive to SpeechChat.app (NOT a PATH /
> stale-binary problem — that hypothesis is disproven), and the returned
> self-barge-in is NOT a regression from the day's commits (onset predates
> them; earcons exonerated three independent ways) — it is AEC residue at a
> ~10-25x-louder mic pickup crossing the recognizer, with a structural
> 4-character-only gate on the speaking path.

For the next session picking up this work. Read this, then read the flight
recorder, then decide. The user's symptoms are real and reproducible; the
architecture is sound. The history below is kept because every fix in it was
earned by measurement, and the traps are worth not rediscovering.

## UPDATE (2026-08-25, follow-up session): calibration + arbitration shipped

Steps 1 and 2 of the plan below are implemented (one commit, ChatEngine.swift):

- **Endpoint is now AND-logic, not OR**: send requires `textIdle > pause`
  AND the energy signal agreeing (`voiceIdle > pause`). A stuck-idle signal
  (energy that never trips on a quiet mic) defers to the other instead of
  firing the send; this kills the 60ms instant sends. Energy's veto has a
  **trust horizon** (`voiceTrustSeconds` = 6.0): while the recognizer has
  produced text within that window, threshold trips are corroborated as
  speech and the veto holds — necessary because the recognizer delivers
  volatiles in bursts with **3–4s freezes mid-speech** (v1 of this fix used
  a flat 2s veto cap and re-broke exactly there: the cap overrode a correct
  veto during a stall and sent mid-utterance three times in one test run).
  Once no text has changed for the whole window, trips with no words to show
  are presumed non-speech noise and the send is released — noise costs
  bounded latency (≤6s), never starvation. Never-tripped / uninformative
  energy = no veto (text-only).
- **Per-session threshold calibration**: each volatile growth event
  (normalized change) backfills the last ~1s of timestamped mic levels into
  the speech reservoir (watermarked against double-harvesting) — backfill,
  not a forward window, again because of the burst-freeze delivery; with
  ≥60 samples the threshold becomes `max(sqrt(floor × speechMedian),
  floor × 1.5)`, recomputed every tick. If the speech median is ≤ 2× floor,
  energy is declared **uninformative** and endpointing runs on text idle
  alone (self-heals if conditions change). Device change resets calibration.
  Cold start on a quiet mic (first ~5s of speech, `mode=leg`) can still fire
  eagerly through a false-quiet gap — continuation repairs it, and it goes
  away once calibrated.
- **Floor EMA fix**: quiet-buffer absorption is suppressed during the
  recognizer-confirmed speech window — on this mic speech sat below the old
  absolute 0.004 cutoff and was being absorbed *into* the floor.
- **Volatile flood immunity for textIdle**: activity is now "normalized text
  changed" (`dedupNormalize`), so identical/punctuation-wobble re-emissions
  at 70Hz no longer reset the silence timer (the old exact-string compare
  missed whitespace/punct variants).
- **New trace vocabulary**: heartbeat gains `lvl50/lvl95` (percentiles of
  ~12s of levels), `thr=<v>/<mode>` (mode: `cal`|`leg`|`off`), `trips` (since
  last heartbeat), `spN` (speech samples). Every send is preceded by
  `endpoint fire [tIdle=… vIdle=… thr=… via=…]` — `via=both` (both signals
  quiet), `via=overrule` (energy still tripping but no words for
  voiceTrustSeconds → presumed noise), `via=textonly` (energy uninformative);
  `vIdle=inf` means energy never tripped. `CALIBRATE …` lines log threshold
  locks/shifts and uninformative flips. Claude's own replies are a useful
  cross-check: cancelled continuation sends stay in its session context, so
  it can literally report how many partial cutoffs it saw.

Headless A/B verified (normal vs `afplay -v 0.12` quiet playback) — see the
log around those runs. Original analysis below, kept for context.

### Round 2 (same evening): first real-session trace + mic modes

The user's first real session on the calibrated build confirmed the design:
their speech median is **0.0013–0.0022** (the old fixed 0.004 threshold sat
above their voice), floor decays to ~0.0005–0.0008, calibration locked at
`thr≈0.0011/cal`, and sends fired `via=both`. Three new problems surfaced in
that trace, all fixed:

- **Backchannel barge-in**: "Mm-hmm." during reply playback tripped the
  4-char text barge-in, killed the reply, and got sent as its own turn. Now
  a normalized backchannel set ("mm-hmm", "yeah", "okay", … — deliberately
  NOT "no") is ignored entirely while a reply is playing or pending
  (`backchannel ignored` log line). Bare backchannels while idle still send.
- **Stale interrupt-ack race**: every `claude.interrupt()` comes back as
  `turnDone err=true`; one arrived 230ms AFTER the continuation's re-send,
  painted a phantom "claude error: (turn aborted)" notice and cleared
  `inTurn` under the live turn. Interrupts now count `pendingInterruptAcks`
  and a matching err-turnDone is swallowed (`interrupt ack consumed`).
- **Event-loop stall, unexplained**: a 13.5s gap (42.5→56.0 in that trace)
  where the MainActor handled nothing — missing heartbeat, then a burst of
  queued events; the user felt it as "delay between listening and
  processing". Cause unknown (suspects: AVAudioPlayerNode.stop() under
  voice processing, SwiftUI transcript re-render). Now instrumented: any
  >1.5s gap between handled ticks logs `EVENT LOOP STALL Xs`. Watch for it.
- Trace additions: `endpoint hold [...]` every ≥2s while something is
  accumulated but not sendable (diagnoses "didn't send" live), BARGE-IN /
  CONTINUE lines carry `via=` (speech text / energy level / typed / manual /
  mic press).

**Mic modes** (user request — push-to-talk is no longer rejected, they asked
for it): `ChatConfig.micMode` = `open` (unchanged default) | `ptt` | `toggle`.
Gated modes drop mic buffers at the tap (`GateFlag`, audio-thread safe),
disable silence endpointing entirely (user owns the turn boundary), start
gated, and close-and-send runs a 600ms finalize grace then forceSend (which
promotes the volatile). Opening the mic over a playing/pending reply
barges/continues (`via=mic press`). App: Space = hold-to-talk (ptt) or
press-to-toggle via a local NSEvent monitor (key-up needs it), talk button
next to Send Now, per-chat quick picker + settings section. The message
field holds keyboard focus ~permanently once clicked, so the talk key works
whenever the draft is EMPTY, focused or not — Space only types after a
message has been started (field report: focused field swallowed Space
entirely in the first build of this). AirPods stem:
`StemControl` registers as system Now Playing while a gated-mode
conversation runs and maps play/pause commands (= stem press) to
`micToggle()` — stem hold is OS-reserved (Siri), and the stem stops
controlling music apps while active. CLI: `--mic open|ptt|toggle`; terminals
have no key-up, so both gated modes are toggle-style on Space there.

## Open symptoms (user reports, current build)

1. **"Switches too quickly, then I interrupt"** — sends fire during thinking
   pauses (sometimes instantly); the reply starts; the user's resumed speech
   lands as `[interrupted]`.
2. **"Didn't send after I finished — state update issue?"** — the opposite:
   accumulated finals never auto-send (Send Now works and sends everything,
   so accumulation is fine; the trigger starves).

## Root-cause analysis (from the flight recorder, last session)

Trace: `FINAL "Is this now a quicker model?"` at 6.31 → `SEND` at 6.37 —
**60ms**, no pause respected. Heartbeat shows `floor=0.0013`.

The endpoint is `max(voiceIdle, textIdle) > pauseSeconds` where voiceIdle is
time since mic energy exceeded `max(noiseFloor*3, 0.004)`. With an
earphone-class mic the ambient floor is ~0.0013 and speech apparently stays
**below the 0.004 absolute minimum** — so `lastVoiceAt` never updates during
speech, voiceIdle grows *through* the utterance, and the moment a final
lands the max() condition is already satisfied → instant send (symptom 1).

The same design inverts under room noise (game audio): energy trips
constantly → voiceIdle ≈ 0, while recognizer volatile churn keeps textIdle
≈ 0 (see the 70Hz flood, below) → nothing ever sends (symptom 2).

**Conclusion: the two silence signals each have an unreliable regime, and
`max()` lets either one's failure dominate.** The fix is calibration +
arbitration, not another timer:

- Calibrate the voice threshold per session from observed levels: while
  volatiles are actively growing (recognizer says speech), sample mic levels
  → speech-level estimate; threshold ≈ geometric mean of floor and speech
  median. Log both for the trace.
- Detect when the energy signal is uninformative (volatiles grew but energy
  never tripped during this utterance) → fall back to text-idle only.
- Detect volatile flood (>20 events/sec sustained) → ignore volatile churn
  for textIdle purposes (treat unchanged-normalized text as idle).
- Only then combine: send when the *reliable* signals agree.

### Round 3 (same evening): multi-agent audit + gated-mode overhaul

A 15-agent mixed-model workflow (6 lens finders → dedupe/rank → adversarial
Opus verifiers; 58 raw findings) confirmed 7 real bugs; all 7 fixed in one
round. The composed story behind "toggle didn't take my last sentences":

1. **Gate starved the recognizer** — a closed gate fed the analyzer NOTHING,
   and SpeechTranscriber only finalizes when fed more audio; the 600ms grace
   then sent a truncation. FIX: the gate now feeds **silence** (content never
   leaves the gate; levels/calibration pause), so the tail flushes as finals.
2. **Fire-and-forget grace timer** — un-cancellable on reopen, and its
   forceSend silently dropped if a turn was in flight. FIX: `micClosePendingAt`
   state + tick-loop flush: sends when a post-close final settles (0.35s
   quiet) or a 3.0s ceiling passes; reopen cancels; in-turn defers.
3. **Post-send tail results barged/stranded** — gated-closed transcripts now
   have their own routing: covered-by-last-send finals are dropped
   (`gated tail duplicate dropped`), unheard-reply tails run the continuation
   repair then re-flush, late tails become a follow-up send.
4. **Dedup defeated by fillers** — "uh"/"um" inserted by re-recognition broke
   the 4-word prefix match, welding duplicate clauses. FIX: filler-stripped
   comparison (`fillerWords`).
5. **Echo cooldown erased speech** — the 2s post-reply blackout did
   `finals.removeAll()` and fired even with the gate shut. FIX: drop the
   event only, and arm the cooldown only if the mic was live during playback.
6. **Play-worker TOCTOU + false "heard" credit** — epoch re-checked right
   before scheduling, and a cancelled sentence no longer increments
   `turnAudioFinishedCount` (it wrongly disabled continuations).
   `spokenEnd(cancelled:)` logs "play end (cancelled)".
7. **Engine swaps destroyed unsent speech** — every picker change/settings
   apply rebuilds the engine. FIX: `pendingSpeechText` is captured and
   `restorePendingSpeech` re-seeds the new engine (same chat); conversation
   switches preserve it as an "[unsent speech: …]" notice in the old chat.

Verifier corrections worth keeping: the "recognizer lags 4–28s" claim was
confounded — clean-stretch volatile latency is ~1.7–2.1s (still >> 600ms);
the 28s gaps came from **global task starvation** (a 70s session with ZERO
tick heartbeats; a separate `EVENT LOOP STALL 16.6s` was caught by the
watchdog in a ptt session). The stall family is REAL and still unexplained —
it is now the top open item. One finding (watchdog rides the same starved
pool it measures) was refuted as claimed but the underlying starvation
evidence stands. Full audit JSON: the wt7w36juo task output.

### Round 4 (same night): stall countermeasures + toggle semantics

The user's next field session showed the stall family striking directly:
`EVENT LOOP STALL 11.7s` between a PTT release and its flush (send 11.5s
late), an open-mic session where the recognizer emitted one word then froze
18s with heartbeats missing, and a toggle session where they waited for an
auto-send that (by round-3 design) required a second press. Stalls cluster
at session starts — every mode switch restarts the engine and respawns the
kokoro TTS worker, whose model load hammers the CPU; default-priority
cooperative-pool tasks (ticker, STT pump) starve under it. "Transcription
is slow" = delivery starvation, not the model.

- Ticker replaced by a **main-queue DispatchSourceTimer** (traces prove the
  main thread stays alive through stalls — mic/transcript events kept
  flowing), so endpointing/flush/watchdog keep beating under load.
- All pipeline pumps (STT results, claude events, TTS generate, play
  worker) now run at `.userInitiated`.
- stopInternal logs `EVENT LOOP STALL …s at stop` for stalls whose ticks
  never resumed (previously invisible).
- **Toggle mode = mute/unmute**: while unmuted, normal endpointing runs
  (pauses auto-send — what the user expected by "recognising the end of
  talk"); the second press mutes and flushes anything pending. PTT is
  unchanged (release = the boundary).
- Close-flush gains `tailQuiet` (recognizer silent 1.5s after a close ≥
  0.8s old → promote and send; a straggler final runs the gated-tail
  repair) so releases never wait on finals that never come; ceiling 4.5s.

If stalls persist with these in place, next suspects: reuse one TTS worker
across engine swaps (avoid per-switch model reloads), and profile whether
SpeechAnalyzer inference itself gets starved (its results task is ours, but
its internal work isn't).

### Round 5 (same night): the stall mystery SOLVED — App Nap

The next trace showed `EVENT LOOP STALL 43.9s` WITH the main-queue timer —
a GCD main-queue timer can't be pool-starved, so the process itself was
being throttled: **App Nap**. The app is a swift-run GUI app; occlude its
window (the user reads the Claude terminal between tests) and macOS
coalesces its timers and starves its queues — "works, but extremely
slowly", exactly the field feel, and exactly why headless CLI runs never
stalled. Fix (860d4b1): the engine holds a
`ProcessInfo.beginActivity([.userInitiated, .latencyCritical])` token from
start to stop. If any stall EVER reappears with the token held, the
per-round-4 suspects (TTS worker reuse, analyzer starvation) come back.

**Round 6 correction — App Nap was WRONG; the real mechanism is a Darwin
background clamp inherited from `swift run`.** The activity-token build
still stalled 24-54s. An external watcher (log quiet >4s + CPU) ran
`sample` on the app MID-FREEZE: every thread parked (main runloop in
mach_msg, workqueue threads waiting on the kernel, zero inference), while
the user's ongoing speech still got recognized — complete but delivered in
bursts (the realtime audio tap is too cheap to show in samples; recognition
continues out of process). Live `ps` showed **PRI 4** (deep background;
normal ~31) — the whole process was throttled. This also explains the
cleanest split in all the data: direct-binary headless runs NEVER stalled;
every `swift run` app session did. Fix (746220b):
`setpriority(PRIO_DARWIN_PROCESS, 0, 0)` at app init and engine start; the
trace now logs `darwin-bg clamp: before=… after=…` each start — check that
line first in any future stall report, and verify with
`ps -o pri -p <pid>` (should be ~30+, not 4).

**Round 7 — the clamp fix didn't hold either; current theory: runloop
wakeup suppression.** A healthy-priority (PRI 97, clamp clear) session
still froze 12.3s. The invariant across ALL freezes: the process resumes
exactly at user input (keypresses; the user's "when I pressed Send Now it
quickly finished"). Mid-freeze samples: whole process parked, main thread
in _DPSBlockUntilNextEventMatchingListInMode → mach_msg. Reading: an
unbundled GUI binary's runloop wakeups (timers, queued MainActor jobs) get
suppressed until a real input event arrives. Fix attempt (e301f38): the
ticker is a dedicated raw Thread that yields the tick AND calls
CFRunLoopWakeUp(CFRunLoopGetMain()) every 250ms; ticks carry a produced
timestamp and the handler logs "tick consumer lag Ns" — producer-dead vs
consumer-dead is now directly measured.

**Round 8 — CONFIRMED and CURED.** CFRunLoopWakeUp did NOT wake it (the
app parks on the EVENT PORT in nextEventMatchingMask; the user's presses
advanced exactly one word per press = one MainActor job per event-pump
turn). The NSEvent-posting EventLoopWaker (2b853f8 — the Firefox pattern,
Mozilla bug 1690687: post an application-defined event 4×/s while a
conversation runs) cured it, user-verified: "no freezes". PERMANENT FIX
OWED: package a proper .app bundle (normal event-loop treatment), then
delete EventLoopWaker and the engine ticker's CFRunLoopWakeUp line (both
carry REMOVE-WHEN-BUNDLED markers). Bundling needs NO paid developer
licence: a bundle is a folder + Info.plist; ad-hoc codesign suffices
locally. Caveats: TCC may re-prompt for the mic when the ad-hoc signature
changes across rebuilds (fixable with a free self-signed identity), and
managed/MDM machines may have policies about unsigned apps. Round 8 also
applied Apple's recommended recognizer options (forum thread 794720,
Apple engineer response): `.fastResults` reporting +
`analyzer.prepareToAnalyze(in:)` preheat (their measurements: finalization
2.2s → 1.45s average).

**Round 9 — bundled.** `./make-app.sh` assembles `dist/SpeechChat.app`
(no Xcode, no dev licence; Resources/AppBundle-Info.plist; ad-hoc signing
with automatic pickup of a "SpeechChat Dev" self-signed identity when one
exists). The bundle must live in `dist/` — the venv/Resources walk-up
locator reaches project root from there, and `tts_worker.py` rides in
`Contents/Resources/`. EventLoopWaker now **auto-disables inside a .app**
(bundle guard in `start()`) and stays armed for unbundled `swift run` dev
sessions; the engine ticker's dead CFRunLoopWakeUp was removed. Full
bundling/signing/TCC/MDM documentation: docs/BUNDLING.md (also carries the
freeze saga summary). If a freeze is EVER seen from the bundle, the
"bundled = normal event-loop treatment" assumption failed — drop the
bundle guard in EventLoopWaker.start() and re-diagnose.

**Round 10 — bundle theory falsified; waker unconditional.** First bundled
sessions froze identically; the tick instrumentation measured it exactly
(`tick consumer lag 6.8s (produced but not handled)`, burst-drained at a
keypress). The EventLoopWaker's bundle guard is removed — the NSEvent
poke runs in every mode while a conversation is active and is the
STANDING fix (250ms worst-case suppression). Also that round: bundled
claude died instantly on resume — claude keys sessions to cwd and `open`
starts apps at "/"; the app now pins claude's cwd to the project root
when no workspace is chosen, and claude's stderr tail rides in the
died() reason (was discarded). WHY macOS suppresses even a bundled,
latency-asserted, priority-normal app is the remaining open question —
academic while the waker runs; if anyone resumes it: suspects are
occluded-window App Nap overriding beginActivity, and the macOS 26
AppKit UpdateCycle.

**Round 11 (2026-08-26, the decision) — every waker variant exhausted; the
MainActor is unsalvageable for engine work; ACTOR REFACTOR is the path.**
The complete elimination chain, all field-measured on the bundled app:
v2 NSEvent poke (unbundled) seemed to cure it once, then: v3 delivery
counting proved the event pump dequeues our events 4×/s THROUGH a 26.5s
MainActor freeze (received≈posted, so "the app is asleep" is false — only
MainActor JOBS starve); v4 WindowServer-routed CG input events 4×/s → 17.2s
freeze anyway; v5 `needsDisplay` per probe (synthesizing a press's
display-dirtying consequence) → still frozen. Only real user presses drain
it, one queued job per press ("one word per press"). The cooperative pool
(ticker thread, STT pump, claude pump, waker thread) stayed alive through
every single freeze all night. Also learned the hard way: `open` does not
relaunch a running app — three fix builds once sat unused for 20 minutes
of misread field reports; `make-app.sh` now auto-quits the old instance.
User hypothesis "PTT/toggle state leaks into open mic" checked and
acquitted (freezes predate mic modes; lag lines locate the starvation in
the OS scheduler). NEXT SESSION: execute
[ACTOR-REFACTOR-PLAN.md](ACTOR-REFACTOR-PLAN.md) — move ChatEngine onto
its own actor (cooperative pool), UI via a coalescing EngineViewModel;
success metric = the `tick consumer lag` / `EVENT LOOP STALL` lines vanish.

Same trace, second kill: `CONTINUE via=energy lvl=0.0079 floor=0.0010`
right after each reply started — the bot's own playback residue (0.008)
sits ~8x ABOVE this user's speech level (0.001), so energy barge-in
(threshold max(floor*6, 0.006)) cancelled every reply into a re-send loop
("same line came through four times", visible to claude itself). Energy
barge-in now requires `energyInformative` (calibration had ALREADY flagged
energy uninformative on this mic — it just wasn't consulted) and scales
with the calibrated threshold (thr*4) where energy IS usable.

**Round 12 (2026-08-26, overnight) — the actor refactor is IMPLEMENTED
(steps 1–3 of the plan). Field verification is the only thing left.**
`ChatEngine` is now `public actor ChatEngine` running its event loop on the
cooperative pool. It has no `ObservableObject`/`@Published` surface at all;
it pushes immutable `UISnapshot` frames through an `AsyncStream` with
`.bufferingNewest(1)` (latest-wins) into a `@MainActor EngineViewModel`
that SwiftUI and the CLI observe. A starved MainActor now costs display
staleness only — the engine keeps hearing, deciding, and sending. The
control surface (`sendNow/interrupt/micPress/micRelease/micToggle/sendText/
noteExternal`) stayed synchronous and became `nonisolated`, yielding into
the event stream without ever touching the actor. Commits: `9024c8d`
(step 1, EngineViewModel while still MainActor), `19c79b1` (step 2, the
flip), `867ab36` (step 3, AppModel async lifecycle + `.terminateLater`
termination). Full spec, hazard ledger and review disposition:
[actor-refactor-spec.md](actor-refactor-spec.md).

Method note, because it is why this landed in one night without breaking
the field-tuned logic: the design was written, then attacked by three
independent adversarial reviews (concurrency, behavior-preservation, and a
buildability review that applied every edit to a *copy* of the tree and
compiled it). 19 defects were found and fixed BEFORE any real code was
touched — including three that would have shipped bugs: a `withTaskGroup`
termination deadline that provably hangs at Cmd+Q (the group implicitly
awaits its uncancellable child), a lifecycle FIFO that wedges behind the
mic-permission dialog, and the empirical discovery that releasing an
`AsyncStream` continuation does NOT finish the stream on this toolchain
(so `deinit { snapshotOut.finish() }` is load-bearing — without it a
consumer of a dead engine's snapshot stream parks forever).

**What is proven and what is not.** Proven: the package builds with zero
new warnings; `handle(_:)` and `stopInternal()` contain zero `await`; every
decision-logic function (`appendFinalDeduped`, `isContinuation`,
`requiredPauseSeconds`, `recalibrateVoiceThreshold`, `takeUtterance`,
`flushGatedSend`, `openMic`, `closeMicAndSend`, dedup/backchannel helpers)
and the three big handler cases (`.tick` 119 lines, `.micLevel` 49,
`.transcript` 111) are **byte-identical** to `e42dfc4` — the endpointing
was not touched, it was moved; headless CLI sessions run the whole loop
(typed message → SEND → claude → TTS → `play start/end` → reply) with zero
stalls and zero consumer lag. NOT proven, because the machine was muted
and the user asleep: anything acoustic (mic → STT → endpoint fire), the
GUI swap/termination probes (§D3 of the spec), and the actual freeze cure.

**NEXT SESSION — do these in order:**
1. **The bundle is CURRENT — just launch it.** `dist/SpeechChat.app` was
   rebuilt 2026-08-26 03:42, after the last commit (03:34), and verified to
   contain the round-13 instrumentation (all five `ui …` line formats are
   present in the binary). It was left running. Only rebuild if you commit
   further changes — and if you do, remember `open` does NOT relaunch a
   running app; `make-app.sh` quits the old instance for you. Always check
   the bundle's build time against `git log -1` before believing a field
   result: this project has already lost 20 minutes to testing a stale
   binary once.
   So: go straight to a real conversation with the window OCCLUDED behind
   another app while talking — the historical trigger. Success = NO `tick
   consumer lag` and NO `EVENT LOOP STALL` lines in the new session's slice
   of the flight recorder (that already held in the round-12 field session).
   The display question is what round 13 instruments — read the outcome key
   below against the trace afterwards.
1b. **Quit the app once with Cmd+Q while a conversation is LIVE.** The
   idle-engine half of this was already checked overnight: the app exits in
   <1s with no hang and no orphans, which settles spec finding B3's main
   risk (SwiftUI's `@NSApplicationDelegateAdaptor` DOES forward
   `applicationShouldTerminate` and `.terminateLater` does not deadlock).
   What is still untested is subprocess cleanup at quit, because an idle
   engine has no `claude`/`tts_worker` to clean up. So: press Start, talk
   once, then Cmd+Q. Failure signature: the app window closes but a
   `tts_worker.py` or `claude` process survives (`pgrep -fl tts_worker`),
   or the app hangs at quit.
   If it hangs, the fix is in spec §3b; if subprocesses survive, cleanup
   silently degraded to the old `applicationWillTerminate` flush.
2. Confirm earcons still sound during an occluded stretch (they run on the
   actor deliberately, never hopped to main — that is the point).
3. The `EventLoopWaker` is NO LONGER slated for deletion (step 5 of the
   plan is withdrawn). Round 12 gave it a second, load-bearing role: its
   4×/s `applicationDefined` events are the CARRIER for the UI rescue path
   — ChatView's monitor calls `EngineViewModel.drainLatest()` on each one,
   which is how the transcript mirror can advance while the VM's queued-job
   pump is starved. `noteExternal` / `.appNote` likewise stay: they are the
   transport for the `ui rescue leading` / `ui pump revived` /
   `ui snapshot lag` / `ui render stale` / `ui render observed`
   instrumentation. Deletion becomes possible only if
   the rescue is shown to be unnecessary (the OS pathology is cured) or
   dead (Outcome D below), and then only together.
4. Spec §E.2 lists nine deliberately accepted behavior deltas (e.g. status
   lags one MainActor drain; a fast Stop-then-click calls `stop()` twice).
   Read it before filing any of them as regressions.

### Round 16 (2026-08-27 evening): two new bugs diagnosed — TCC kills the bundle's claude; the self-barge-in is not a regression

Diagnosis only — no code was changed in this round. Three parallel
investigations were run and reconciled; every claim below was re-verified
against the source, the recorder, or a command actually run. Two claims from
the investigations did NOT survive reconciliation; they are called out inline
so nobody re-adopts them.

#### BUG 1: `clde FAILED exit status 1 — error: An internal error occurred (EPERM)` under the app bundle only

**Root cause (high confidence): macOS TCC denies SpeechChat.app access to
iCloud Drive, where the pinned workspace (the Obsidian vault) lives.** The
claude child is TCC-attributed to the app as its responsible process; its
startup read of the cwd gets EPERM and claude 2.1.220 treats that as fatal.
Under `swift run` the responsible process is iTerm, which already holds the
grant — that is the entire difference.

What was measured, and what it proves:

- **The PATH / stale-nvm hypothesis is DEAD. Do not resurrect it.**
  `resolveClaudeExecutable()` (ClaudeStream.swift:150-161) tries four
  hardcoded absolute paths BEFORE consulting `PATH`, and the first —
  `/opt/homebrew/bin/claude` → `Caskroom/claude-code/2.1.220/claude`, a
  native arm64 Mach-O, not a node launcher — exists and wins in every
  context. The stale `~/.nvm/.../v23.11.0/bin/claude` (v1.0.9) is only
  reachable via the PATH tail, which is never consulted. tccd logs confirm
  the bundle-launched child was the same 2.1.220 binary the terminal uses.
  launchd's minimal environment was also ruled out directly: `env -i
  PATH=/usr/bin:/bin HOME=...` from the terminal, cwd = the vault,
  initializes fine.
- **Workspace correlation** (re-verified from `conversations.json`
  `configSnapshot`): every failing conversation — `d88372b5` (read-only) and
  `d2f2324c` (edit) — has `workspaceDirectory` = the iCloud vault under
  `~/Library/Mobile Documents`. Capability level is irrelevant, so
  `restrictionArguments` is not the cause.
- **The tccd smoking gun** (unified log, 19:16:35, matching the failure
  burst at recorder lines 21702-21745): a `kTCCIndirectObjectFileProviderDomain`
  request for iCloud Drive with `accessing=com.anthropic.claude-code` and
  `responsible=local.speechtest.app`, and "Prompting for access ... by
  SpeechChat". The identical request 44s later produced NO prompt line —
  consistent with a recorded denial, which is why it "always" quits now. At
  19:18:03 the swift-run binary shows `responsible=com.googlecode.iterm2`.
- **The exact signature was reproduced deliberately**: the same claude, cwd
  = the vault, under `sandbox-exec` with `(deny file-read* (subpath
  "/Users/hevi/Library/Mobile Documents"))` dies with byte-identical stderr
  (`error: An internal error occurred (EPERM)`, exit 1). Control: a
  chmod-311 cwd (EACCES, plain-permission flavor) does NOT kill claude — the
  signature is specific to sandbox/TCC-style EPERM.
- Commit forensics independently cleared the whole day's range: no commit
  since `66f83db` touches `ClaudeStream.swift`, `make-app.sh`,
  `Package.swift`, any plist, or `scripts/`. The bundle itself is current
  (binary mtime 19:19:15, 14s after the `fb10205` merge).

What to do next, in order of value:

1. **User action (required — the denial is persisted):** `tccutil reset
   FileProviderDomain local.speechtest.app`, relaunch the bundle, click
   Allow on the iCloud Drive prompt. Alternative: add SpeechChat under
   System Settings → Privacy & Security → Files & Folders (or Full Disk
   Access). Keep make-app.sh's stable "SpeechChat Dev" signing identity —
   it is what makes the grant survive rebuilds; ad-hoc signing would
   invalidate it every build.
2. **Code fix, at the workspace guard in `ClaudeStream` (lines ~110-118),
   NOT in `resolveClaudeExecutable` and not the environment.** The current
   guard uses `FileManager.fileExists`, which SUCCEEDS under TCC denial
   (stat is allowed; read is blocked), so the app happily spawns claude
   into a directory it cannot read and gets an opaque child death. Replace
   with an actual readability probe
   (`FileManager.default.contentsOfDirectory(atPath:)`): in-process it
   triggers the TCC prompt attributed to SpeechChat itself, before spawn,
   and on failure can throw a clear "workspace is not readable — grant
   SpeechChat access in System Settings → Privacy & Security → Files &
   Folders" instead.
3. `Resources/AppBundle-Info.plist` carries only mic + speech-recognition
   usage strings; add the Files & Folders ones
   (`NSFileProviderDomainUsageDescription`, optionally Documents/Desktop)
   so the prompt has proper wording.

Residual uncertainty (small, does not affect the diagnosis): the stored
`auth_value` in TCC.db was not read (terminal lacks Full Disk Access), so
"denied is persisted" rests on the absent second prompt line plus "always
quits". `sudo sqlite3 ".../com.apple.TCC/TCC.db" "select
service,client,auth_value from access where
client='local.speechtest.app'"` settles it (0 = denied) if anyone cares
before the reset.

#### BUG 2: barge-in on the assistant's own voice — NOT a regression; environmental loudness on top of a structural 4-char gate

**Verdict: today's commits did not cause it.** Three independent
exonerations of the earcons commit (`a288d76`), each verified:

1. **Onset predates the commit.** The "My favourite" ×2 and "The capital"
   self-barge-ins (recorder lines 19213, 19225, 19300) belong to claude
   session `d2f2324c`; its transcript jsonl mtime is **18:30:20**, and
   `a288d76` was committed **18:41:22** (both re-checked this round). The
   bug fired before the commit existed.
2. **Inverted A/B already in the recorder:** the "Paris"/"Paris..." run
   (lines 21569-21582) has no cue lines; the cues-ON sessions in the same
   block played clean.
3. **Fresh A/B run this round:** 2× cues-on + 2× cues-off headless probes
   at 63% output — zero echo transcription in all four. The symptom is
   stochastic and volume-dependent, not cue-dependent. The `a288d76` diff
   also has no mic-path surface (NSSound on system output; a write-only
   counter; `Earcons.play` moved OFF the engine actor).

The symptom is in fact long-standing and intermittent — an earlier
via=speech self-barge-in at line 11595 ("Also") and energy-path ones at
9028, 11498, 15651, 18676 predate everything in today's range.

**What actually changed today: loudness.** Round 11 measured playback
residue ~0.008 vs user speech ~0.001. Today's sessions: speech median
0.023-0.028 and playback-time `lvl95` 0.075-0.12 (vs 0.03-0.06 in the
clean era) — mic pickup ~10-25× the round-11 baseline (input volume is at
100). AEC IS engaged — proven by the code path itself: `handle(.transcript)`
has `if speaking, !aecActive { return }`, so a text barge-in firing while
`spk=1` is a proof that `aecActive == true`. AEC residue at today's pickup
intermittently crosses the recognizer, and the bot's first transcribed
word does the rest.

**Mechanism, from the source (ChatEngine.swift, `handle(.transcript)`,
~1147-1204), for `BARGE-IN [spk=1 turn=0] via=speech "Paris"`:**
echoCooldown drop requires `!aecActive` — skipped; not a backchannel; mic
open → the `speaking || inTurn` branch; `!aecActive` return skipped (AEC
on); `guard text.count >= 4` — "Paris" clears it; `isContinuation()` false
→ `bargeIn`.

**Reconciliation note — a forensics claim that did NOT survive:** it was
argued that kokoro's `turnDone`-before-`play start` ordering "strips off
the only length guard" (the 12-char gate) by making `inTurn` false early.
Wrong on both counts, per the source and the trace: the 12-char gate reads
`if inTurn, !speaking, !isContinuation(), text.count < 12` — it requires
`!speaking`, so it is UNREACHABLE whenever `speaking == true`, regardless
of `inTurn` or event ordering. And in the Paris trace `turnDone` (8.62)
actually landed after `play start` (8.30) anyway. The vulnerability is
structural: **while the bot is audibly speaking, the only barrier between
AEC residue and a barge-in is 4 characters.** The Round 15 ordering race is
real but irrelevant here.

Candidate fixes, ranked (barge-in must keep working — the two genuine
barge-ins in the newest sessions, "I don't actually..." and "What's
happening", worked exactly as designed):

1. **Self-echo matching (recommended).** The engine knows the reply text it
   is speaking (`transcriptLog.appendText` accumulation ~line 1496;
   sentences yielded to TTS ~1499). On the speaking path, before
   `bargeIn`, drop the event if `dedupNormalize(text)` is a
   substring/fuzzy-prefix of the normalized current reply, and log
   `self-echo dropped: ...`. Preserves barge-in for any words that are not
   the bot's own — including "stop". Risk (narrow): a user deliberately
   parroting the bot's exact opening words is ignored; energy barge-in and
   the mic press still work. Touches no endpointing/dedup decision logic.
2. **Raise the while-speaking gate 4 → ~12 chars — stopgap only,
   alongside #1.** "My favourite" kept growing past 12 as the echo
   continued, so alone it merely delays the failure, and it costs ~a word
   of latency on real barge-ins.
3. **Energy corroboration for text barge-in — REJECTED by measurement:**
   residue measures ABOVE user speech on this hardware (0.08 vs 0.023
   today; 0.008 vs 0.001 in round 11). An energy check passes for echo and
   would sooner block the real user. This is the same trap round 11
   documented; do not rediscover it.
4. **Ignore mic while speaking — REJECTED:** deletes barge-in, which the
   user relies on.
5. **Environmental, tell the user:** input volume is at 100 and speech
   pickup is ~25× the round-11 baseline; lower output / headphones makes
   the symptom vanish (four clean probes at 63% output this round).

#### Instrumentation gaps to close regardless

1. **`aecActive` never reaches the trace, and AEC-enable failure is
   swallowed silently** (`startPipeline`, ChatEngine.swift ~739-747:
   `catch { aec = false }` with no log). Add a failure log and one line
   `aec requested=... active=...` after the assignment. This round had to
   PROVE aec was on via a control-flow argument; one log line makes it
   readable.
2. **The recorder cannot attribute a session to a process.** `=== engine
   start` (ChatEngine.swift:417) logs neither pid nor executable path,
   while the bundle and swift-run share one log file. In the EPERM region
   failing and succeeding sessions alternate seconds apart,
   unattributably. Log pid + `Bundle.main.bundleIdentifier` (or argv[0]).
3. **`bc4ed5f` removed the only cue instrumentation** (`cue ready`, `cue
   reply-done [played=n/m]`). A trace can no longer show whether/when the
   end-of-reply cue fired, so no earcon can be correlated with an adjacent
   barge-in or calibration shift. It was also the only build-provenance
   marker in the log. Restore both lines (or a build-id line at engine
   start).
4. **The workspace guard trusts `fileExists`** — see BUG 1 fix #2; it is
   an instrumentation gap too (the child dies with an opaque error instead
   of the app naming the real problem).

#### Not explained by any of the above — open items

- **The old `No conversation found with session ID: 4288dcd5...` deaths**
  (recorder lines 7308-7313) and the bare `clde FAILED exit status 1` at
  line 5641 are DIFFERENT failures, undiagnosed, in conversations without
  a workspace. Not today's bug; don't conflate them with EPERM.
- **The new earcons were never field-tested in the mode they matter in.**
  Both verification probes ran `--mic ptt`; the cues play via NSSound on
  the SYSTEM output, outside the VPIO reference stream, so they are NOT
  echo-cancelled — and `.replyDone` lands exactly at the return to
  listening with the default open mic, while `.ready` (t≈0.94s) plays into
  the noise-floor calibration window and could bias `floor`/`CALIBRATE`.
  Neither can transcribe as "Paris"/"I don" (percussive, non-speech; no
  run shows a cue transcribed), so neither is BUG 2's cause — but both are
  untested real-mode audio-path side effects awaiting one open-mic run
  with cue logging restored (gap #3).
- **When exactly the mic pickup jumped ~10-25× is not in the recorder.**
  The loudness explanation is measured at both endpoints (round 11 vs
  today) but the transition itself — input volume raised to 100? different
  mic? — is unlogged. If self-barge-in returns after fix #1 lands, check
  the heartbeat `lvl` stats before blaming code.
- The Round 14 open bug (reply spoken, bubble never shown) is untouched by
  all of this and remains open.

### Round 15 (2026-08-27): two new earcons, and a backend-dependent turn-end race

Added the two missing state cues — `.ready` when the pipeline comes up, and
`.replyDone` when a reply finishes playing — in
[PR #2](https://github.com/hevi-public/natter/pull/2). The sounds are the
boring part. Proving the second one surfaced an ordering fact that outlives
this feature.

**`clde turnDone` and the last `play end` are NOT reliably ordered. Which one
arrives first depends on the TTS backend and the length of the reply.**

Under `--engine apple`, across every run, the turn-done event always landed
while audio was still playing:

```
 8.25 play start
 8.74 clde turnDone err=false
10.15 play end
```

Under kokoro, a short second-turn reply ("Stopped.") came back the other way
round — synthesis started late, playback finished, and the CLI's result event
trailed it by 0.21s:

```
22.00 SEND stop
24.61 play start
26.50 play end                       <- audio done FIRST
26.71 clde turnDone err=false
```

So "the assistant has finished its turn" cannot be keyed off either event
alone. `cueIfSpeechFinished()` (ChatEngine.swift) is therefore called from
BOTH `.spokenEnd` and `.claudeTurnDone` and gates on the conjunction —
`!inTurn` AND `!speaking` AND every produced sentence played
(`turnAudioFinishedCount >= turnSentenceCount`) AND at least one actually
heard. Whichever event lands second is the one that passes; a `pending` flag
makes it fire exactly once. Had it been hooked to `.spokenEnd` only — the
obvious single place — that kokoro reply would have ended in silence, and the
bug would have been backend- and length-dependent, i.e. exactly the kind that
survives a hundred manual tests.

**Anything future work adds at end-of-turn inherits this.** A "your turn"
haptic, a mic auto-reopen, an idle timer, a transcript finalization — all of
them need the same two-sided check, not `case .claudeTurnDone`.

Two smaller notes from the same work:

- `turnSentenceCount` was write-only and had a hole: the trailing-sentence
  flush in `.claudeTurnDone` yielded a sentence without counting it. Now
  fixed, because the cue compares against it. Anything else that starts
  reading that counter should know it was only made honest in this round.
- `Earcons.play` now hops onto its own `userInitiated` queue. `NSSound.play()`
  was already async, but `NSSound(named:)` is a blocking lookup and both new
  call sites sit on the engine actor's event loop — the one place this
  project has repeatedly paid for blocking. The three original cues are
  otherwise untouched (same names, same volumes).

Verified on both backends with `verify-typed.sh` and a barge-in probe: session
start cues once; a six-sentence reply cues once at `played=6/6`, not six
times; a barge-in mid-reply cues not at all (`play end (cancelled)`), while
the following completed turn cues normally; `--cues off` silences all five.
Every run `TYPED LOOP OK`, zero `EVENT LOOP STALL`, zero `tick consumer lag`.

The cue sites deliberately ship WITHOUT flight-recorder lines — the traces
above came from temporary `log()` calls, reverted before merge. If you need
to re-observe the cues, re-add them the same way; the trace's job is the
event loop, not the speaker.

### Round 14 (2026-08-26 morning): FIELD-CONFIRMED — the freeze is CURED, and the rescue works

The user ran the historical trigger for real: talking while the app was
occluded behind another window AND while switching desktops. Trace preserved
at `traces/2026-08-26-round13-occluded-confirmed.log` (191s, 3 sends).

**Engine — cured, definitively.** ZERO `EVENT LOOP STALL`, ZERO `tick consumer
lag`, and 18 heartbeats at *exactly* 10.04s intervals with no drift across the
whole session, straight through occlusion and desktop switches. Calibration
held at `thr=0.0052-0.0054/cal` with `spN=386`. This is the metric round 11
set as the success criterion, met in the field. The user's words came through
"in one clean flow" — no choppy fragments, no lost turns.

**The UI rescue WORKS — outcome B.** This was the ~45%-confidence bet, and it
paid: SwiftUI does paint from data applied on the NSEvent-monitor path while
MainActor jobs starve.
- `ui rescue leading n=3..9 for=1.0..7.3s` × 10 — the pump starved for
  stretches up to **7.3 seconds** and the rescue kept the mirror moving.
- `ui pump revived after rescue covered n=N frames` × 6 — clean handoff back.
- `ui snapshot lag` = **0**: no frame ever sat unapplied >1s. The mirror was
  never stale, despite the pump starving repeatedly.
- `pumpGaps=0`, `received=719/posted=720` — the monitor ran throughout, so the
  round-11 premise generalizes. `loopObs` climbed to 8189 (~250-800 per 10s):
  common-mode `.beforeWaiting` observers fire, so CA commits are possible —
  which is *why* rendering worked.

**The seq guard earned its place.** `skips=` climbed 2→3→4→5→6→11: eleven times
a starved pump resumed holding an OLDER frame and tried to apply it after the
rescue had already applied a newer one. Without the monotonic `seq` guard added
in design review, the transcript would have visibly rolled BACKWARD eleven
times in this one session.

**Residual bug (deferred by the user): a reply is spoken but its bubble never
appears.** Seen on the final turn. Important: this is NOT MainActor starvation
— the trace is completely clean there. Last `ui` line is at 105.8s; the missing
turn ran 164.7-186.4s with zero rescue activity, zero lag, `ui render stale`=0.
The engine's view of that turn is *complete and correct*: deltas streamed,
`clde turnDone err=false` at 164.65, three sentences played to 186.36. So the
transcript held the text and the snapshot carried it, yet no bubble.
Next steps when picking this up, in order:
1. Suspect the render leg, not the data leg. `ui render stale` never fired,
   which means the `pendingRender` bookkeeping never armed for that frame —
   find out why (is it armed only on transcript-revision change? did the final
   `markAssistantTurnComplete` bump `revision` but not `structureRevision`?).
2. Check `ChatView`'s `.animation(value: transcript.map(\.id))` and
   `.onChange(of: viewModel.transcript)` — an assistant turn that GROWS by
   deltas keeps the same id, so a view keyed on ids may not re-render growth
   while occluded (occluded-window update throttling was flagged as an
   ambiguity in the round-13 audit and is the leading suspect).
3. Only then consider forcing a display update from the monitor.

#### Round 14 addendum: quit-during-active-session (B3 fully CLOSED, two limitations found)

The user ran the last open check — Cmd+Q with a LIVE engine. Trace:
`traces/2026-08-26-round14-quit-during-active-session.log`.

**Subprocess cleanup CONFIRMED.** `pgrep -fl tts_worker` during the session
showed the Kokoro worker running; immediately after the quit it was empty.
Spec finding B3 is now closed in full: SwiftUI forwards
`applicationShouldTerminate`, `.terminateLater` does not deadlock, and the
terminal `stop()` really does reap the subprocesses.

**But the user observed: "it waited, TTS started talking, then it cut off and
quit."** The trace explains it exactly, and it is NOT a termination bug — it is
MainActor starvation again, in a place we had not considered:

- The pump was starved **18.8 seconds continuously** (12.1s → 30.9s:
  `ui pump revived after rescue covered n=5 frames for=18.8s`).
- Throughout that window the ENGINE was flawless (0 stalls, 0 consumer lag):
  it endpointed at 23.98, SENT, got claude's reply, and started playing at
  29.25 — all AFTER the user had asked to quit.
- The MainActor drained at 30.89, and the engine stopped at 30.89 — the same
  instant. The quit had been sitting starved the whole time.

Two real limitations follow, both consequences of the refactor working:

1. **The 3-second termination deadline cannot fire during MainActor
   starvation, because the deadline is itself a MainActor job**
   (`Task { @MainActor in try? await Task.sleep(...) }`). It protects against a
   wedged *engine* stop — its design intent per review finding P1 — but NOT
   against a starved MainActor, which is the more common case. Note
   `applicationShouldTerminate` itself DOES run promptly: like the NSEvent
   monitor, it arrives via AppKit's event dispatch, not the queued-job path.
2. **Nothing tells the engine to stop taking new turns when the user asks to
   quit.** `isTerminating` (added for review finding F9) gates AppModel
   construction and auto-restart, but the engine is on its own actor and
   happily endpointed, sent a fresh utterance to claude, and began speaking a
   reply ~5s after the quit request.

**Fix when picking this up** (small, and it follows from the architecture):
since `applicationShouldTerminate` runs promptly even during starvation, have
it synchronously call a NEW `nonisolated` engine method — same shape as the
existing control funcs, yielding into the event stream the actor drains
promptly — that stops playback and refuses new sends immediately. The quit then
FEELS instant (audio stops at once, no new turn is started) even if process
exit still waits for the MainActor to drain. Do not try to make the deadline
itself starvation-proof by hopping it off-main: `reply(toApplicationShouldTerminate:)`
must be called on the main thread anyway.

### Round 13 (same night): UI rescue path + three-leg UI instrumentation

Round 12's actor refactor worked: a 161s field conversation logged ZERO
`EVENT LOOP STALL` and ZERO `tick consumer lag`, heartbeats at exactly
10.04s, calibration locking, endpoints `via=both`, barge-in fine. Voice
was flawless. **But the user's screen was stuck** — transcript bubbles
appeared all at once only when they pressed Stop. The MainActor starvation
(the OS pathology) was never cured and was never claimed to be; the
refactor moved its cost from voice to display only, as intended. What
shipped this round attacks the remaining display half.

Mechanism: `EngineViewModel`'s pump is a `Task { @MainActor … for await }`
— a queued MainActor job, so it starves with everything else. But round-11
waker-v3 data shows ChatView's NSEvent monitor closure RUNS 4×/s straight
through freezes (the waker thread computes `posted - received` OFF-main
every 250ms and saw no gap through a 26.5s freeze). So the engine now also
publishes every snapshot into a nonisolated `LockedBox`, and the monitor
calls a synchronous `EngineViewModel.drainLatest()` that applies it through
the SAME `apply()` — bypassing the starved queue.

**This is instrumentation that happens to carry a plausible cure, not a
fix.** Whether SwiftUI then actually PAINTS was assessed at ~45% and CANNOT
be verified without a real talking session. So three legs are measured
independently, all gated at >1.0s lag and rate-limited 2.0s (so a healthy
session and both verify scripts emit ZERO new lines):

```
ui snapshot lag 12.3s via=pump seq=142 rev=57 skips=0 (emitted but not applied)
ui rescue leading n=12 for=3.1s seq=142 rev=57 (pump starved; rescue moving the mirror)
ui pump revived after rescue covered n=104 frames for=26.2s skips=1
ui render stale 8.2s rev=57 (applied but not rendered)
ui render observed rev=57 after=26.0s emitLag=0.2s
waker: posted=120 received=118 pumpGaps=0 loopObs=486
```

- **emit → apply**: `ui snapshot lag`, with `via=pump|rescue` naming which
  path moved the mirror.
- **apply → SwiftUI update pass**: `ui render stale` / `ui render
  observed`, driven by ChatView's `.onChange(of: viewModel.transcript)`,
  which runs inside the update transaction. Proves the view graph consumed
  the data — NOT that pixels changed.
- **commit capability**: `loopObs=` in the waker line counts main-runloop
  `.beforeWaiting` fires in common modes — the precondition for CA commits.
  Passive counting only; this is NOT another CFRunLoopWakeUp attempt (that
  was falsified in rounds 7-8).

Idle false-positive found during implementation and fixed: the engine emits
only when UI state moved, so in a quiet stretch the rescue box legitimately
holds a frame many seconds old. Re-applying it 4×/s is a harmless no-op,
but measuring its `age` is not — it would have logged `ui snapshot lag`
every 2s throughout every healthy idle period. The lag check is therefore
gated on `s.seq > lastAppliedSeq` (genuinely new frame), which is also what
keeps a pump re-delivery of an already-rescued frame from double-counting.

**Silent-success hole found in the adversarial audit and fixed** (this is
why `ui rescue leading` / `ui pump revived` exist): a WORKING rescue
applies every frame within ≤250ms of emission, so the `age > 1.0s` lag
gate can NEVER fire via=rescue — and with `.bufferingNewest(1)` the pump
has no backlog of old frames to log at freeze end either (its single
in-flight frame is stale-dropped silently by the seq guard). Net: a fully
rescued 30s freeze would have produced ZERO lines, making success
indistinguishable from "no freeze happened". The fix instruments the thing
that actually distinguishes them: `rescueLeadRun`, a count of consecutive
genuinely-new frames applied via rescue with NO intervening pump apply.
A run of 3+ (~750ms of pump silence while frames flow) is starvation by
definition and unreachable healthy (the pump normally applies within ms of
each yield; the waker race can cost it a frame once, not thrice). It logs
`ui rescue leading` rate-limited 2s in REAL TIME (actor-stamped via
.appNote), and the first pump apply of ANY frame afterwards logs
`ui pump revived after rescue covered n=… for=…s` — the durable record of
the freeze's span, stamped exactly at drain. Second audit fix:
`ui render observed` was gated on `emitLag > 1.0`, but rescue-applied
frames have emitLag ≈ 0.25s — the promised freeze-end confirmation
(Outcome C resolving) was unreachable. Now gated on
`after > 1.0 || emitLag > 1.0` (apply→render stall OR starvation-era
apply); still silent healthy.

Ordering hazard found in review and fixed: the pump can be resumed with
frame N, starve, and apply it AFTER the rescue applied N+k — rolling the
transcript backward. `UISnapshot.seq` + a monotonic `guard s.seq >=
lastAppliedSeq` in `apply()` prevents it; `skips=` in the lag line proves
the guard catches real out-of-order frames.

**HOW TO READ THE NEXT TRACE** (user's slice of `engine-debug.log`):

- **A — no freeze.** No `tick consumer lag`, no `ui rescue leading`, no
  `ui snapshot lag`, no `ui pump revived`. Rescue never exercised; proves
  nothing about it. (Engine-side result re-confirmed for free.)
- **B — rescue works.** `ui rescue leading n=… for=…s` lines DURING the
  conversation (actor-stamped ≈ real time, growing `n`/`for`), NO
  sustained `ui render stale`, one `ui pump revived after rescue covered
  n=… for=…s` at the moment the user pressed Stop / focused the window,
  and the user saw bubbles appear live while occluded. NOTE: `ui snapshot
  lag via=rescue` will NOT appear in this outcome — a working rescue keeps
  emit→apply age under ~250ms by construction; its absence is expected,
  not evidence against. The waker+rescue is the standing UI fix; close
  the display bug.
- **C — applies but doesn't render.** `ui rescue leading` during the
  freeze PLUS repeated `ui render stale Ns rev=…` (both real-time), then
  at freeze end `ui pump revived …` and a single `ui render observed
  after=Ns` where `after` ≈ the freeze length. Caveat before concluding C:
  macOS may throttle SwiftUI update passes for fully-occluded windows even
  without starvation — if `ui render stale` appears WITHOUT `ui rescue
  leading` alongside it, suspect occlusion throttling, not the freeze.
  Split on `loopObs` (waker stats line, off-main, alive during freezes):
  - grew ~4+/s through the freeze → CA COULD commit; the block is
    SwiftUI/UpdateCycle scheduling its update as a starved job. Only THEN
    is the next candidate justified: force the hosting view's update
    synchronously from the monitor after `drainLatest()`.
  - flat through the freeze → the loop cycles in a non-common mode that
    delivers events but never reaches `beforeWaiting`; CA commits are
    impossible and no SwiftUI-side trick can paint. Document and STOP
    iterating on rescue variants; the pathology must be attacked at the OS
    level.
- **D — monitor didn't run.** No `ui rescue leading` during the freeze; at
  drain time `ui snapshot lag … via=pump` with a large age (expect 1-2
  lines, not a burst: `.bufferingNewest(1)` leaves the pump only its one
  in-flight frame — carrying the freeze-length age — plus the newest;
  possibly `ui render observed … emitLag=Ns` right after); `pumpGaps` > 0
  / `received` flat in the waker lines. The round-11 premise did not
  generalize. The rescue is dead as designed; the pump-side lag line
  remains as the permanent instrument.
- **E — pump healthy but UI still reported stale.** No `ui rescue
  leading`, no lag lines at all, yet a stuck transcript. Check `ui render
  stale`: present → C's analysis without pump starvation (mind the
  occlusion caveat above); absent → the whole chain was live, so
  re-examine the report. **Check `=== engine start` timestamps against the
  bundle build time FIRST** — running a stale bundle is this project's
  historical trap.

Cross-checks: `skips=` > 0 (in lag or revived lines) proves the seq guard
caught a real out-of-order pump frame — expected ~1 per covered freeze
(the pump's in-flight frame). `ui rescue leading` timestamps should sit
BETWEEN heartbeats, not bunched at drain — that interleaving is the proof
the .appNote path stamped them in real time.

## The state machine (all in Sources/SpeechChatCore/ChatEngine.swift)

Event loop runs on the `ChatEngine` **actor** (cooperative pool) since
round 12; events from detached pumps (mic tap, STT results, claude
stream-json, TTS play worker, 250ms ticker thread, key/UI events).
Key state: `finals[]` (finalized STT segments, deduped), `volatileText`
(display-only, never sent), `speaking` (reply audio playing), `inTurn`
(claude turn in flight), `lastSentUtterance`/`lastSentFinals` (for
continuation restore; survive turnDone deliberately),
`turnAudioFinishedCount` (reply sentences fully played since last send),
`epoch` (bump invalidates queued/playing TTS), `lastActivity` (changed-text
timestamp), `lastVoiceAt` (energy timestamp), `noiseFloor` (EMA of quiet
buffers only).

Turn flow: tick fires send when silence criteria met → `sendUtterance`
(bubble appears, Pop earcon, claude.send) → deltas stream → sentences → TTS
worker → play worker → spokenStart/End. Resumed speech within
`newThoughtSeconds` of send while `turnAudioFinishedCount == 0` =
**continuation**: cancel turn + audio invisibly, restore segments into
`finals`, merge, re-send. Otherwise = barge-in (`[interrupted]`).

## Everything shipped so far (chronological, all committed)

1. Mono channel-0 extraction (VP gives 9-channel input; downmix = silence).
2. Finalized-text-only sends (volatile duplicates on merge).
3. Fixed-format player + per-file conversion (rewiring a running engine
   killed the mic tap — found by the app's own agent session).
4. Word-level fuzzy dedup for re-emitted finals (4+ identical leading words
   = re-emission; replace/skip), applied to EVERY path into `finals`
   including volatile promotion (raw promotion was the last dup source).
5. AVAudioEngineConfigurationChange handling (earphone swaps stopped the
   engine silently → reinstall tap for new format + restart + Purr earcon).
6. Smart pause (linguistic endpointing) — DISABLED at user request, kept
   behind `ChatEngine.smartPauseEnabled = false`.
7. Audio-silence endpointing (this round): `max(voiceIdle, textIdle)` —
   fixed the 70Hz volatile-flood starvation but introduced the calibration
   problem above.
8. Continuation redesign: boundary = "no reply audio heard" within window
   (not generation progress); invisible repair (both bubbles withdrawn);
   works across turnDone for queued-but-unheard audio.
9. Robust claude resolution: launch a concrete executable
   (/opt/homebrew/bin/claude first), never `env claude` — a stale nvm
   install under node v14 shadowed the real one and crashed every fresh
   session. Model picker uses exact IDs (alias resolution 404'd via the
   stale binary; `claude-fable-5[1m]` default is FINE via the real one).
10. Earcons (Pop=sent, Basso=failure, Purr=mic recovered), NSSound-based so
    they survive engine death. `config.auditoryCues`.
11. Flight recorder: `~/Library/Application Support/SpeechChat/engine-debug.log`.

## The flight recorder (read this FIRST when debugging)

One line per meaningful event: `stt vol/FINAL [spk turn fin] text`, `SEND`,
`CONTINUE`, `BARGE-IN`, `PROMOTE`, `play start/end`, `clde …`, `AUDIO CONFIG
CHANGED`, `tick alive [... tIdle vIdle floor]` every ~10s. Sessions append;
`=== engine start/stop` delimit. Rotates at 2MB. Known blind spot: mic
LEVELS aren't logged (only the derived floor in heartbeats) — consider
logging level percentiles per heartbeat for the calibration work.

## Test recipes (headless)

- **No-audio full loop (preferred; works muted and unattended).** Piped
  stdin is line-oriented since `34dde1b`: a blank line quits, a
  whitespace-only line is the Space gesture, anything else is a typed
  message through the same `userText` path as the app's text field.
  ```
  ( { sleep 5; printf 'What is the capital of France?\n'; sleep 30; printf '\n'; } \
      | ./.build/debug/speechtest chat )
  ```
  Exercises SEND → claude → TTS → `play start`/`play end` → reply. Playback
  still runs while the Mac is muted (muting affects audibility, not the
  audio graph), so the trace is complete. This skips the mic/STT/endpoint
  leg — that still needs a human or the acoustic recipe below.
- **Run anything turn-related against BOTH backends.** `--engine apple` and
  kokoro order `clde turnDone` against the last `play end` differently
  (round 15), and apple is ~3x faster per sentence, so timing-sensitive logic
  can pass on one and fail on the other. `scripts/verify-typed.sh` takes
  passthrough args: `scripts/verify-typed.sh 25 --engine apple --mic ptt`.
- **Add `--mic ptt` to any speaker-audible probe.** With an open mic the
  engine hears its own playback and barges in on itself mid-reply — it
  happened twice in one round-15 run and looks alarmingly like a bug in
  whatever you are testing. The gated mic removes the loop; typed stdin still
  drives the full send path.
- Isolate one run's lines from the flight recorder by BYTE OFFSET before and
  after (the user's bundled app appends to the same file). The overnight
  round-12 scripts did exactly this; re-create them if the scratchpad was
  wiped — they are ~40 lines of shell.
- Mic check: run the scratchpad `mictest` binary (zeros = TCC denied for the
  shell's host app; the user re-grants via System Settings).
- Voice loop: generate sample (`speechtest speak "…" --out sample.wav`),
  then: `( { sleep 40; printf '\n'; } | .build/debug/speechtest chat
  --aec off > out.txt 2>&1 &); sleep 6 && afplay sample.wav && sleep 26`.
  NOTE: `--aec off` ignores the mic while the bot speaks — resume-during-
  playback can only be tested with AEC on = a real human in front of the app.
  NOTE: the user's live app session shares the mic and log — check for
  interleaved sessions, don't run speaker tests while they're testing.
- The scratchpad is periodically wiped; regenerate samples, don't assume.

## Environment gotchas (cost hours today)

- PATH has eight stacked nvm dirs, **default node = v14**; stale claude at
  `~/.nvm/versions/node/v23.11.0/bin/claude` (suggest user deletes it and
  runs `nvm alias default 24`). App code is immune now.
- Existing conversations carry snapshot config — **the user's main chat
  still has pauseSeconds 0.8** stored (new default 1.4 applies to new chats
  only). Settings slider fixes it per-chat.
- Mic TCC for the assistant's shell can get revoked on Claude re-login.
- **Git worktrees have no `.venv`, so kokoro fails there** with
  `error: .venv/bin/python not found`, which reads like a broken install and
  is not. Symlink the main checkout's:
  `ln -sfn /Users/hevi/Projects/claude_code/speech_test/.venv .venv`. Note it
  shows as UNTRACKED rather than ignored — `.gitignore` has `.venv/` with a
  trailing slash, which matches a directory but not a symlink to one, so
  don't `git add -A` with it in place.
- The user's speaking style: dictation-like, long thinking pauses,
  mid-sentence restarts, fillers. Test with that profile in mind, not with
  clean read-aloud samples. They rejected push-to-talk; Space is the manual
  send; earcons (Pop) confirm sends aurally.

## Suggested next steps, in order

1. ~~Add mic-level statistics to the heartbeat~~ — DONE (see UPDATE above).
2. ~~Per-session threshold calibration + signal-reliability arbitration~~ —
   DONE (see UPDATE above).
3. Get one real session from the user on the new build (app restart
   required), then read the trace: check `CALIBRATE` lines, heartbeat
   `lvl50/lvl95` vs `thr`, and each `endpoint fire` line. Key question: does
   their speech produce a usable calibrated threshold (`mode=cal`, trips > 0
   during talking), or does it land in `off` (text-only endpointing)?
4. Re-test the continuation feel; only then revisit pause values. Their main
   chat still stores `pauseSeconds 0.8` — bump via the settings slider or
   start a fresh chat (new default 1.4).
5. If calibration lands `mode=cal` reliably, consider calibrating the energy
   barge-in threshold too (still `max(floor*6, 0.006)` — likely never trips
   on their mic; text barge-in covers it, ~1.5s slower). Watch for AEC echo
   residue false positives before lowering it.
6. If energy stays uninformative on their hardware, the fallback remains:
   SpeechAnalyzer volatile *growth* as the "still speaking" indicator —
   half of this exists now (normalized-change detection feeds both
   `lastActivity` and the speech-sampling window).

# Turn-taking debugging handoff (2026-08-25)

For the next session picking up the endpointing/turn-taking work. Read this,
then read the flight recorder, then decide. The user's symptoms are real and
reproducible; the architecture is sound; the open problem is **end-of-speech
detection calibration**.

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

## The state machine (all in Sources/SpeechChatCore/ChatEngine.swift)

Single MainActor event loop; events from detached pumps (mic tap, STT
results, claude stream-json, TTS play worker, 250ms ticker, key/UI events).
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
- The user's speaking style: dictation-like, long thinking pauses,
  mid-sentence restarts, fillers. Test with that profile in mind, not with
  clean read-aloud samples. They rejected push-to-talk; Space is the manual
  send; earcons (Pop) confirm sends aurally.

## Suggested next steps, in order

1. Add mic-level statistics to the heartbeat (floor, p50/p95 of recent
   levels, current threshold, trips/sec) — one session of the user talking
   gives the calibration data.
2. Implement per-session threshold calibration + signal-reliability
   arbitration (design sketched above).
3. Re-test the continuation feel; only then revisit pause values.
4. If energy can't be made reliable on their hardware, consider using the
   recognizer's own VAD-ish signal instead: SpeechAnalyzer volatile
   *growth* (new words appended) as the "still speaking" indicator, with
   flood filtering by normalized-text comparison.

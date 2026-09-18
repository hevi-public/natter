# NatterCues

> Verified against source: 2026-09-13, commit cf544c7, by Claude (PR 8.4)

## Purpose

Every non-speech sound the app makes: `Earcons` (the cue table,
characterization-pinned so a retune is a deliberate diff), `CuePlayer`/
`SystemCuePlayer` (the `NSSound` wrapper — deliberately never hopped to the
main actor, `L2` in the hazard ledger), and the two cue schedulers as pure
reducers since PR 1.3: `ThinkingCueScheduler` (the natter#54/#63 "is it
still there?" ladder — first ping, steady repeat, one escalation, then a
slower rhythm) and `ApprovalHoldCueScheduler` (the "waiting for your
approval" cue while an ask is parked). Both schedulers are the Swift twin of
`scripts/verify-thinking.sh`, driven by `NatterSupport.ManualClock` so a 45 s
escalation costs no wall time in `swift test`.

## Public surface

`Earcons`, `CuePlayer`, `SystemCuePlayer`, `CueAction`, `CueTimings`,
`ThinkingCueScheduler`, `ThinkingInputs`, `ApprovalHoldCueScheduler`,
`ApprovalHoldInputs`.

## What it must never depend on

Only the three shared leaves (`architecture/modules.json`). `NatterApprovals`
maps its own `ApprovalCue` onto this module's cue vocabulary in an exhaustive
`switch` at the call site (`NatterComposition`) rather than this module
depending on `NatterApprovals` — approvals is a server module and this is a
client leaf.

## Events it emits

No typed `EventKind`; `ThinkingCueScheduler`/`ApprovalHoldCueScheduler`
produce `.log(String)` lines (1 and 3 literal call sites respectively —
`think cue N`, `think cue late`, `think cue deferred`, `perm hold cue`)
that become `.raw` prose once the host applies them.

## Tests that cover it

`Tests/NatterCuesTests`: `CueTableTests`, `RecordingCuePlayerTests`,
`ThinkingCueLadderTests`/`ThinkingCueSilenceTests` (the two contracts
`scripts/verify-thinking.sh` also checks live), `CueTimingsScaleTests`,
`ApprovalHoldCueScheduleTests`, `CueLogGoldenTests` (the flight-recorder
lines, byte for byte — the code side of the probes' contract),
`VerifyThinkingMirrorTests` (pins the probe script's own re-declared
constants to `CueTimings.production`, so a retune in Swift cannot leave the
script measuring stale numbers).

## Open hazards

None carded yet against this module; `L2` ("`Earcons`/`NSSound` stay
off-main") remains `to be carded (asserted, cues)` per
`docs/invariants/INDEX.md` — it is a design constraint, not something a unit
test proves.

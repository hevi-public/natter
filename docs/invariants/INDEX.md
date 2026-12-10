# Invariant cards — index

Cards are created one module at a time as the enforcing code moves into its `Natter*` module (Phase 1 onward), so that each card's `enforced_in` points at the code's final home rather than at a line in `ChatEngine.swift` that is about to move. The first 12 landed in PR 8.4, once the refactor had put their enforcing code in its final home and given each a test to name; the rest of the hazard ledger below is still "to be carded" for the same reason it always was — either its enforcing code has not moved into a `Natter*` module yet, or (App/`SpeechChatApp`-tagged rows) it lives in code this refactor has not reached.

`scripts/check-invariant-refs.sh` (gate, CI) verifies every `INV-*` id referenced in `Sources/` has a card here, every card's `enforced_in` symbol exists in the named file, and every `verified_by` test exists under `Tests/`.

## Cards

| Id | Title | Status | Card |
|---|---|---|---|
| H4 | `ConversationViewModel.apply` assigns status → transcript → partialText, in that order | enforced | [INV-H4-apply-order.md](INV-H4-apply-order.md) |
| H7 | No observer on a transcript array; revisions bump only inside its own mutators | enforced | [INV-H7-no-observer.md](INV-H7-no-observer.md) |
| G2 | The event loop's `handle()` never gains an `await` | enforced | [INV-G2-handle-await-free.md](INV-G2-handle-await-free.md) |
| G3 | `stopInternal()` stays await-free | enforced | [INV-G3-stop-await-free.md](INV-G3-stop-await-free.md) |
| S46-anchor-unconditional | The deterministic anchor is spoken ahead of any narrator phrase, unconditionally | enforced | [INV-S46-anchor-unconditional.md](INV-S46-anchor-unconditional.md) |
| S46-clause-undisarmable | A raised risk clause is always spoken — nothing, ours or the narrator's, can disarm one | enforced | [INV-S46-clause-undisarmable.md](INV-S46-clause-undisarmable.md) |
| S46-partial-spoken | Silence never implies the command was fully read — a rendering that dropped a word says so | enforced | [INV-S46-partial-spoken.md](INV-S46-partial-spoken.md) |
| S81-no-decision-without-input | No approval decision exists without a human input naming who gave it and how | enforced | [INV-S81-no-decision-without-input.md](INV-S81-no-decision-without-input.md) |
| MICGATE-single-writer | `MicGatePolicy.refresh` is the single writer of the mic gate's open/shut state | enforced | [INV-MICGATE-single-writer.md](INV-MICGATE-single-writer.md) |
| EPOCH-double-check | The TTS pipeline re-checks the epoch after wav conversion, not only before it | enforced | [INV-EPOCH-double-check.md](INV-EPOCH-double-check.md) |
| DENYALL-before-interrupt | A barge-in/continuation denies every parked approval before it interrupts the agent | enforced | [INV-DENYALL-before-interrupt.md](INV-DENYALL-before-interrupt.md) |
| INTERCEPT-order | One recognizer result is intercepted in a fixed order before the length gates | enforced | [INV-INTERCEPT-order.md](INV-INTERCEPT-order.md) |
| TRANSCRIPT-one-producer-per-row | Every transcript row has exactly one producer, emitting where it appends | enforced | [INV-TRANSCRIPT-one-producer-per-row.md](INV-TRANSCRIPT-one-producer-per-row.md) |
| DISPLAY-no-approval-reach | `NatterDisplay` and `NatterCanvas` never depend on `NatterApprovals`, nor it on them, directly or transitively (canvas added 2026-10-03) | enforced | [INV-DISPLAY-no-approval-reach.md](INV-DISPLAY-no-approval-reach.md) |
| PRESENT-no-step-enqueued-during-approval | No presentation step is enqueued for speech while an approval is pending | enforced | [INV-PRESENT-no-step-enqueued-during-approval.md](INV-PRESENT-no-step-enqueued-during-approval.md) |
| CANVAS-status-never-speaks-or-approves | A canvas page's bridge messages never reach the approval path, native speech, or verbatim native UI (added 2026-10-03, natter#206 phase B) | enforced | [INV-CANVAS-status-never-speaks-or-approves.md](INV-CANVAS-status-never-speaks-or-approves.md) |
| DISPLAY-read-never-wider-than-agent | natter never reads for display what the agent could not read (added 2026-10-03, natter#205; extended to the Workspace tab's git read the same day, natter#223) | enforced | [INV-DISPLAY-read-never-wider-than-agent.md](INV-DISPLAY-read-never-wider-than-agent.md) |
| COPILOT-private-folder-never-asked | A Copilot ask that names a path in a private folder is refused by the harness and never put to the user (added 2026-12-02, ADR 0023) | enforced | [INV-COPILOT-private-folder-never-asked.md](INV-COPILOT-private-folder-never-asked.md) |

The ledger rows for H4, H7, G2 and G3 below are superseded by the cards above; they are left in the ledger table rather than deleted, per CONVENTIONS.md's "never drop sections" rule and because the table's row numbering and the surrounding commentary (the G4/H6, G6/H10 merges, the G5 note) are easier to keep correct as one unedited unit than to renumber piecemeal. The same goes for S46-anchor-unconditional, S46-clause-undisarmable and S81-no-decision-without-input in the second table.

## To be carded — seeded from the hazard ledger

Source: `docs/archive/actor-refactor-spec.md` Part C, read 2026-09-12. Titles are the ledger's "Hazard" column, condensed to one line. Two ledger rows are merged pairs (`G4 / H6`, `G6 / H10`) and are listed as such; there is **no standalone G5 row** in the ledger — G5 appears only as a cross-reference inside L4 ("reentrancy G5") — so the plan's "G1–G8" range is seven rows, not eight. The ledger also holds six `N*` rows the plan's seed list (L/G/H/R) omits; they are listed here too because they carry the same kind of rule.

| Id | One-line title | Ledger status | Card |
|---|---|---|---|
| L1 | `@Published` + `ObservableObject` cannot live on a background actor; UI state reaches the main actor only via the snapshot stream | resolved in actor refactor | to be carded (client) |
| L2 | `Earcons`/`NSSound` stay off-main; `.sent` must keep working while the MainActor is frozen — do not "fix" | resolved, no hop | to be carded (`asserted`, cues) |
| L3 | `AVAudioEngine` graph mutation must stay serialized on one isolation domain | resolved | to be carded (audio) |
| L4 | The event-loop task must inherit actor isolation; a `[weak self]` closure on an instance actor is nonisolated | resolved | to be carded (client) |
| G1 | Nonisolated control functions cannot read actor-isolated state; the continuation lives in a locked box | resolved | to be carded (client) |
| G2 | `handle()` must never gain an `await` (atomicity; no MainActor re-coupling) | resolved | **carded** — see Cards above |
| G3 | `stop()`/`stopInternal` must stay await-free; callers need post-stop truth | resolved | **carded** — see Cards above |
| G4 / H6 | `restorePendingSpeech` as an event is silently dropped pre-start; restored speech is an init parameter | resolved | to be carded |
| G6 / H10 | Async stop plus sync AppModel yields two live mic taps or resurrection under rapid double-swap; FIFO lifecycle chain with epoch re-check | resolved | to be carded (app; shrinks at the pivot) |
| G7 | `applicationWillTerminate` cannot await the engine; `terminateLater` with two independent racers, never a task group | resolved | to be carded (app) |
| G8 | A dying engine's late snapshot must not repaint the new conversation; per-engine view model | resolved | to be carded |
| H1 | CLI post-start/pre-teardown failure checks read the actor, never the mirror, or failure exits 0 | resolved | to be carded (CLI) |
| H2 | The snapshot stream is finished only by `deinit`; finishing it in `stopInternal` loses the terminal `.failed` and hangs the CLI | resolved | to be carded (client) |
| H3 | `dropFirst()` must swallow only the seeded `.idle` replay; sinks bind before `start()` | resolved | to be carded |
| H4 | View-model `apply` assigns status → transcript → partialText, in that order, or coalesced snapshots corrupt CLI output | resolved | **carded** — see Cards above |
| H5 | Swap reads of pending speech / session id / transcript tail come from the final state, never the mirror, or the last drain is lost | resolved | to be carded (disappears at the pivot — card records why) |
| H7 | No `didSet` observer on the transcript array (COW copy per token delta); revisions bumped inside mutators | resolved | **carded** — see Cards above |
| H8 | Snapshot emission is a `defer` at the top of `handle`, or the ~18 early returns skip it | resolved | to be carded (client) |
| H9 | The view model is seeded at construction, or a restored conversation renders blank and selection bumps `updatedAt` | resolved | to be carded |
| N1 | Synchronous gesture handlers read the status mirror; staleness window documented | resolved (accepted delta) | to be carded (app) |
| N2 | `noteExternal` yields an event rather than touching the actor-isolated log handle | resolved | to be carded |
| N3 | Every construction site pairs engine and seeded view model atomically through one factory | resolved | to be carded (app) |
| N4 | Seed and init share one normalisation for `isComplete` and pending-speech trimming | resolved | to be carded |
| N5 | `stop()` on a never-started engine is a cheap no-op that still returns restored pending speech | resolved, no edit | to be carded |
| N6 | Snapshot emission is dirty-flag gated: zero per second at idle | resolved | to be carded (client) |
| R1 | Releasing a continuation does not finish an `AsyncStream`; explicit `deinit { finish() }` | resolved | to be carded (client) |
| R2 | A task-group deadline is illusory when a child is uncancellable; two unstructured racers with a single-shot reply | resolved | to be carded (app) |
| R3 | Whole-`start()` as a chain op wedges the FIFO at the mic-permission dialog; chain ops are fast-bounded | resolved | to be carded (app) |
| R4 | Restart intent is the last gesture re-read at op time (`desiredRunning`), with a `.failed` veto | resolved | to be carded (app) |
| R5 | `stop()` captures status/pending speech before teardown and transcript/session id after | resolved | to be carded (disappears at the pivot — card records why; see ADR 0003) |
| R6 | `carriedSpeech` must not outlive its selection; select/delete drain the stash | resolved | to be carded (app; replaced by per-conversation tagging, plan §5) |
| R7 | Quit racing a mid-flight swap: `isTerminating` gates construction and auto-restart; drain until the chain stops growing | resolved | to be carded (app) |

## To be carded — from incident comments in code (not in the ledger)

Named in the plan §2 "Documentation" and the verification design §4.2; ids are provisional until the card is written.

| Proposed id | Property | Incident | Card |
|---|---|---|---|
| INV-S46-anchor-unconditional | The anchor is spoken whenever a phrase is spoken | natter#46 | **carded** — see Cards above |
| INV-S46-clause-undisarmable | No deterministic announcement part depends on agent-authored text | natter#46 | **carded** — see Cards above |
| INV-S46-partial-spoken | A rendering that dropped part of the command says so, so silence cannot mean "fully read" | natter#154 change request | **carded** — see Cards above |
| INV-S81-no-decision-without-input | No approval decision without a `DecisionInput` carrying `ClientID` and `via` | natter#81; ADR 0010 | **carded** — see Cards above |
| INV-ECHO-own-announcement | A fragment of our own announcement is never parsed as an answer | `ChatEngine.swift` echo window | to be carded |
| INV-APPNAP-clamp | App Nap / priority clamp on the engine process | `DEBUGGING-HANDOFF.md` round 5 | to be carded |
| INV-TCC-eperm | TCC `EPERM` handling on first mic access | `DEBUGGING-HANDOFF.md` round 16 | to be carded |
| INV-GATED-TAIL-dedup | Gated-tail text is deduplicated against sent finals | thinking-cue PR (natter PR #62) | to be carded |
| INV-BARGE-4CHAR-gate | Energy/text barge-in requires ≥ 4 chars (and ≥ 12 in the stricter path) | natter#4, natter#60 | to be carded |
| INV-LAYOUT-loop | Transcript layout never re-enters the follow/unpin loop | natter#31; `LayoutLoopProbe` | to be carded |

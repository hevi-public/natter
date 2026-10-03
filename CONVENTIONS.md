# Conventions

How to work in this repository. Written to be read by a person or by any agent harness; it uses no tool-specific syntax on purpose, because the harness changes and the project does not (decided 2026-08-31, vault `CLAUDE.md`, "conventions must be harness-neutral"). `CLAUDE.md` is a pointer here; other harnesses receive this text by other means.

Each rule carries its reason and, where there was one, the incident. Reasoning is kept deliberately because a bare rule gets re-litigated; a rule with its incident does not.

## 1. Writing things down

**Record decisions with their reasoning and date — everywhere.** Vault notes, GitHub issues, PR descriptions, review comments, commit messages, ADRs. Write what was decided, why, what was rejected, and when. Whoever picks the work up next (a person in a month, or an autonomous loop in an hour) needs the reasoning to make the hundred small calls the ticket does not cover. Include how the topic arose, not only the conclusion: a decision with its rationale but no origin still leaves "why were we even talking about this?" unanswered, and that is often the question that unlocks the rest. *(Vault rule added 2026-08-29.)*

**State uncertainty as uncertainty.** Hypotheses are labelled as hypotheses; a guess is never dressed up as a finding. A wrong confident claim costs far more than an honest "not verified".

**Separate reasoning from claims about current behaviour, and date the latter with how it was established.** Reasoning does not rot; facts about the code start drifting the moment the code is edited. Where a document must say what the code does, write it as "verified in `Earcons.swift`, 2026-08-31" — something checkable — never as "there are already sounds for thinking". An undated behaviour claim is to be read as a rumour. *Incident:* a wishlist item asserted a thinking cue already existed; it never had, the claim traced to prose in a prompt note, and it nearly made a real bug look like a regression (natter PR #62, rule added 2026-08-31).

**A change that invalidates a document corrects the document in the same change.** The moment of change is the only moment anyone knows what became untrue, so no syncing tool can replace this habit. Concretely: a PR that changes behaviour a README, design doc, vault note or ADR describes edits that text in the same PR, and restamps the touched module README's "verified against source" line with the new date and commit. The PR body's `## Docs` section lists what was corrected; "nothing" is an acceptable answer only if it is true.

**Never drop sections when updating a document.** Preserve every existing section unless removal was asked for; when in doubt, append. *(Incident: a rebuild silently dropped a section, restored in BrainDump commit `b4bf492`, 2026-08-06.)*

## 2. Where knowledge lives — three sources

Three things describe this system, and they are not equally trustworthy (decided 2026-08-31, vault `natter-dev-loop.md`):

| Source | Carries | Trust |
|---|---|---|
| The vault and `docs/adr/` | intent — what was meant and why | reasoning, does not rot |
| The code and its tests | behaviour — what actually happens | re-verifies itself |
| Comments in the code | claims about both | weakest: mostly agent-written, confident, rarely re-checked |

So: reasoning goes in ADRs (`docs/adr/`) and the vault; behaviour is asserted by tests; comments shrink to pointers. A design whose only justification is a code comment is itself a small finding — move the reasoning to a dated place.

**Invariant cards replace rationale comments.** Every `INV-*` identifier referenced in code has a card in `docs/invariants/` with its incident, `enforced_in`, `verified_by` and `last_verified` fields (format in `docs/invariants/README.md`). The code comment says `// INV-H4: see docs/invariants/INV-H4-apply-order.md` plus one sentence; the "why" lives on the card. When code that carries an incident comment moves, the comment moves with it first, then becomes a card — never delete the reason. A card with `status: enforced` must name a test; a card with no sensible test says `status: asserted` so the gap is visible rather than implied.

## 3. Quality ratchet, not thresholds

**Leave the code a little better than you found it, and never worse without saying so.** (Hevi, 2026-08-31.) A threshold is a finish line and an agent finds the cheapest route to it; a direction has no finish line, so the only way to satisfy it is to improve something. A ratchet also works on a codebase that already carries a 2,800-line actor: it never demands the debt be cleared, only that this change does not add to it.

Mechanics: the quality-delta report (planned for the dev loop's review stage, run by CI since 2026-09-22) measures per-function size and complexity before and after, for touched files, and reports rows as `better`, `new` or `WORSE`. These are facts, not failures. A correct fix sometimes genuinely adds complexity; forbidding that teaches agents to hide it. So a PR with a `WORSE` row must carry a `## Quality deltas` section in its body that states why. Since 2026-09-22 this is checked. The quality workflow (`.github/workflows/quality.yml`) posts the report from `scripts/quality-delta.sh` on every PR. `scripts/check-pr-body.py` fails the PR until each `WORSE` row has a table row naming the function and file, with a reason in the last column. Editing the description re-runs the check, and you can run the same script locally against a draft. The check only proves a reason was written; whether it is a good reason is still the reviewer's call (ADR 0007, amended 2026-09-22). Cosmetic tidying to claim progress is the ratchet's own failure mode — improvements should show in the numbers, not only in the prose.

**Scope discipline.** Make things better *around what you touched*. Do not refactor code you were not asked to touch, and do not fix unrelated things you notice — mention them in the PR body instead. A wide, unreviewable PR is how the recorded incidents got in.

## 4. Build and toolchain

**No plugin macros.** No `@Generable`, `@Guide` or any macro that needs a compiler plugin. They resolve only where a full Xcode is installed and broke the build on a second Mac once already (recorded in `scripts/dev-loop-prompt.md`). Toolchain-bundled macros (`@main`, `@Test`, `#expect`, property wrappers, `@MainActor`, `@Sendable`) are fine.

**Never run `make-app.sh` by hand on a machine where the app is being dogfooded.** It force-quits any running app before installing the new bundle (`osascript … quit` then `pkill`; verified in make-app.sh's quit phase, 2026-09-18), and on the owner's machine the running app is a live session, not a stale process. `scripts/update-app.sh update` is the one sanctioned path to run it there instead (natter#127, ADR 0013): it confirms before the quit, reports what landed, and relaunches — the three things a hand-run `make-app.sh` does none of. The loop agent runs neither (`docs/DEV-LOOP.md`, `scripts/dev-loop-prompt.md`); #87, the loop's own stale-checkout problem, is separate and still open.

**`verify-typed.sh`, `verify-session.sh`, `verify-permission.sh` and `verify-thinking.sh` each own a private, per-run trace.** Since PR 8.5 (`scripts/lib/trace.sh`'s `trace_begin`), every probe run gets its own fresh `NATTER_EVENT_LOG`/`NATTER_DEBUG_LOG` paths and reads its verdict from the JSONL one (and, since natter#191, runs with the shared speech-timing history switched off, so its scripted turns stay out of the user's averages) — there is no longer a shared, self-deleting recorder to corrupt a byte-offset slice, and no running `Natter`/`natter` process to check for first. (This retires the pre-8.5 rule that these probes were untrustworthy while the GUI app was running — see ADR 0006.)

**Swift 6 language mode for every new `Natter*` module, warnings as errors; legacy targets stay in Swift 5 until their contents have migrated** (ADR 0004). Expected Swift 6 errors when moving code are real concurrency findings; never silence one with `nonisolated(unsafe)` or `@unchecked` without a comment and an entry in the budgeted list.

## 5. Tracing

**Typed events only.** The flight recorder records `RecordedEvent`/`EventKind` values, not prose. A `.raw(String)` event is migration debt: the count is reported per PR (`natter trace stats` prints it) and must only go down. Never grep a trace for a sentence; assert on a kind. Per-session files, never one shared self-deleting log (ADR 0006) — each probe's own trace under PR 8.5's `trace_begin` is the first instance of this outside the app.

**Typed events are the probes' API, not an implementation detail.** Since PR 8.5, `scripts/verify-typed.sh`, `verify-session.sh`, `verify-permission.sh` and `verify-thinking.sh` compute their verdicts from `EventKind` names and fields via `scripts/lib/trace.sh` (`jq` over the JSONL trace), not from grepping prose — `scripts/check-log-vocabulary.sh` and its fixture, which pinned the old byte-identical prose obligation, are gone. This means changing an `EventKind` case's name or fields is now a probe-visible, breaking change in exactly the way changing a function signature is: grep the four `verify-*.sh` scripts (and `NatterReplayTests`/`NatterTraceTests`) before renaming or reshaping one, and update them in the same PR. The prose sink (`LegacyProseSink`) stays on — a human still reads it, and `natter trace timeline` renders any JSONL trace back through the same formatter — but no probe reads it any more.

## 6. Tests

swift-testing, never XCTest (ADR 0005); do not mix assertion idioms.

**Naming:** one test target per module, `<Module>Tests`; suites named `<Unit><Property>Tests` (`ProjectionOrderTests`, `RiskClauseTests`); display names are sentences that state the property ("a narrator phrase can never disarm a raised clause"), because the display name is what appears in a failure and in an invariant card's `verified_by`.

**Tags.** `.security` marks a test that encodes a security property (the approval path, restriction arguments, the audio lease, decision identity). Security tests are gate-blocking. Deleting, weakening, shrinking the corpus of, or disabling a `.security` test requires a stated reason in the PR body and is a review finding on its own. Since 2026-09-22 this is checked. When a `.security` test's text changes, or the test is removed or loses its tag, the PR body needs a `## Security tests` section naming it with the reason. A change elsewhere in a file that holds security tests, or to a fixture such a file loads, needs the section too, even if it only says what changed around them (`scripts/check-pr-body.py`). Capability tags (`needsAudio`, `needsWindowServer`, `needsClaudeAuth`, `needsFoundationModels`) mark what cannot run headless; such tests also carry an `enabled(if:)` condition so a developer's local run skips them with a reason rather than failing.

**A "full `swift test` passed" claim is made with `scripts/swift-test-checked.sh`, not bare `swift test`.** SwiftPM runs each test target as its own process and counts exit status 0 as success, even when swift-testing never printed its summary. A process that calls `exit(0)` mid-run therefore passes silently. The script runs `swift test` and fails unless every test target printed `Test run with … passed`. It refuses `--filter` and `--skip`, because a filtered run prints no summary for a target it filters out. *Incident (2026-10-03, natter#222):* WebKit's paste menu ended the `NatterCanvasTests` process with `exit(0)` in most loaded runs, and `swift test` exited 0 each time. A scratch package on Swift 6.4 / Xcode 27.0 showed a signal, `abort()` or `exit(1)` mid-run makes `swift test` exit 1, and only `exit(0)` is hidden (`Sources/NatterCanvas/README.md`, "Open hazards").

**Golden replays change only in a PR that says so and links an ADR.** Field-tuned behaviour (endpointing, calibration, cue timing) is pinned by replay goldens; a golden diff is a behaviour change and is argued for, never quietly regenerated.

Concretely (goldens exist since PR 3.1, `Tests/NatterReplayTests/Goldens/*.golden`): each file is the ordered, stamped list of decisions one scripted session produced — `SEND`, `CONTINUE`, `BARGE-IN`, `endpoint hold`/`fire`, `gated flush`, `CALIBRATE`, the cue ladders, `play start`/`end` — replayed through a real `ChatEngine` under a `ManualClock`, so the stamps are exact rather than approximate. A move that preserves behaviour changes no golden. If a diff appears, the choices are: fix the code, or accept the diff — and accepting it means regenerating with `NATTER_UPDATE_GOLDENS=1 swift test`, committing the new file, and saying in the PR body which decisions changed, why the new behaviour is the one wanted, and linking the ADR or issue that decided it. A regenerated golden with no such paragraph is a `BLOCKING` review finding: it is the one kind of diff where the test passing proves nothing at all. The same vocabulary is extracted from field captures by `scripts/diff-decisions.sh`, so the rule extends to comparing a hardware run against a scripted one.

## 7. Pull requests and review

**Never commit to `main` in a code repository.** Branch, then open a PR; `main` is protected and changes only when the owner approves. (Vault notes are the exception — they are notes, not code.)

**Every PR body** follows `.github/PULL_REQUEST_TEMPLATE.md`: why this shape and not another; what changed; quality deltas; what was verified, by whom, on which machine ("build passes, not verified live" is a useful sentence; a false claim of testing is not); which docs were corrected or restamped.

**Security-path PRs answer the checklist.** If the diff touches the approval path — announcement phrasing, risk clauses, voice-answer parsing, `restrictionArguments`, the audio lease, decision inputs, or any `.security` test — the PR body answers all 13 questions in `docs/SECURITY-REVIEW-CHECKLIST.md` with evidence. An unanswered question is a `QUESTION` verdict. Since 2026-09-22 it also fails the quality check. What counts as the approval path is the `paths` block in that document, and nowhere else. The principle under test: nothing the gated agent controls may switch off anything deterministic (natter#46), and no decision exists without a human input naming who gave it and how (natter#81).

**Commit messages** have an imperative subject and a body that explains why the change is shaped as it is and what was verified — not a summary of the diff. Several focused commits beat one large one.

**The script opens the PR, never the agent** (dev loop). Success and the leash-fired draft go through the same code path so the failure path cannot rot.

**@-mention `hevi-public`** in the body of every PR, issue and comment a bot writes, on any repository. It surfaces the activity in GitHub notifications, which is how the owner tracks work from a phone or iPad.

## 8. Reviewing

A reviewer is a fresh session on purpose and trusts none of the PR's claims until checked. Verify rather than accept; separate "does it work" from "is this the right amount of change" and put the second to the owner as a question; name the one thing to look at first; end with the specific question that needs a human. Verdicts: `BLOCKING` only for something an agent could change without asking anyone; `QUESTION` when the answer depends on a preference or trade-off (most honest reviews end here, and it is not a lesser verdict); `ADVISORY` when you would merge as it stands.

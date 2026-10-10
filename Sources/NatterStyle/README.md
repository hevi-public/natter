# NatterStyle

> Verified against source: 2026-10-10, commit 0d8240f, by Claude (ADR 0022: `swift build`, `NatterStyleTests` and `StatusKindMappingTests`, and `scripts/check-architecture.py` ran on macOS 27.0.1 / Swift 6.4 the same day; the two migrated views were rendered before and after in a scratch harness (on a2489b7; 0d8240f adds one `.id` and was not re-rendered) and the status icon's view identity was checked by a scratch probe; the app itself was not launched and the result was not looked at on a running window)

## Purpose

The style-role token system of ADR 0022. A look is declared as a **role** (what an element is) plus **traits** on two independent axes, **intent** (a colour family) and **emphasis** (how much material), combined like CSS classes and in any order. One pure function resolves them to plain data, and one SwiftUI file turns that data into modifiers. A symbol belongs to a **concept**, so one idea has one glyph everywhere.

```swift
Button("Deny") { … }.natterStyle(.action, .destructive, .glass)   // red glass
Button("Allow once") { … }.natterStyle(.action, .primary, .prominent)
HStack { icon; label }.natterStyle(.status(.awaitingApproval))      // orange glass capsule
VStack { … }.natterStyle(.card, .caution)                           // orange glass card, full width
Image(concept: .stop)                                              // stop.fill
```

It exists because the controls row's glass is the one look worth keeping and every other surface drew its own variation (ADR 0022, Context). It replaces numbers and symbol names at call sites with names.

## Public surface

- **Vocabulary:** `Role` (`action`, `status(StatusKind)`, `card`), `Intent` (`neutral`, `primary`, `caution`, `destructive`, `positive`, `info`), `Emphasis` (`plain`, `glass`, `prominent`), `StyleTrait` (the traits, with static members `.destructive`, `.glass`, …), `StatusKind`.
- **The resolver:** `StyleSpec(role, traits…)`, plain `Equatable` data: the resolved intent and emphasis, an optional `Tint` (hue and, for a surface, a `TintStrength`), shape, padding, foreground, and a status's `Icon`. Seven numbered rules decide it (defaults; same-axis conflicts won by the higher rank wherever it stands; prominent is for controls; a prominent control is never neutral; no hue means no tint; no material means no tint; the accent is the default); they are in `StyleSpec`'s doc comment and ADR 0022 and each is a test.
- **The tint table:** `TintScale` (internal): the only place a strength lives. `soft` 0.25 and `strong` 0.35, plus `legacySoft` 0.22, the approval card's value at 72a1d02, pinned and marked `TODO(style-roles)`.
- **The symbol registry:** `Concept` (17 concepts), `.glyph`, `.kind` (command, state, setting), `Concept.formDeviations` (the four glyphs that break the fill rule today).
- **SwiftUI adapter** (`SwiftUI/NatterStyleModifier.swift`, the only file that imports SwiftUI): `View.natterStyle(_:_:)`, `View.natterSymbolEffect(_:)`, `Image(concept:)`, `Hue.color`, `Intent.color`.

Not here, on purpose: fonts and the text hierarchy; the roles `field`, `chrome`, `notice` and `bubble` (reserved, each joins with the change that migrates its file); every symbol the UI audit merely suggested.

**Structure follows the role, never a runtime value.** A status's kind, intent and tint reach SwiftUI as arguments to one modifier, so a change of status is a change of value and the glass tint animates as it did; only the role and the emphasis choose a branch of the view tree, and a call site fixes those when it is written.

## What it must never depend on

Anything but SwiftUI: `architecture/modules.json` lists it as a leaf (`"NatterStyle": []`). In particular no wire type: the app maps `ChatStatus` and the waiting approvals onto `StatusKind` itself (`ChatView.statusKind(for:awaitingApproval:)`). The resolver files outside `SwiftUI/` do not import SwiftUI at all, so the rules stay testable without drawing. Only `NatterApp` (and `NatterCompositionTests`, for the mapping test) declare an edge to it.

## Events it emits

None.

## Tests that cover it

`Tests/NatterStyleTests` (swift-testing, 38 tests in 11 suites, run 2026-10-10; no window and no rendering):

- `IntentHueTests`, `ConflictPrecedenceTests`: each intent's hue, and the strict precedence orders that make a conflict have one winner.
- `RoleDefaultsTests`: what a role resolves to with no traits, and that a trait replaces only its own axis.
- `StyleCombinationTests`: the control call sites of the controls row and the approval card (Start, Stop, Interrupt, Always allow, Deny, Allow once, a plain destructive control), every intent, every emphasis.
- `StyleOrderTests`: every permutation of a trait list resolves to the same style, for four roles and four lists (up to five traits, 120 orderings).
- `StyleConflictTests`: all 36 intent pairs and all 9 emphasis pairs in both orders; a repeat changes nothing; a destructive request is never downgraded.
- `StyleDowngradeTests`: rules 3 to 6 and the prominent control.
- `TintScaleTests`: the two canonical strengths, which statuses are soft and which strong, caution's three strengths written down, the off-scale value used by exactly one pair, and strength belonging to surfaces only.
- `StatusStyleTests`, `CardStyleTests`: the exact glass tint (hue and opacity), text colour, icon, effect, shape and padding of each status kind and of the approval card, as the literals the views drew at 72a1d02, plus a table-covers-every-kind check.
- `ConceptRegistryTests`: no two concepts share a glyph; every glyph is a symbol the OS ships (asked of `NSImage(systemSymbolName:)`, so a misspelt name fails instead of drawing nothing); the registry keeps the glyph each reference surface draws today; the fill rule against the OS (a command is filled where a filled form exists, a state or setting is an outline) with the deviations exactly the pinned four; every kind is in use.

`StatusKindMappingTests` (5 tests, `Tests/NatterCompositionTests`) pins the precedence the app still owns: failed, then a waiting approval, then the pipeline status.

**Mutation check, 2026-10-10:** 44 mutations, one deliberate break each in the real source, each run against the suite and restored afterwards: the resolver's rules broken or widened in turn (last-wins instead of precedence, a repeat that matters, rules 3 to 7 removed), the precedence orders made non-strict, role defaults, each status kind's intent, the tint strengths and the pinned 0.22, a status's padding, text colour, icon and effect, the card's radius and width, a status kind or a concept added without its table row, the registry (a glyph made outline although a fill exists, duplicated, misspelt; a deviation un-pinned, a wrong one pinned; a kind removed), and the app's `statusKind` mapping (4). **All 44 failed a test, and each of the 43 tests (38 + 5) is failed by at least one of them.** Four of the 44 were first written badly (deleting the only assignment to a `var` is a warning, hence an error under warnings-as-errors, for two; two expectations named a table row instead of its test) and were corrected and re-run before being counted. The runner and its per-mutation output are in the scratch area; the PR body has the table.

**The pixel proof of the two migrated views** is a scratch harness, not in the repository, and its method matters more than its code, because a naive version passes a wrong tint:
- A plain `NSWindow` hosted by a test process is never key and the app is never active, and then **glass tints are not drawn**: in the first renders of this change the 0.22 card was grey, not orange, and Allow once, Always allow and Deny looked identical (the UI audit recorded the same desaturation). A comparison of such renders cannot see a tint change, which is the thing being migrated. The harness hosts the view in a non-activating `NSPanel` (`.titled, .fullSizeContentView, .nonactivatingPanel`, `becomesKeyOnlyIfNeeded = false`, `hidesOnDeactivate = false`), which becomes key and active from a CLI process, and refuses any capture taken while it is not (focus can be taken away mid-run: one run had its first 27 captures inactive and was thrown away).
- The first window a process draws is rendered by a cold glass pipeline: one state differed by at most 2 of 255 levels along glass edges, in the "after" tree only and reproducibly, until a throwaway warm-up render preceded it. The same tree rendered cold and warm differs by exactly those pixels, and warm renders of the two trees are identical, so it is not the code's.
- The message field's caret blinks in a key window; the harness resigns first responder before capturing.
- Animation (the pulsing lock, the spinner, the listening waveform) is handled by capturing five frames per state, taking the clusters of pixels that differ between frames of one tree, and requiring the two trees to animate in matching clusters and to be byte-identical everywhere else.
- **Transitions are not renders.** A settled frame cannot show whether a change of look replaces a view or updates it in place, and that decides whether an icon cross-fades (`ChatView` animates on the approvals' ids). The status icon's old structure had six branches, one per look; the first migrated version let four transitions (idle and failed, speaking and waiting for approval) update in place, which no render could see. A scratch probe now checks it: it hosts the old structure, the migrated one (with the real `natterSymbolEffect` and `StatusKind.icon`) and the fixed one, flips between every ordered pair of looks and counts whether the icon's `onAppear` fires. Old: replaced on all 30 pairs. First migrated version: updated in place on 4. With `.id(statusKind)` on the icon: replaced on all 30, identical to the old. The lesson for iteration 2: a view's structure is part of its look, so a migration checks identity as well as pixels.
- **Positive controls** proved the comparison can see what it must: the card tint 0.22 to 0.25, the Deny tint red to orange and the removed pulse (all flagged); the failed tint 0.35 to 0.33 (flagged, max channel delta 6 to 8); the idle foreground (flagged). The noise floor: repeated runs of the unmodified tree agree with each other outside the animated clusters, and byte for byte in every static state.
- **Result** (final SHA a2489b7, validated pairs, every capture key and active): **42 states of the two views**, light and dark: each of the seven `ChatStatus` values on its own, plus listening with the mic closed; an approval waiting over each of the seven (two waiting), and over thinking with one and with three waiting; the card alone with 0, 1 and 12 more waiting and with a long summary clamped to three lines. Four housekeeping renders (two warm-ups, idle again, the `ear.slash` check) make 46 compared states. **Three validated before/after pairs, the last on a2489b7: all 46 states identical every time.** Of the 42, 16 are byte-identical in all five frames; 26 contain an animated cluster (the pulsing lock, 14 x 14 px; the spinner, 32 x 32 px; the listening waveform's bars, about 24 x 20 px) in the same place in both trees, and every pixel outside it, controls row and message field included, is byte-identical. Each tree also reproduces itself (two runs of each: 46 of 46). The one later commit that touches a view, 0d8240f, adds an `.id` to the status icon (identity, no layout) and was **not re-rendered**: the machine had been idle for over half an hour, and the harness's own check rejects every capture taken when the panel cannot become key.

## Open hazards

- **Glass performance is unmeasured.** Each glass effect is a compositing layer that samples its backdrop. Statuses, cards and controls are a handful per screen; the transcript is a lazy list of hundreds of rows. No bubble role exists until a 200-turn transcript has been profiled (ADR 0022, Consequences).
- **Transitions are checked by a probe, not rendered.** The identity of the status icon is pinned by `.id(statusKind)` in `StatusCapsule.swift` and by the scratch probe above, not by any test in the repository: it is a property of a SwiftUI view tree, and the repo has no way to host one headless. A future change to that view's structure should re-run the idea, or the cross-fade when an approval arrives mid-speech can silently go.
- **A speaking status's pulse is not observable.** `waveform.circle.fill` with `.pulse` repeating showed no frame-to-frame change in five-frame captures of either tree, nor in an eight-frame capture over 3.2 s of the unmodified tree in light mode (the matching capture of the migrated tree was rejected by the harness's own key-window check once the machine had gone idle, so it does not exist). The proof therefore cannot tell that the effect is still applied there. The lock's pulse (the same effect through the same `natterSymbolEffect` branch) and the listening waveform's variable colour are observed and match. The speaking row of `StatusStyleTests` pins that its icon carries the effect, and one mutation (removing it) fails that test.
- **The inconsistencies the system reproduces on purpose** are the `TODO(style-roles)` comments (here, and in `StatusCapsule.swift` and `ApprovalCardView.swift`) and ADR 0022's questions: the card's 0.22, a failed capsule's red-on-red text, the hint's `.tertiary`, three filled states, `sendNow` outline.
- **`Tint` and `Padding` have internal initialisers**; the tests use `@testable import`.

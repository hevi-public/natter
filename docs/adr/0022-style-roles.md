---
status: proposed
date: 2026-10-10
deciders: Hevi (direction, 2026-10-10), with Claude (the PM's sketch and this draft)
---
# 0022. A look is a role plus intent and emphasis modifiers, resolved by one pure function; a symbol belongs to a concept

## Context

On 2026-10-10 a visual audit of the macOS app (origin/main 72a1d02, 46 renders, scratch harness, the real app never launched) found that the one part of natter's UI worth copying is the controls row, and that nothing else follows it. Hevi's direction the same day, verbatim:

- "I really like how the control buttons look like though, nice glassy and good colours. So we should try to keep that."
- "Lets use SF Symbols as well where appropriate."
- "use Liquid Glass in the sidebar and settings too. Maybe the symbols should apply per display role, maybe an enum would be the best for it. Almost like CSS style, so we can combine them."

What the audit measured, at 72a1d02 (file:line in `Sources/NatterApp/`; dated 2026-10-10, established by reading the source and by rendering). The audit report itself is not in the repository; what matters is restated here with its lines.

- **One role, several recipes.** The primary action is `.glassProminent` for Allow once, the send arrow and New Chat, but `.glass` plus `.tint(accentColor)` for Start (`ControlsBar:36-37`). An open mic is a red `.glass` button when tapped (`:128`) and a hand-built `.glassEffect(.regular.tint(.red.opacity(0.3)))` capsule when held (`:138`). Three capsules are drawn three ways: status (glass), hold-to-talk (glass, padding 12x7 where status is 12x6), notice (a material).
- **One intent, three strengths.** Caution orange is a full-colour button tint on Interrupt (`:67`), 0.22 on the approval card (`ApprovalCardView:56`) and 0.35 on the status capsule (`StatusCapsule:67`).
- **No radius scale:** 16 for the card and bubbles, 20 for the message field.
- **Symbols.** A half-filled shield (`QuickConfigBar:56`) and a clocked lock (`ApprovalCardView:22`, `StatusCapsule:31`) both stand for "permission"; the microphone is `mic`, `mic.fill` or `mic.slash` in three places with different conventions; filled and outline forms are mixed with no rule; every symbol is monochrome.
- **Found while writing this** (2026-10-10, macOS 27.0.1): `ear.slash`, the barge-in-off icon in `QuickConfigBar:23`, is not an SF Symbol. It is absent from the OS's own symbol list (`CoreGlyphs.bundle`'s `name_availability.plist`) and a `Label` given it renders its title with an empty icon slot, exactly like a deliberately bogus name (scratch render, `NSImage(systemSymbolName:)` returns nil). A wrong name draws as nothing and says nothing.

Two other branches are changing the controls row and the transcript while this is written, and the app is dogfooded, so the first step has to change nothing anyone can see.

## Decision

**1. Where it lives.** A new leaf target, `NatterStyle`: Swift 6, warnings as errors, no edges (SwiftUI is a system framework). `NatterApp` depends on it. Inside it the resolution is plain data (`StyleSpec`, no SwiftUI import), and one adapter file (`SwiftUI/NatterStyleModifier.swift`) is the only place that data becomes modifiers, so the rules are unit-tested without drawing anything. It imports no wire type: the app maps `ChatStatus` onto the module's own `StatusKind`. It is a `Natter*` name, not a `*Kit` one (cf. `TranscriptViewKit`, `DiffViewKit`), because what it holds is product identity, the look of the app. A folder inside `NatterApp` was rejected: its tests would join the catch-all `NatterCompositionTests` (the one test target that depends on an executable), CONVENTIONS §6 asks for a test target per module, and a pure leaf builds and tests in seconds without compiling the app.

**2. A style is a role plus traits, combined like CSS classes.** `Button("Deny") { … }.natterStyle(.action, .destructive, .glass)`: a `Role` says what the element is; `StyleTrait`s (variadic, any order) say how it looks, on two independent axes.

| Axis | Values | What it decides |
|---|---|---|
| `Role` | `action`, `status(StatusKind)`, `card` | defaults for the other axes, shape, padding, a status's icon |
| `Intent` | `neutral`, `primary`, `caution`, `destructive`, `positive`, `info` | the colour family: none, accent, orange, red, green, blue |
| `Emphasis` | `plain`, `glass`, `prominent` | how much material: none, Liquid Glass, the one commit action |

Departures from the PM's sketch, each with its reason:

- **`live` is `positive`.** "Live" is also what the audit calls a hot mic, which is red; the green intent is the listening state, so it is named for what it means.
- **`tinted` is not an emphasis.** The sketch named emphases after the SwiftUI call that draws them (`.glass`, `.glassProminent`, `.glassEffect(.regular.tint(…))`). By weight there are three, and the role picks the mechanism: a control gets a button style, a surface gets a glass effect. With `tinted` as a fourth value the same look had two spellings (`.glass` + caution, `.tinted` + caution) and a conflict rule between them. `.glass` plus an intent is already "tinted glass" in the sketch's own example (`.natterStyle(.action, .destructive, .glass)`, a red glass capsule).
- **Three roles now, not seven.** `action`, `status` and `card` are implemented because two migrated views use them. `field`, `chrome`, `notice` and `bubble` are reserved: they live in files other work is changing (the controls row, the transcript), the transcript roles are drawn with Materials today and glass for them is an owner decision not yet made (audit F5), and adding a case later is additive. Each joins with the change that migrates its file, with its own pixel baseline.
- **The role is the first argument, traits follow.** Intent and emphasis are different axes and never conflict; making the role a positional argument also rules out "two roles" at the type level.

**3. Resolution rules** (`StyleSpec`'s doc comment is the code's copy; each is a test):

1. *Defaults.* A role supplies a default intent and emphasis; a trait of an axis replaces that axis's default.
2. *Same-axis conflicts.* Several traits on one axis: the higher rank wins, wherever it stands in the list. Intent, ascending: neutral, positive, info, primary, caution, destructive. Emphasis, ascending: plain, glass, prominent. The result is a function of the set of traits, never of their order. Reasons: an intent that asks for more attention must never be quietly downgraded by a default another layer passed along; the louder emphasis wins because a conflict is an authoring mistake and a loud mistake is seen in review.
3. *`prominent` is for controls.* On a surface it resolves to `glass`.
4. *A prominent control is never neutral.* Prominent glass is accent-coloured by construction, so neutral resolves to `primary`.
5. *No hue, no tint.* A neutral intent never tints: the glass stays plain `.regular`, never a clear tint.
6. *No material, no tint.* A surface whose emphasis is `plain` has nothing to tint.
7. *The accent is the default.* A prominent primary control carries no tint of its own: the system already draws it in the accent, so no `.tint` call is emitted.

**4. Tint strength is a table, not a number at a call site.** A surface's glass tint strength is looked up per use (role and intent) in `TintScale`, the one place the numbers live. Canonical scale: `soft` 0.25 (a calm surface, a chip that informs: listening, speaking) and `strong` 0.35 (a chip that wants the person: awaiting approval, failed). A control's tint has no strength: its button style decides. The one off-scale value the code draws today, the approval card's 0.22, is pinned as `legacySoft` and marked `TODO(style-roles)`; a test pins that it is used by exactly one pair (card, caution). Caution is therefore written down as three strengths (0.22 card, 0.35 chip, a full-colour button tint on Interrupt) until iteration 2. There is no raw-opacity trait: numbers at call sites are how three strengths for one intent happened. The hold-to-talk capsule's 0.30 (`ControlsBar:138`) is not in the table until that file migrates.

**5. A symbol belongs to a concept.** `Concept` is the registry: `Image(concept: .stop)`, never `Image(systemName: "stop.fill")`. It holds the glyphs the reference surfaces draw today (17 concepts, read 2026-10-10 at 72a1d02) and nothing the audit merely suggested (its replacement glyphs, the Settings section symbols, the notice kinds): each is an owner decision and joins the registry with the change that adopts it. Every concept has a kind: *command* (pressing it acts now), *state*, *setting*. The fill rule, as the PM and the audit stated it: a command is filled where a filled form exists; a state or setting is an outline. `ConceptRegistryTests` asks the OS: every glyph must exist, no two concepts share one, and the set of concepts that break the rule must equal `Concept.formDeviations` exactly, so the list can shrink only by a deliberate edit. Today four break it:

| Concept | Glyph today | Kind | Why it deviates |
|---|---|---|---|
| `sendNow` | `arrow.up.circle` | command | outline, though `arrow.up.circle.fill` exists |
| `micOpen` | `mic.fill` | state | a filled state |
| `statusSpeaking` | `waveform.circle.fill` | state | a filled state |
| `statusFailed` | `exclamationmark.triangle.fill` | state | a filled state |

The registry keeps the clocked lock (`approvalPending`) and the half-filled shield (`capability`) as two concepts, not one: an ask waiting for an answer and a level of reach are different ideas, and each keeps the glyph it has. Where one concept is drawn two ways today, the registry keeps one: the hold-to-talk label draws `mic` for "closed" and the tap button `mic.slash`; `micMuted` is `mic.slash`. The concepts: `start`, `stop`, `interrupt`, `sendNow`, `send`; `micOpen`, `micMuted`, `statusIdle`, `statusListening`, `statusSpeaking`, `statusFailed`, `approvalPending`; `micMode`, `bargeIn`, `model`, `capability`, `workspaceFolder`. There is no concept for barge-in-off, because the glyph in use does not exist.

**6. Shape, padding, foreground, icon** belong to the role, as data: a status is a capsule, padding 12x6, text `secondary` (`primary` while awaiting approval, the intent colour when failed), with an icon that is a symbol plus an optional repeating effect (`pulse`, `variableColor.iterative`) or a spinner; a card is a 16 pt continuous rounded rectangle, padding 14, spanning the width, content leading. Radius scale: 16 now; 20 (the message field) arrives with the `field` role and may fold into 16.

**7. Not tokenised in this iteration: fonts.** SwiftUI's semantic styles (`.callout`, `.caption`) already are tokens, and a role-level font cannot sit on a container without resizing the icons inside it (the status icon uses the default size, the label `.callout`). Typography needs per-slot design (title, body, aux; audit F15) and gets it when a role's text hierarchy is migrated. The text styles in both migrated views therefore stay literals, marked `TODO(style-roles)`.

**8. A migration is not a redesign.** Moving a view onto the system changes nothing visible, and is proven by a before/after render (light and dark, every state, key and active window so tints really draw). A visible change, including every inconsistency the migration reproduces on purpose, is a separate step with its own before/after. A settled frame cannot show whether a change of look replaces a view or updates it in place, which decides whether it animates, so view identity is checked separately: the first migrated `StatusCapsule` changed four such transitions that no render could see, and was corrected (a scratch probe over every pair of looks).

## Alternatives rejected

- **A flat enum of about twenty cases** (`.stopButton`, `.denyButton`, `.statusFailed`, …). It cannot be combined, so every new pairing is a new case; it makes the audit's finding structural (the primary action as two different recipes is two cases that happen to look alike); and the 28-element inventory would become 28 cases. Axes make the same look impossible to spell two ways.
- **A SwiftUI `ButtonStyle` (or `ViewModifier`) per case, with no resolver.** It covers buttons and none of the surfaces (the status capsule, the card, later bubbles), shares no tint table across them, and cannot be tested without rendering. The resolver is data first; SwiftUI is one adapter over it.
- **Mechanism-named emphasis (the sketch's `tinted`).** See Decision 2: two spellings for one look.
- **Three positional parameters `natterStyle(role, intent, emphasis)`.** Order-fixed rather than order-independent, forces you to name an axis you do not want to set, and has no way to express a conflict, so none could be resolved deterministically. Variadic traits are what "combine them" means.
- **Colours from an asset catalog.** The intents are the system's semantic colours (`red`, `orange`, `green`, `blue`, the accent), which already adapt to light, dark and the user's accent. A catalog adds a compile step (`actool`, which is part of Xcode.app: `/Applications/Xcode.app/Contents/Developer/usr/bin/actool` on this machine, 2026-10-10), and the project has none today (every resource is a `.copy`). CONVENTIONS §4 records a second Mac without a full Xcode where plugin macros already broke the build once; that machine was not checked for this, so this is a risk, not a measured failure.
- **A raw-opacity escape hatch at call sites.** It would reproduce today's 0.22 in one line and undo the point: numbers at call sites are how one intent got three strengths. The one off-scale value lives in the table, named and marked.
- **A role-level font now.** See Decision 7.
- **All seven roles now.** See Decision 2: unverifiable until a file adopts them, and two of them are being changed on other branches.
- **A theme object injected through the environment.** There is one theme. If a second ever exists, `StyleSpec` is already the seam.

## Consequences

- **Migration order.** (1) This change: `StatusCapsule`, `ApprovalCardView`, pixel-identical. (2) The controls row (`action` everywhere; `Concept` for its symbols; fix the missing `ear.slash` by choosing a barge-in-off glyph; `sendNow` filled; the mic pair; the hold-to-talk capsule and its 0.30), after the branch that is changing its layout lands. (3) Settings sheet and sidebar (the owner asked for glass in both): a section as a `card`, its buttons as `action`s, New Chat prominent. (4) Transcript roles `notice` and `bubble`, **only after a profile** (below). (5) Iteration 2, one visible change at a time, each with its own render: the card takes `soft` (0.22 to 0.25) and `legacySoft` is deleted; the failed capsule's red-on-red text (audit F8); the hint's `.tertiary` (F9, about 2.2:1 in light); symbols on the three approval buttons (F9); type roles (F15); `formDeviations` shrinks as each question below is answered.
- **What stays system-default**, on purpose: fonts and the text hierarchy, `.menu` pickers, segmented controls, toolbar items, the sidebar `List`'s selection pill and material, `Form` grouping, disabled dimming (never a custom grey), spacing between children, and symbol rendering mode (monochrome throughout).
- **Glass performance is unmeasured.** Each `glassEffect` is a compositing layer that samples its backdrop. Statuses, cards and controls are a handful per screen. The transcript is a lazy list of hundreds of rows. The audit's reading is that a `GlassEffectContainer`, which merges neighbouring glass, would not help a lazy list; that is unmeasured too. So no bubble role exists until a 200-turn transcript has been profiled, and the transcript's own layout-loop rules (`TranscriptViewKit`, issue #31) stay the first thing a bubble change reads.
- **Cost.** One more module and one more vocabulary. A one-off look now needs a role or a trait, which is intended. Changing a canonical value is one table edit and one test edit, visible in review, instead of a hunt through views.
- **Verification story.** Transitions are checked by a probe of view identity, not by render (see Decision 8). The resolver and the registry are unit-tested (`NatterStyleTests`, the registry against the symbols the OS ships). The two migrated views are proven by a scratch before/after render, which is not in the repo; its method (an active key panel, a warm-up render, frame-to-frame animation clusters, positive controls) is recorded in `Sources/NatterStyle/README.md`, because in a plain inactive window glass tints are not drawn (observed 2026-10-10: the card grey instead of orange, three differently tinted buttons alike), so a comparison there cannot see a tint change.

## Questions for the owner

1. **Should a live state be filled?** The rule as stated says commands fill and states outline. Today a hot mic, a speaking reply and a failed turn are filled, and the audit's own suggestion (`mic.fill` for "on") breaks the rule it proposes. If yes, "or is live now" joins the rule and `formDeviations` shrinks to `sendNow`; if no, three glyphs go to outline.
2. **One caution strength?** The card at 0.22, the chip at 0.35, Interrupt at full button tint. The table proposes `soft` 0.25 for the card (a change of 0.03) and leaves the button alone.
3. **One permission glyph family?** The lock and clock for a waiting ask, a shield for the level of reach, or the shield family throughout (the audit proposes `checkmark.shield` / `xmark.shield` for allowed and denied).
4. **What is barge-in off?** `ear.slash` does not exist. `ear` and a different glyph, or a `.slash` overlay, or another symbol.
5. **Failed capsule text:** red on red glass today (about 3.5:1 in light, audit F8); `.primary` text with a red icon is the proposal.

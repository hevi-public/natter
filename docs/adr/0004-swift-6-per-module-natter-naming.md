---
status: accepted
date: 2026-09-12
deciders: Hevi, with Claude
---
# 0004. Swift 6 language mode per new module; legacy stays in Swift 5 until migrated; `Natter*` naming, legacy renamed last

## Context

Every current target is pinned to `.swiftLanguageMode(.v5)`, so `Sendable` and isolation are not compiler-checked; invariants are enforced by comments with hazard ids and hand-rolled locks (`LockedBox`, `GateFlag`, `Epoch`). The toolchain is Swift 6.2.3 with tools-version 6.2. The product, bundle id, Application Support folder and executable are all still called `SpeechChat*`/`speechtest`, while the project is Natter.

Flipping the whole package to Swift 6 at once would surface hundreds of diagnostics in a 2,830-line actor that is about to be dismantled anyway — work that would be thrown away.

## Decision

1. Every new `Natter*` module and every test target is `.swiftLanguageMode(.v6)` with `.treatAllWarnings(as: .error)`. A warning-free Swift 6 module is the highest-signal lint available and it is binary, so it belongs in the gate.
2. Legacy targets (`SpeechChatCore`, `SpeechChatApp`, `speechtest`, `LayoutLoopProbe`) stay in Swift 5 until their contents have migrated. *(Noted 2026-09-13, PR 8.1: `SpeechChatCore` is gone and off the list — what is left of it is `NatterComposition`, a `Natter*` target and therefore Swift 6 with warnings as errors, which is the ratchet reaching the last ~1,000 lines of the old monolith. `TranscriptViewKit` joined the list in 7.3 and the three remaining names are renamed, not migrated, at 8.2.)* *(Noted 2026-09-13, PR 8.2: the rename and the flip happened together for three of the four. `SpeechChatApp` → `NatterApp` had to flip, because the new name matches the `Natter*` glob this check enforces, and it cost nothing — zero errors; it carries `.v6` WITHOUT `.treatAllWarnings(as: .error)`, the one target that does, because three warnings remain in `EventLoopWaker.swift`'s watchdog thread (MainActor-isolated `NSApp`/`postEvent` reached from a `Thread` body) and that thread is issue #31/#32's medicine, not an annotation problem. `TranscriptViewKit` and `LayoutLoopProbe` flipped for free (zero diagnostics) and are off the list too. `speechtest` → `natter` is the only target left on `legacyV5`: under `.v6` it raises three `SendingRisksDataRace` errors in live AVFoundation/Speech callback code (`ClassicSTT.swift:86`, `:96`, `Chat.swift:114`) plus a mutable stored property on a `Sendable` delegate (`TTS.swift:95`), none fixable without a `Mutex` box or an unsafe opt-out and none exercisable on a Mac with no audio — so it stays visible rather than silenced, and the lowercase name means the glob does not demand otherwise.)* `architecture/modules.json` lists them in a `legacyV5` allowlist that the check requires to shrink: a listed target that no longer exists fails the check, and so does any v5 target not on the list.
3. New modules take `Natter*` names. The legacy product names, bundle id and Application Support folder are renamed in a final phase with a data migration (copy, not move; old folder kept one release), in its own PR so it reverts alone.
4. Budget for escape hatches: one `@unchecked Sendable` in the agent (process session), one unsafe capture in audio (the tap), one `NSSound` box in cues. Anything beyond is a review finding, and none is silenced without a comment.
   - *Extended 2026-09-13, PR 4.1:* one more in NatterSpeech (`TTSWorker`, another `Process`-owning class, moved from SpeechChatCore where the concession predated Swift 6 mode) — same shape as the agent's, and, like the agent's, pre-existing rather than new: the single-`NSLock`-guarded `waiter` it protects is the single-waiter bug PR 4.3 fixes. A second agent site (`ClaudeOneShot`'s `TerminableProcess`) was also added, in PR 2.3, and should have been noted here at the time; recorded now per "a change that invalidates a document corrects the document in the same change" (CONVENTIONS.md §1).

## Alternatives rejected

- **Flip everything to Swift 6 now.** Rejected: the diagnostics land in code that is being deleted, and the fixes would have to be redone in the new modules.
- **Stay in Swift 5 throughout and flip at the end.** Rejected because the compile-time checks are the point of moving code — the expected errors when moving `ClaudeStream` (captured `var buffer`), `TTSWorker` (`Process`) and `Earcons` (`NSSound` box) are real concurrency fixes that should happen as the code moves, while its incident comments are in hand.
- **Rename to `Natter` first.** Rejected: a bundle-id change is a new TCC identity (the mic prompt reappears) and the Application Support move needs a migration; doing that before the code is stable means doing it twice. Renaming last also keeps `make-app.sh`, the probes and `permission_driver.py` untouched until one deliberate PR.

## Consequences

- Two language modes coexist in one package for the duration of the migration; the architecture check, not a reviewer, tracks which is which.
- `scripts/check-architecture.py` fails on any `Natter*` target that is not v6, on `unsafeFlags` outside the listed executables, and on a product depending on `NatterTestSupport`.
- Environment variables `SPEECHCHAT_*` are read alongside `NATTER_*` for one release after the rename.
  - *As implemented 2026-09-13, PR 8.2:* in ONE function, `NatterSupport.ProcessEnvironment.renamed(_:in:)`, which every reader of a `NATTER_*` variable goes through (`TraceConfig`, `AppSupportLocator`, `narratorDisabled`, `thinkingCueScale`, `LocalTTS.findPython`), so closing the window is deleting one function body rather than auditing nine call sites. Its rule is presence, not non-emptiness — the new name wins even when set to empty, and each caller keeps its own emptiness rule, because `TraceConfig` and `AppSupportLocator` treat `""` as "no override" while `narratorDisabled` treats set-to-anything as "off". `scripts/permission_driver.py` has the same fallback as a five-line `env()` helper for its own probe variables, and `make-app.sh` honours `SPEECHCHAT_SIGN_ID` after `NATTER_SIGN_ID` plus the `SpeechChat Dev` certificate after `Natter Dev` — the latter because the alternative is an ad-hoc signature, which costs a fresh round of TCC prompts on every single build rather than once.

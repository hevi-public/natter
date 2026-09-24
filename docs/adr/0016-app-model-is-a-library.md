---
status: proposed
date: 2026-09-24
deciders: Hevi (approved the plan it is step 3 of), with Claude
---
# 0016. The app's state machine is a library, `NatterAppModel`; amends ADR 0012's "only executables may depend on NatterComposition"

## Context

ADR 0015 gave natter a second frontend: a Rust/GPUI window driving `NatterHost`, a headless Swift process, over pipes. Its first version hosts one `VoiceSession`. The next step, a conversation list, needs everything the SwiftUI app's `AppModel` does:

- conversation CRUD over `conversations.json`;
- per-device preferences (ADR 0011);
- the engine swap on select or reconfigure through `EngineLifecycleCoordinator`;
- titling;
- the model catalog.

`AppModel` lived inside the `NatterApp` executable, which nothing can import. The survey of 2026-09-24 found it imported only Foundation, Combine and the Natter modules. Its only ties to the app were two members: `StemControl` (MediaPlayer, the AirPods stem) and `EventLoopWaker` (AppKit, the freeze family's rescue path).

The alternative to moving it was a second copy in `NatterHost`, which is exactly the drift the three-sources rule (ADR 0008) and the single lifecycle coordinator (PR 7.1) exist to prevent.

ADR 0012 put the host actor in `NatterComposition` and said "only the executables and their test targets may depend on it", so that "the one place both halves meet" stays true by construction. `AppModel` builds engines through `InProcessComposition.make`, so a library holding it depends on `NatterComposition`.

## Decision

Move `AppModel`, the `ChatStore` mapping, `AppPreferences`/`PreferencesStore` and `ModelCatalog` verbatim into a new library target, **`NatterAppModel`** (Swift 6, warnings as errors). The only changes are:

- `public` on what the SwiftUI views call;
- the two app-bound members become injected hooks, `StemControlling` and `EventLoopWaking` in `AppModelHooks.swift`, with no-op defaults. The app passes its real `StemControl()` and `EventLoopWaker()` at its one construction site;
- a `backends: PipelineBackends = .live` init parameter, threaded into the three engine-construction sites, so a headless host can build its engines over null devices.

**ADR 0012 is amended, not reversed.** The app layer may be a library, and the rule moves up one level with it: only executables (`NatterApp`, and `NatterHost` once it hosts `AppModel`) and `NatterAppModelTests` may depend on `NatterAppModel`. `NatterComposition` gains exactly one non-executable dependent, which is this library, and "the place both halves meet" is still one place, the app layer. It is simply no longer only inside executables.

The name avoids "Core" deliberately. ADR 0012 rejected keeping `SpeechChatCore` because "core" invites new code; this library holds one thing, the app's model.

## Alternatives rejected

- **A second, smaller app model inside `NatterHost`.** It would be quicker for the first sidebar and wrong from then on: two lifecycle chains, two titling policies, two persistence mappings to keep in step, with no test that they agree.
- **Move `AppModel` into `NatterComposition`.** That target is the in-process deployment's wiring, and ADR 0012 expects it to *shrink* to `InProcessComposition.make` + `ChatConfig` when the network transport arrives. Putting the app's conversation list there would give it a second reason to exist.
- **Keep testing through `@testable import NatterApp`.** That was the one "test depends on an executable" exception in `modules.json`, and PR 0.1 already called it the exception it wanted exactly one of. With the code in a library, the exception is simply gone.

## Consequences

- `NatterCompositionTests` no longer depends on `NatterApp`. `AppModelApprovalRecordingTests` and `AppSnapshotTests.swift`'s suites moved to `NatterAppModelTests`, and no test target depends on an executable any more.
- Warnings-as-errors now covers `AppModel`, and immediately surfaced a real one. `waker.onStats` captured the model strongly while the model owns the waker, which is a retain cycle. It was fixed with an outer `[weak self]`. It was harmless in practice, since the model lives as long as the app, but it was the kind of thing the `NatterApp` target's allowed warnings (kept for `EventLoopWaker`) had been hiding.
- `NatterHost` can host the same model, which is ADR 0015's next step. `backends` is how `--headless` reaches it.
- Behaviour is meant to be unchanged: the same code, the same construction, the same hooks. A dogfood session is the check. Since this touches the running app, it goes through `scripts/update-app.sh update`, never `make-app.sh` by hand.

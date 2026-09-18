---
status: accepted
date: 2026-09-12
deciders: Hevi, with Claude
---
# 0005. swift-testing over XCTest

## Context

The repository has zero unit tests. Verification is five shell scripts grepping a shared prose log, plus a Python driver (`permission_driver.py`) whose history records fixed sleeps racing the prompt. The refactor needs: a parameterised form for the 26-row narration table in `verify-narration.sh`; async tests against actors without sleep-based expectations; and a runtime skip mechanism for tests that need a mic, a window server, Claude auth or FoundationModels so CI can run the rest. `Testing.framework` is present in the Swift 6.2.3 SDK on the development Mac (checked 2026-09-12).

## Decision

swift-testing only (`import Testing`, `swift test` as the runner). No XCTest anywhere in the repository.

Reasons, tied to this codebase:
- `@Test(arguments:)` is the narration table natively, with one failure report per row and the row's label in the output. XCTest needs a hand-rolled loop and reports the first failure only.
- `@Test func f() async throws` with `#expect(await actor.prop == x)` tests actors directly. `XCTestExpectation` around actors is exactly the awkwardness that produces sleeps.
- Traits are the skip mechanism: `.enabled(if: Capabilities.audioInput)`, `.tags(.security)`, `.timeLimit`, `.serialized`.
- Its macros ship in the toolchain, so the "no plugin macros" rule (`CONVENTIONS.md` §4, incident in `scripts/dev-loop-prompt.md`) is not triggered.

## Alternatives rejected

- **XCTest.** Rejected for the three reasons above; it remains the fallback if `swift test` proves not to work on a Command-Line-Tools-only Mac (plan §6 risk 8, to be verified in PR 0.1). The test bodies port mechanically (`#expect` → `XCTAssert`); nothing in the architecture depends on the framework.
- **Both, as convenient.** Rejected: two assertion idioms in one repository is the kind of inconsistency the quality ratchet exists to prevent.
- **Keep shell probes as the only tests.** Rejected: they need a quiet machine, depend on a shared self-deleting log, and cannot express "time alone never answers an ask" without a 45-second wall-clock wait.

## Consequences

- One test target per module, `<Module>Tests`; its dependency list is itself an architecture assertion enforced by the check. A shared `NatterTestSupport` library holds fakes and `ManualClock`.
- CI skips capability-gated tests via `NATTER_CI=1`, read by `Capabilities` inside the `enabled(if:)` conditions. Note (verified 2026-09-12 on Swift 6.2.3): `swift test` offers `--skip <regex>` by test *name* and `--filter`, but no tag-based skip flag from the command line, so the conditions — not a CLI flag — are what actually skip in CI. Skipped tests are reported as skipped with a reason, never silently passing.
- Test naming convention (`<Unit><Property>Tests`, sentence display names) is recorded in `CONVENTIONS.md` §6 because invariant cards cite tests by display name.

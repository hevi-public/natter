---
status: accepted
date: 2026-09-12
deciders: Hevi, with Claude
---
# 0003. In-process transport first; both sides on one executor at the pivot; network transport later

## Context

ADR 0001 puts a wire protocol between server-side and client-side modules. The eventual deployment is a server process on the Mac Mini and thin clients over Tailscale (`natter-architecture.md`, "don't sync state between devices — centralise it"). But the product today is one macOS app, and the pivot PR that splits the engine must keep every `verify-*.sh` probe and every field-tuned behaviour identical.

Several hazards from the actor refactor (`docs/actor-refactor-spec.md` Part C) depend on the event path being synchronous: G2 (`handle()` must never gain an await), G3 (`stop()` must stay await-free and return post-stop truth), H1/H2 (the CLI reads the actor for status and relies on the snapshot stream being finished only by `deinit`), R5 (field-capture ordering around teardown). Putting a real network hop between the two halves at the same moment as the decomposition would reopen all of them at once.

## Decision

Define the transport as three protocols (`ClientTransport`, `ServerConnection`, `ServerListener`) and ship one implementation now: `InProcessLink`, two `AsyncStream`s through the JSON codec (so a type that is not wire-safe fails today, not when the first socket appears). At the pivot, `ChatEngine` becomes a façade that builds one `SessionServer`, one `VoiceClient` and one `InProcessLink` with a shared flight recorder, and **both sides are confined to the façade's executor** — direct calls, no awaits — so G2/G3/H1/H2/R5 hold unchanged. Separate executors arrive with the network transport; at that point `stop()` becomes async and the lifecycle coordinator is adapted, as its own decision.

## Alternatives rejected

- **WebSocket transport from day one.** Rejected: it forces async boundaries into the event path during the very PR that is hardest to verify, and it needs a daemon, a listener and an auth story that nothing else in the plan needs yet. Nothing is lost by deferring — the protocol types are identical.
- **No protocol until a second client exists; call server objects directly.** Rejected because the first client would become the de-facto spec ("specify the protocol before building the first client", `natter-architecture.md`), and because the JSON round-trip is the only thing that catches a non-`Codable` type leaking onto the wire.
- **Two actors from the start, with awaits across the link.** Rejected for the hazards above; the design doc records that a separate `Conversation` actor "would force awaits into the event path and buys nothing until conversations live in separate processes" (see also ADR 0009).

## Consequences

- `InProcessLink` is small (~80 lines) and is also the test transport with `drop/delay/disconnect` in `NatterTestSupport`, which is what makes replay-from-cursor and snapshot-fallback testable without sockets.
- Protocol golden fixtures (one JSON file per message case) are committed from Phase 2, so any wire change is a visible diff in the PR.
- A future `natterd` is `NatterServer` plus a listener; nothing is re-cut.
- *Noted 2026-09-13, PR 8.1:* the façade is gone and the executor rule is unchanged — the host is `NatterComposition.VoiceSession`, both halves are still confined to its executor, and the link is still the synchronous hand-off 6.3 made it. ADR 0012 records why the host is in a composition target rather than in NatterClient, and what this ADR's "separate executors arrive with the network transport" will actually move.
- Open risk carried forward (plan §6): approval announcement latency across `approvalRequested`/`approvalPhrased` must be confirmed identical in-process with the narrator on and off.
- *As implemented 2026-09-17 (owner review of PR #130, issue #132, natter#TBD):* the async family this ADR specified — `ClientTransport`/`ServerConnection`/`ServerListener` and `InProcessLink`'s `pair()`/`connect(to:)` conformer of them — was removed as unreachable. It never had a second conformer, `grep -rn` for the three protocol names outside `Transport.swift` found only tests of the async family itself, and the "test transport with `drop/delay/disconnect`" this entry once cited was never actually built in `NatterTestSupport` (checked at removal time; its module doc's mention of one was corrected in the same change). `SynchronousInProcessLink` — what PR 6.3 actually wired both halves through, and what this ADR's "both sides are confined to the façade's executor" describes — is what runs, and is unaffected. Replay-from-cursor stays testable exactly as this ADR asked: `Tests/NatterServerTests/ReplayAndSnapshotTests.swift` and the 16 goldens under `Tests/NatterReplayTests/Goldens` are untouched. The three protocols and an async conformer are the shape to reintroduce when a socket transport arrives, this time verified by a second, real conformer rather than carried as a single-implementation abstraction.

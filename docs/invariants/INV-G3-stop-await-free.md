---
id: INV-G3
title: stopInternal() stays await-free so callers can rely on post-stop state being final
status: enforced
incident: an async stop leaves a window where callers cannot tell whether teardown has actually completed — actor-refactor hazard ledger, Part C (paired with R5, H5)
enforced_in: NatterComposition/VoiceSession.swift#stopInternal()
verified_by: NatterCompositionTests/HeadlessEngineTests/typedTurnStages
last_verified: 2026-09-24 by test run (local), natter#181
---
## Why

Like G2, `stopInternal()` is declared as an ordinary synchronous function —
the compiler refuses an `await` inside it directly — and the property that
needs active protection as the code evolves is one level down: `failAndStop`
(the conversation reducer's own path into stopping) is itself
`stopInternal`, and its effect is `.fail`, one of the cases
`EffectKind.requiresAwait` asserts is always `false`
(`ConversationEffectTests.noEffectRequiresAnAwait`). That test pins the
effect vocabulary, not `stopInternal()` itself, which is why it is no longer
the `verified_by`: `HeadlessEngineTests.typedTurnStages` is the executable
half — it calls `engine.stop()` and asserts the returned session id and
transcript as final, with no further wait (review of #130, 2026-09-17).

Being await-free is what lets a caller read `status`/pending speech
immediately after `stop()` returns and trust it as final, rather than racing
a suspension point — the property R5 and H5 (hazard ledger) both depend on
from the client side.

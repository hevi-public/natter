---
status: accepted
date: 2026-09-12
deciders: Hevi, with Claude
---
# 0001. Re-architect along the client/server seam; the protocol carries text and events, never audio; audio stays on the device

## Context

`Sources/SpeechChatCore/ChatEngine.swift` is a single ~2,830-line actor holding at least nine responsibilities (audio graph, voice gating, utterance assembly, agent turn lifecycle, TTS, cue scheduling, approvals, UI publishing, logging). The vault note `natter-refactor.md` (2026-08-31) observed that three roadmap items are blocked by the same property — *one conversation and one audio device assumed throughout*:

- background spokes (natter#16) need conversations to be plural;
- the client/server split (natter#36) needs the agent on a server (the Mac Mini) and audio on whatever device the user is holding;
- typed artifacts (`natter-design.md`) land in the UI-publishing seam.

The shape of the split was decided in the vault on 2026-08-31 (`natter-architecture.md`, "the protocol carries text and events, not audio", recorded on natter#36): the agent stays where the repos and tools are; what moves is audio in and audio out. Speech recognition and synthesis run on the client; only text and events cross the wire. Exactly one client holds a renewable audio lease; approvals are visible on every client and answerable by touch anywhere, but a *spoken* answer is accepted only from the audio holder (corrected by Hevi 2026-08-31 — an earlier draft said approvals "ignore roles", which was too loose; natter#81 is why it matters).

The vault's conclusion: the refactor and the split are the same work, and the protocol must be settled first so the seam is cut in the right place ("don't refactor ahead of a decision").

## Decision

Decompose the engine into server-side modules (agent harness, approvals, conversation, persistence, session server) and client-side modules (audio, voice gate, utterance assembly, speech, cues, voice client), joined by a wire protocol (`NatterProtocol`) whose messages are `Codable` value types carrying text and events only. Listening, speaking, mic state, partial text and barge-in are facts about the device holding audio and are *deliberately not on the wire* — relayed at most as an informational `audioHolderState`, never persisted or replayed.

## Alternatives rejected

- **Server sends synthesised audio.** Rejected in the vault (2026-08-31): adds network latency before the first word, makes audio routing bugs (natter#49) cross-device instead of local, and prevents the Watch from being a real client. Text on the wire also narrows the STT engine choice (natter#15) to things that run on the client, which is the honest constraint.
- **Refactor ChatEngine in place without the protocol.** Rejected because the seam a good decomposition would use *is* the seam the protocol needs; cutting before the protocol exists is a guess, and a second cut later would redo the work.
- **Defer the refactor and add spokes to the existing actor.** Rejected: `inTurn` is a single `Bool` that mic gating, cues, barge-in and status all key off; making it plural inside the actor is the refactor anyway, done without a plan.

## Consequences

- Fourteen library modules with an enforced dependency DAG (`architecture/modules.json`); no client module imports a server module or vice versa.
- Sound cues belong to the client; the server signals state. The server owns the turn — a client vanishing is not a reason to cancel work (`natter-architecture.md`).
- Client-generated message IDs with an idempotent server, cursor + bounded replay + snapshot fallback, and a leased (not flagged) audio claim all follow from "many subscribers, one audio owner".
- Everything audio-shaped that is field-tuned (endpointing, calibration, dedup, gated flush) moves verbatim under replay goldens — it is client code now, but it is not rewritten.
- The harness is pluggable by design (`AgentHarness`, Claude CLI first) so the server does not assume Claude — the vault's "use a platform's strengths, never build the core on them" (2026-08-29).

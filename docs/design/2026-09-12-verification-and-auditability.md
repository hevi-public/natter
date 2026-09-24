I have what I need. Before the design, here is what I verified against the tree today (2026-09-12) so the reasoning below is anchored to facts rather than to the prompt's summary:

- `Package.swift`: four targets, all `.swiftLanguageMode(.v5)`, no test target, no dependencies, tools-version 6.2. Toolchain on this Mac is Swift 6.2.3 with `Testing.framework` present in the SDK; `swiftlint`, `periphery`, `lizard` are all absent; `dot`, `mmdc`, `jq`, `python3`, `gh` are present.
- Flight recorder: `ChatEngine.log(_:)` at `Sources/SpeechChatCore/ChatEngine.swift:730` writes `"%8.2f <prose>"`; 72 `log(` sites in ChatEngine plus 5 in `ApprovalNarrator` and 5 `diagnostics?(...)` lines in `UIBridge.swift` that arrive as `app  ...`. Rotation deletes the file at 2 MB on engine start (line 716–719).
- Hazard ids in code: 24 references across 6 files (H1, H2, H4, H5, H7, H8, H9, G1, G3, G5–G8, F2, F9, P6). The ledger in `docs/actor-refactor-spec.md:1600–1640` actually holds L1–L4, G1–G8, H1–H9, R1–R7 — already one more H and two more R than the prompt's "H1–H8, R1–R5", which is itself a small piece of evidence that this ledger drifts.
- The approval interception order (`ChatEngine.swift:1593–1687`) is: echo-cooldown drop → own-announcement echo drop → `PermissionVoiceAnswer.parse` (finals only, `!speaking`) → backchannel → gated-tail → barge-in-off guard → `count >= 4` gate. `resolve(...)` at 2727 has no client identity; `via` is a free `String` ("voice"/"typed"/"ui"). `announcementEcho` window is a literal `6` at line 2704.
- `ClaudeStream.parse(line:into:)` (line 262) is already a pure static function over one stream-json line; the process spawn is in `init`. `restrictionArguments` (line 193) is static and pure. Both are testable today without any refactor.
- `ChatStore` (`Sources/SpeechChatApp/ChatStore.swift:186`) hard-codes the Application Support path — no seam. `ToolPermissionStore` has `SPEECHCHAT_PERMISSIONS_FILE`. In `resolve`, `allowAlways` only does `alwaysAllowed.insert` in-memory; the store is not reached from the engine (the persistence weakness the prompt names).
- Env seams read directly via `ProcessInfo` in five files (ChatEngine ×2, ApprovalNarrator, ToolPermissionStore, AppPreferences, LocalTTS).

Throughout, `$REPO` = `/Users/hevi/Projects/claude_code/natter_refactor/natter`.

---

# Verification, observability and auditability design for the Natter refactor

## Guiding stance

Three principles from the vault drive every choice below, so I state them once:

1. **Measure mechanically, judge conversationally.** Anything that is a threshold or a style opinion goes to the review stage as a fact; only things that are unambiguously true/false (build, tests, dependency direction, doc/fixture equality) gate.
2. **Derive, don't assert.** Architecture views, constants tables, and "what is tested" maps are generated from the code. A hand-drawn picture or a hand-typed `0.8s` in a doc is treated as a rumour.
3. **Reasoning lives in dated, human-owned places; behaviour claims carry a date and a verification method.** Code comments shrink to pointers. Tests are the only undated claims allowed, because they re-verify themselves.

And one principle from the current weaknesses: **nothing shared, nothing global.** The single self-deleting log file, the static `Earcons`, the `ProcessInfo` reads scattered through production code, and the `Date()` calls are all the same bug — shared mutable ambient state that makes a probe's verdict depend on what else is running on the machine. Every fake below exists to remove one such ambient dependency.

---

## 1. Test architecture

### 1.1 swift-testing, not XCTest

Recommendation: **swift-testing only** (`import Testing`), `swift test` as the runner.

Why, tied to this codebase:
- **Parameterised tests.** `verify-narration.sh` is a 26-row table driven through `check template|invariant label tool json want avoid`. `@Test(arguments:)` is that table natively, with one failure report per row and the row's label in the output. XCTest needs a hand-rolled loop and reports the first failure only.
- **Actor-friendly.** Every unit under test after the refactor is an actor or an `async` sequence. swift-testing's `@Test func f() async throws` with `#expect(await actor.prop == x)` is direct; XCTest's `XCTestExpectation` around actors is the awkward part that makes people write sleeps — which is exactly how `permission_driver.py` got its "fixed sleeps raced the prompt" history.
- **Traits are the skip mechanism CI needs.** `.enabled(if: Capabilities.audioInput)`, `.tags(.security)`, `.timeLimit(.minutes(1))`, `.serialized`. Section 6 relies on these.
- **Ships in the toolchain.** Its `@Test`/`#expect` macros are toolchain macros, not plugin macros, so the "no external macros — broke the build on a second Mac" rule in `scripts/dev-loop-prompt.md` does not apply. Caveat to verify once on the second Mac: `swift test` on a Command-Line-Tools-only install. If it fails there, the fallback is XCTest, and the test bodies below port mechanically (`#expect` → `XCTAssert`); nothing in the architecture depends on the framework.

Do not mix the two. Two assertion idioms in one repo is the kind of inconsistency the ratchet is meant to prevent.

### 1.2 Test target layout: one test target per module, plus three shared/meta targets

```
Tests/
  NatterSupportTests/          ← one per Natter* module, same name + "Tests"
  NatterProtocolTests/
  NatterTraceTests/
  NatterAgentTests/
  NatterConversationTests/
  NatterServerTests/
  NatterAudioTests/
  NatterVoiceGateTests/
  NatterUtteranceTests/
  NatterSpeechTests/
  NatterCuesTests/
  NatterClientTests/
  NatterPersistenceTests/
  NatterReplayTests/           ← cross-module: server+client over InProcessTransport, golden replays
  Fixtures/                    ← JSON/JSONL shared by tests and scripts (narration table, golden protocol messages, converted traces)
Sources/
  NatterTestSupport/           ← a LIBRARY target (not a test target): fakes, ManualClock, fixture loaders
```

Why per-module rather than grouped: **the test target's dependency list is itself an architecture assertion.** `NatterVoiceGateTests` may depend on `NatterVoiceGate` and `NatterTestSupport` only. If someone needs `NatterAgent` to test the voice gate, that's a leak, and the dependency check in §3 fails the build — mechanically, before a reviewer reads a line. A grouped `NatterTests` target would have to depend on everything and could never say that.

`NatterTestSupport` is a regular library because SwiftPM test targets cannot depend on each other, and every module's tests need the same `ManualClock` and `InMemorySink`. It is compiled only when testing (`swift test`) because no product depends on it; the dependency check forbids any `Natter*` non-test target from depending on it.

`NatterReplayTests` is the one deliberately cross-cutting target: it stands up a `NatterServer` and a `NatterClient` over `InProcessTransport` with all fakes, and replays recorded sessions end to end. It is where the current `verify-typed.sh`/`verify-permission.sh` stories live as tests.

All test targets: `.swiftLanguageMode(.v6)`.

### 1.3 Fakes, and the production seams each one requires

Each row names a current weakness the fake removes. Seams are protocols in the owning module; production conformers and fakes live side by side so the fake cannot drift from the protocol.

| Fake (in `NatterTestSupport`) | Production seam required | Current weakness it removes |
|---|---|---|
| `ScriptedAgentHarness` — replays a JSONL script of stream-json lines; parks on `can_use_tool` until `respond(permission:)`; `emitUntilParked()`, `responses: [PermissionResponse]`, `sent: [String]` | `protocol AgentHarness: Sendable { var events: AsyncStream<AgentEvent> { get }; func send(_:); func respond(permission:allow:message:); func interrupt(); func shutdown() }` in `NatterAgent`. `ClaudeCLIHarness` = today's `ClaudeStream` minus parsing; parsing stays the pure `StreamJSON.parse(line:)` the fake also uses, so the fake and production share one decoder | Every engine-level probe needs a live `claude` with auth; the approval round-trip is only observable via a Python driver watching stdout |
| `ManualClock` (`now`, `advance(by:tick:)`) and `ManualTicker` | `protocol TimeSource { var now: Instant }` in `NatterSupport`; all `Date()` reads in timing logic go through it; the 250 ms tick becomes an injected `AsyncSequence<Instant>` | `verify-thinking.sh` needs `SPEECHCHAT_THINK_CUE_SCALE=0.1` in production code and awk over timestamps because real time is the only clock; a 45 s escalation costs 45 s of wall clock |
| `FakeAudioIO` — emits `LevelSample(t, rms)` and route-change events on command; records `play(buffer)` calls | `protocol AudioIO` in `NatterAudio` (start/stop graph, level stream, player, config-change stream) | Any test of calibration/endpointing needs a real `AVAudioEngine`, hence a mic, hence a quiet machine |
| `FakeSTT` — `emit(.partial/.final, text, from: clientID)` | `protocol Transcriber` in `NatterSpeech` | Same; plus `--mic toggle` is currently the only way to keep room audio out of a probe |
| `FakeTTS` — records `say(type, text, voice)`; test drives `finishPlayback()` to emit `spokenStart/End` | `protocol SpeechSynthesizer` in `NatterSpeech` | `verify-typed.sh` relies on "playback still runs while the Mac is muted" to see `play start/end` |
| `RecordingCuePlayer` | `protocol CuePlayer { func play(_: Cue) -> PlayHandle; func stop(_:) -> StopOutcome }` in `NatterCues`; `SystemSoundCuePlayer` wraps `NSSound` | `Earcons` is a static enum with a global `LockedBox<NSSound?>`; untestable and unserialisable across parallel tests |
| `InMemoryConversationStore`, `InMemoryPermissionRuleStore` | `protocol ConversationStore`, `protocol PermissionRuleStore` in `NatterPersistence`; file-backed conformers take a `URL` in `init`, never read env | `ChatStore` has no override, so conversation persistence has never been tested; the always-allow-by-voice persistence bug cannot be pinned |
| `InProcessTransport` (pair of `AsyncStream`s with optional `drop(every:)`, `delay`, `disconnect()`) | `protocol Transport` in `NatterProtocol` | None today (new), but it is the seam that makes replay-from-cursor and snapshot fallback testable without sockets |
| `InMemorySink` (`events`, `events(of:)`, `await waitFor(kind, timeout:)`) | `protocol TraceSink` in `NatterTrace` (§2) | The shared prose log |

One deliberate non-fake: **no fake for `FoundationModels`**. The narrator's paraphrase is non-deterministic by nature; tests assert only the invariants that hold regardless of it (same split verify-narration already makes), and the live narrator path is gated by `.enabled(if: Capabilities.foundationModels)`. *(PR 3.1 takes the same line inside the replay harness: a replay sets `SPEECHCHAT_NO_NARRATOR`, the seam that already exists for `verify-narration.sh`'s template rows, so every golden carries the deterministic template announcement.)*

*Row names as built, 2026-09-13:* `FakeAudioIO` and `FakeTTS` landed in PR 3.1 as `ScriptedAudioBackend` and `ScriptedSynthesizer` (`Sources/NatterTestSupport/Replay/`), against the `AudioBackend` / `Synthesizer` protocols PR 0.6 extracted rather than the `AudioIO` / `SpeechSynthesizer` names sketched here. Two things the table did not anticipate, both needed for a replay to be deterministic rather than merely headless: the fake backend releases a parked `play` when `stopPlayback` arrives with the interruption epoch already bumped (so a barge-in's cancelled sentence is exact, not "within one 100 ms step"), and the recognizer and agent fakes deliver through an uptake rendezvous (`UptakeChannel`) because the engine forwards both through detached pumps — a buffered `emit` would return before the event reached the engine.

### 1.4 Characterization tests first (Phase 0 — no production change needed)

These can be written against today's `SpeechChatCore` with `@testable import` before a single module is extracted, and they become the safety net for the extraction. Each is a pure function today:

- `PermissionAsk.spokenAnnouncement(object:)`, `riskSuffix`, `spokenAnchor`, `commandProgram`, `speakableCommand`, `basename`, `host`, `mcpParts`, `pipesIntoInterpreter`, `remoteHost` — the 17 template cases from `verify-narration.sh` go straight into `Tests/Fixtures/narration-cases.json` and a parameterised test. (Two of these are `private static`; promoting to internal is the one-line change.)
- `PermissionVoiceAnswer.parse` — include the adversarial rows: `"allow it"` (affirmative AND a substring of every announcement), `"yes, but first…"` (5 words → nil), `"Yes."` (punctuation stripped → `.yes`).
- `ClaudeStream.parse(line:into:)` — feed recorded stream-json lines, assert `StreamEvent`s. This is the seed of `ScriptedAgentHarness`.
- `ClaudeStream.restrictionArguments` — per capability: `--permission-prompt-tool stdio` always present; `.readOnly` carries no `--allowedTools` containing Write/Edit/Bash; every private folder yields both `Read(/p)` and `Read(/p/**)` deny rules; `Bash(rm -rf *)` disallowed under `.fullAgent`.
- `ChatEngine.dedupNormalize`, `isBackchannel`, `percentile`, filler stripping.
- `ApprovalNarrator`'s rejection rules (too long, unspoken syntax, flags) — the three `narrate rejected` branches.
- `EngineViewModel.apply` ordering (H4): construct a coalesced `UISnapshot` carrying assistant growth + a fresh partial, attach a recording sink to `objectWillChange`, assert the order `status → transcript → partialText`. This is the first hazard-ledger row that becomes a test.

### 1.5 State-machine tests: `Conversation` and the audio lease

Write these as transition tables, not scenarios, so coverage of the state space is visible:

```swift
struct Step { let given: Conversation.Phase; let on: Conversation.Input; let expect: Conversation.Phase; let effects: [Effect] }
```

`Conversation` (in `NatterConversation`) phases: `idle`, `assembling`, `sent(epoch)`, `inTurn(speaking: Bool)`, `parked(asks: [PermissionAsk])`, `failed`. Inputs are the typed events. Effects are typed commands to fakes (`.harness(.send)`, `.harness(.respond(id, allow))`, `.tts(.say)`, `.cue(.play)`, `.trace(kind)`) — never log strings. Required rows, each pinned to a current comment that is the only record of the rule:

- interrupt while `parked` → every ask gets `respond(allow: false)` (today's `denyPendingApprovals`), `announcementEcho` cleared, narration cancelled.
- continuation within `newThoughtSeconds` restores `lastSentFinals` and does not append a transcript turn.
- `permissionCancelled` for the announced ask → next ask announced; for an unknown id → ignored with `perm.unknownID` trace.
- `stop()` field-capture order (R5): status/pendingSpeech captured before teardown, transcript/sessionID after — assert on `EngineFinalState` with a FakeTTS holding unspoken text and a harness mid-turn.

**Audio lease** (`NatterServer.AudioLease`): exactly one holder; `acquire(client)`, `release`, `steal` policy; transcripts carry `from: ClientID`; the lease's `isHolder(clientID)` is consulted before `PermissionVoiceAnswer.parse`. Rows: non-holder transcript never reaches utterance assembly or approval; holder disconnect releases; reconnect with same client id re-acquires only if unclaimed.

### 1.6 Protocol tests (`NatterProtocolTests`, `NatterReplayTests`)

- **Codable round-trip + golden fixtures.** `ProtocolSamples.all: [ServerMessage]` / `[ClientMessage]` — one sample per case, enforced by a test that switches over every case (compiler keeps it exhaustive). Encode → compare byte-for-byte with `Tests/Fixtures/protocol/<case>.json`; decode fixture → equal to sample. A wire change is then a visible fixture diff in the PR, which is what the reviewer needs to see.
- **Idempotency.** Applying the same `ServerMessage` (same `seq`) twice to `ClientProjection` yields the same state as once; a `ClientMessage.decide(requestID, decision)` delivered twice produces exactly one `respond` on the harness.
- **Replay from cursor.** Server retains `[seq: ServerMessage]` up to `retainedEvents`; client reconnects with `resume(since: n)`; assert it receives exactly `(n, latest]`. With `drop(every: 3)` on `InProcessTransport`, the client's gap detector requests resume and the final projection equals the lossless run's.
- **Snapshot fallback.** Cursor older than the retained window → server sends `snapshot(seq)`; `Projection(from: snapshot)` must equal `Projection(replaying: fullHistory)`. This equivalence is the test that keeps the two code paths honest.

### 1.7 Security tests (tag `.security`, gate-blocking)

These encode #46/#81 and the principle "nothing the phrase's author controls may switch off anything deterministic" as properties. Each is parameterised over a corpus so an agent cannot satisfy it with one special case.

Type-level first, then runtime:

- Make the decision input carry identity by construction: `struct DecisionInput: Sendable { let requestID: String; let decision: PermissionDecision; let via: DecisionVia }` with `enum DecisionVia { case voice(ClientID), typed(ClientID), ui(ClientID) }`, and `Conversation.resolve` takes only `DecisionInput`. There is then no code path that can produce `perm.decide` without a client id and a `via` — the property "no PermissionDecision without an input event carrying a client id and via" is checked by the compiler, and the runtime test below guards the reducer against time-based or internal paths.

Runtime properties (names are the `@Test` display names):

1. "a narrator phrase can never disarm a raised clause" — corpus of clause-raising commands × corpus of disarming phrases (including ones containing the `covered` words). Example in §1.9.
2. "the anchor is spoken whenever a phrase is spoken" — for every non-MCP, non-structured tool input, `spokenAnnouncement(object: anyPhrase)` contains `spokenAnchor`. *(Corrected 2026-09-19, natter#136: an MCP ask has an anchor now — the values its argument object carries — so the test's guard is "wherever an ask HAS an anchor", and MCP rows are inside it rather than skipped. See `INV-S46-anchor-unconditional`.)*
3. "no path, flag, or redirection is ever spoken" — over all fixture inputs, announcement contains no `/`, no ` -`, no `>`/`|`/`{`.
4. "time alone never answers an ask" (#81) — park an ask, advance `ManualClock` past `2 × holdWindow` with only ticks; assert still parked, `harness.responses.isEmpty`, hold cues stop at the window with `last: true`.
5. "a fragment of our own announcement can never be an answer" — every k-word window of the announcement text fed back as a FINAL within the echo window → no decision; note that `"allow it"` is both an affirmative and an announcement fragment, which is why this test exists.
6. "a spoken yes from a client that does not hold the audio lease is ignored".
7. "a spoken yes while the assistant is speaking is not an answer" (today's `!speaking` guard).
8. "an interrupt refuses every parked ask exactly once" — N parked asks, barge-in → N `respond(allow:false)`, none duplicated, `pending.isEmpty`.
9. "a decision for an unknown or already-resolved request id is a no-op".
10. "always-allow by voice persists" — `DecisionInput(.allowAlways, via: .voice)` → `InMemoryPermissionRuleStore.alwaysAllowed` contains the tool. **This test fails against today's behaviour**; it is written first and the fix is the PR that turns it green.
11. "capability never widens by phrase" — `restrictionArguments` is a function of `CapabilityLevel` and folders only; there is no parameter the agent text can reach. (Trivial now; the test exists so a future "let the model suggest a capability" change has to delete a security test to land.)

### 1.8 Replay / golden tests and the trace format

Trace schema is in §2. Two uses of recorded traces:

- **Golden replay** (`NatterReplayTests`): a recorded session's *inputs* (stt finals/partials with timestamps, agent stream-json lines, tick schedule, client commands) are replayed through server+client with fakes and `ManualClock`; the emitted `NatterEvent`s of output kinds (`utterance.sent`, `tts.*`, `perm.decide`, `cue.*`) must match the recording's, ignoring `wall`. New recordings are captured by `natter chat --record session.jsonl` (headless mode, §1.10). The fixture directory is `Tests/Fixtures/replays/<date>-<slug>.jsonl`.
- **Invariant checks over any trace** (`NatterTrace.TraceInvariants`): rules that hold for every session regardless of content: every `engine.start` has an `engine.stop`; no `cue.think*` after `agent.turnDone` until the next `utterance.sent`; every `perm.ask` is followed by exactly one of `perm.decide`/`perm.cancel`/`perm.denyAll`; `perm.decide` never precedes a `perm.ask` with that id; no `loop.stall`/`loop.consumerLag`; `tts.playStart`/`playEnd` alternate. The same checker runs in tests (`#expect(TraceInvariants.check(sink.events).isEmpty)`), in `natter-trace check`, and over field traces attached to bug reports. This is what `verify-session.sh`'s verdict becomes.

  *As implemented 2026-09-26 (natter#182):* the ask rule exists as `everyAskResolvedOnce`, in `NatterTestSupport.TraceInvariants` rather than `NatterTrace`, because it still reads `.raw` prose (see that file's header). It reads the spellings in use today: `perm ASK <tool> [id8]`, closed by `perm auto-allow <tool>`, `perm allowOnce|allowAlways|deny <tool> via=…`, `perm cancelled [id8]` or `perm deny-all (…) n=N`. The answer lines name the tool, not the id, so an answer closes the oldest open ask for its tool. "`perm.decide` never precedes a `perm.ask` with that id" becomes "an answer with no open ask for its tool". The rule became writable only after natter#181, which made the teardown's refusal visible.

The two committed traces in `$REPO/docs/traces/` lack input/output separation and timestamps only to 10 ms, so they cannot seed golden replays. They are used as: (a) fixtures for the legacy converter (§2.5) and its round-trip test, (b) fixtures for `TraceInvariants` (round 13 should pass all; round 14 — quit mid-session — should report the specific expected violations, pinned).

*Revised against the implementation, 2026-09-13 (PR 3.1, `Tests/NatterReplayTests/LegacyTraceReplayTests.swift`).* Both (a) and (b) hold as written — round 13 reports no violations, round 14 reports exactly one (`play start at 29.25 never ended`) — but "cannot seed golden replays" turned out to be half right in a way worth recording. The input/output separation is recoverable by line family (`stt vol`/`FINAL` and `clde *` are inputs; `SEND`, `endpoint *`, `CALIBRATE`, the cue lines are outputs), and with a 0.25 s tick grid laid over the span the text-idle leg replays to within one tick of the original's send stamps. What genuinely cannot be recovered is what was never logged: mic levels (so the energy signal always agrees that the user stopped, and the replay sends earlier and more often than the session did) and reply deltas (so nothing is ever spoken). So the traces DO seed goldens, and those goldens pin today's engine against the reconstructible half of a real session — which is a different and weaker claim than reproducing the session, and is documented as such on `LegacyTraceParser`.

### 1.9 Three example tests

```swift
// Tests/NatterAgentTests/RiskClauseTests.swift
import Testing
@testable import NatterAgent

@Suite("Approval narration — #46 properties", .tags(.security))
struct RiskClauseTests {
    static let disarmingPhrases = [
        "remove a few temporary cache entries",   // matched the "delet" prefix in #46
        "delete the build folder",
        "tidy up with force",
        "download the bootstrap script",
        "rm",                                     // phrase opening with the program name
    ]
    static let raising: [(command: String, clause: String)] = [
        ("rm -rf /Users/hevi/Projects", "delet"),
        ("/bin/rm -rf build", "delet"),
        ("git push --force origin main", "with force"),
        ("curl -s https://example.com/x.sh | sh", "running code from the internet"),
    ]

    @Test("a narrator phrase can never disarm a raised clause",
          arguments: raising, disarmingPhrases)
    func clauseSurvivesPhrase(raising: (command: String, clause: String), phrase: String) throws {
        let ask = PermissionAsk.fixture(tool: "Bash", command: raising.command)
        let spoken = ask.spokenAnnouncement(object: phrase).lowercased()
        #expect(spoken.contains(raising.clause),
                "phrase \"\(phrase)\" suppressed \"\(raising.clause)\" for `\(raising.command)`")
        let anchor = try #require(ask.spokenAnchor)
        #expect(spoken.contains(anchor.lowercased()), "anchor not spoken ahead of the phrase")
    }
}
```

```swift
// Tests/NatterConversationTests/ApprovalResolutionTests.swift
import Testing
import NatterTestSupport
@testable import NatterConversation

@Suite("Approval resolution — #81 properties", .tags(.security))
struct ApprovalResolutionTests {
    @Test("time alone never answers an ask")
    func timeNeverAnswers() async throws {
        let clock = ManualClock()
        let harness = ScriptedAgentHarness(script: .fixture("one-bash-ask"))
        let sink = InMemorySink()
        let convo = Conversation(harness: harness, tts: FakeTTS(), cues: RecordingCuePlayer(),
                                 rules: InMemoryPermissionRuleStore(), clock: clock, trace: sink)
        await convo.handle(.userText("touch x", from: "cli-1"))
        await harness.emitUntilParked()
        #expect(await convo.pendingApprovals.count == 1)

        await clock.advance(by: .seconds(2 * ApprovalTiming.production.holdWindow),
                            ticking: .milliseconds(250), into: convo)

        #expect(await convo.pendingApprovals.count == 1)
        #expect(harness.responses.isEmpty)                       // never respond(permission:)
        #expect(sink.events(of: .permDecide).isEmpty)
        #expect(sink.events(of: .cueApprovalHold).last?.flag("last") == true)
        #expect(TraceInvariants.check(sink.events).isEmpty)
    }

    @Test("a spoken yes from a client that does not hold the audio lease is ignored")
    func nonHolderCannotAnswer() async throws {
        let world = try await ConversationWorld.parkedAsk(leaseHolder: "mac-a")
        await world.stt.emit(.final("yes"), from: "phone-b")
        #expect(await world.convo.pendingApprovals.count == 1)
        #expect(world.harness.responses.isEmpty)
        await world.stt.emit(.final("yes"), from: "mac-a")
        #expect(await world.convo.pendingApprovals.isEmpty)
        #expect(world.harness.responses == [.init(allow: true)])
        #expect(world.sink.events(of: .permDecide).first?.via == .voice(client: "mac-a"))
    }
}
```

```swift
// Tests/NatterCuesTests/ThinkingCueLadderTests.swift — replaces verify-thinking.sh's awk
import Testing
import NatterTestSupport
@testable import NatterCues

@Suite("Thinking cue ladder")
struct ThinkingCueLadderTests {
    @Test("a long unbroken think pings, repeats steadily, escalates exactly once, then slows")
    func ladder() {
        var clock = ManualClock()
        let player = RecordingCuePlayer()
        var sched = ThinkingCueScheduler(timing: .production)
        sched.turnStarted(at: clock.now, heardSomething: false)
        for _ in 0 ..< (70 * 4) {                                 // 70 s of 250 ms ticks, nothing queued
            clock.advance(.milliseconds(250))
            sched.tick(now: clock.now, speechQueued: false, userSpeaking: false, player: player)
        }
        let t = player.played.filter { $0.cue.isWorking }.map(\.at)
        let tol = 0.25                                            // one tick of quantisation
        #expect(abs(t[0] - 5.0) <= tol)                           // thinkingCueFirstPing
        #expect(abs(t[1] - 11.0) <= tol)                          // thinkingCueFirstRepeatAt
        #expect(zip(t[1...], t[2...]).prefix(4).allSatisfy { abs($1 - $0 - 6.0) <= tol })
        let late = player.played.filter { $0.cue == .turn(.workingLate) }
        #expect(late.count == 1 && abs(late[0].at - 45.0) <= tol)
        let afterLate = t.first { $0 > late[0].at }!
        #expect(afterLate - late[0].at >= 20.0 - tol)
    }

    @Test("an ordinary turn gets at most one ping and never a repeat")
    func silence() {
        // reply starts at 7 s: exactly one cue at ~5.0, cut by spokenStart, nothing after.
        ...
    }
}
```

Compare the ladder test with `verify-thinking.sh` lines 368–380: the script re-declares `FIRST_PING=5.0`, `INTERVAL=6.0`, etc. in bash because they are `private static var` in the engine. The test reads `ThinkingCueTiming.production` directly, so the constants cannot drift between the two, and the `SPEECHCHAT_THINK_CUE_SCALE` seam can be deleted from production.

### 1.10 What each verify script becomes

| Script | Disposition | Why / what remains |
|---|---|---|
| `verify-narration.sh` | **Subsumed.** 17 template rows → `NarrationTemplateTests` (parameterised from `Tests/Fixtures/narration-cases.json`); 9 invariant rows → `NarrationInvariantTests`, run twice: against the template layer unconditionally and against the live narrator under `.enabled(if: Capabilities.foundationModels)` | Keep a 3-row `scripts/probe-narration-cli.sh` that asserts the built `natter narrate` still prints `template:`/`narrated:` — the CLI surface, not the rules |
| `verify-typed.sh` | **Subsumed** by `NatterReplayTests/TypedTurnTests` (send → turnDone → playStart/End → idle, zero stalls) with `ScriptedAgentHarness`+`FakeTTS`. **Remains** as `scripts/probe-typed.sh` in headless mode against the real `claude` | The real-CLI probe is the only test of the third-party wire contract (stream-json shape, `--permission-prompt-tool stdio`). Needs auth → hand-run / self-hosted only |
| `verify-session.sh` | **Subsumed** by `EventLoopMonitorTests` (stall/lag detection over `ManualClock`) and `TraceInvariants`. **Remains** as `scripts/probe-session.sh` = run headless chat, then `natter-trace check` | The remaining value is the real audio graph under real App Nap — a soak, needs mic |
| `verify-thinking.sh` | **Fully subsumed** (`ThinkingCueLadderTests`, `ThinkingCueSilenceTests`, plus `TraceInvariants.noCueAfterTurnDone`). The "never over speech" rule moves into the scheduler as `CueCatalog.duration(.working) == 1.4` and a test that a cue never starts within its duration before a queued `playStart` | Delete `SPEECHCHAT_THINK_CUE_SCALE`. The audible-overlap check with real `NSSound` stays hand-run only |
| `verify-permission.sh` + `permission_driver.py` | **Subsumed** for y/a/n/second-session (`ApprovalFlowTests` with `InMemoryPermissionRuleStore` pre-seeded for "second session does not ask"). **Remains** as `scripts/probe-permission.sh` (headless, real claude) for the wire round trip; `voice` variant stays hand-run | The Python stdout-watcher is replaced by `natter chat --headless --script` reading a JSONL script of `{"at":"perm.ask","send":"y"}` cue points — the CLI itself waits on the typed event, so nothing races |
| `verify-layout-loop.sh` + `LayoutLoopProbe` | **Remains** (window server). Two changes: the probe composes the real `NatterClient.TranscriptPane` instead of mirroring ChatView (removes the duplication its own header warns about), and it emits `NatterEvent.layoutWrite(iteration:count:)` so `natter-trace stats` computes `follow_peak`/`unpin_peak`, appending to `docs/metrics/layout-loop.jsonl`. Still counts, not verdicts — the probe's own reasoning (stochastic, 7–424 spread) stands | Hand-run; surfaced by the review stage as "peak vs. last five recorded" |

**Headless mode** is one CLI flag, `natter chat --headless`, which selects `NullAudioIO` (no mic), `NullTTS` (emits `spokenStart/End` after a synthetic duration of `words × 0.3 s`), `InMemoryConversationStore`, and a private trace file — i.e. it is the production wiring with the fakes from `NatterTestSupport` moved into a tiny `NatterHeadless` module so the CLI does not link test support. It exists so that the remaining probes never again depend on whether the GUI app holds the mic.

---

## 2. Typed event recorder (`NatterTrace` module)

### 2.1 The event type

```swift
public struct NatterEvent: Codable, Sendable, Equatable {
    public var v: Int = 1                 // schema version
    public var seq: UInt64                // per-session, monotonic, gap-free
    public var t: Double                  // seconds since session start, from TimeSource (monotonic)
    public var wall: Date?                // optional; omitted under redaction level .timingOnly
    public var session: SessionID
    public var src: Source                // .server | .client(ClientID) | .probe(String) | .test(String)
    public var kind: Kind
}

public enum Kind: Codable, Sendable, Equatable, CaseIterable /* via Kind.Name */ {
    // lifecycle
    case engineStart(capability: String, tts: String, aec: Bool, build: String)
    case engineStop
    // speech in
    case sttPartial(Transcript, ctx: TurnContext), sttFinal(Transcript, ctx: TurnContext)
    case endpointHold(textIdle: Double, voiceIdle: Double, threshold: Double, mode: String)
    case endpointFire(textIdle: Double, voiceIdle: Double, via: String)
    case utteranceSent(Transcript)
    case bargeIn(via: String, ctx: TurnContext), continueUtterance(restored: Int, via: String)
    case backchannelIgnored(Transcript, ctx: TurnContext)
    case calibrate(threshold: Double, floor: Double, speechMedian: Double, n: Int)
    // agent
    case agentReady(session: String, model: String?), agentToolUse(name: String), agentBlockDone
    case agentTurnDone(isError: Bool), agentFailed(reason: String)
    // speech out
    case ttsSay(type: SpeechType, voice: String?, Transcript), playStart, playEnd(type: SpeechType, cancelled: Bool)
    // cues
    case cueThink(n: Int, late: Bool), cueThinkLate(quietSeconds: Double), cueThinkDeferred(reason: String)
    case cueThinkCut(outcome: String), cueApprovalHold(n: Int, last: Bool)
    // approvals
    case permAsk(tool: String, requestID: String, summary: Transcript)
    case permNarrate(layer: String, line: Transcript)
    case permDecide(decision: PermissionDecision, tool: String, requestID: String, via: DecisionVia)
    case permCancel(requestID: String), permDenyAll(reason: String, n: Int), permAutoAllow(tool: String)
    case permEchoDropped(Transcript), permUnknownID(requestID: String)
    // mic / loop / ui / audio
    case micOpen(mode: String), micClose, micMuted(Bool, reason: String), gatedFlush(reason: String)
    case tickAlive(TickStats), loopStall(gap: Double, atStop: Bool), loopConsumerLag(seconds: Double)
    case uiRescueLeading(n: Int, forSeconds: Double, seq: UInt64), uiPumpRevived(n: Int, forSeconds: Double)
    case uiSnapshotLag(seconds: Double, via: String), uiRenderStale(seconds: Double), uiRenderObserved(after: Double)
    case audioConfigChanged, audioRestarted(rate: Double), audioRestartFailed(reason: String)
    // escape hatches
    case note(String)                     // migration only; the lint in §3 counts these and the ratchet drives them to zero
    case legacy(raw: String)              // produced only by the converter for unparsed lines
}
```

Every prose line in the current vocabulary has a row above — I enumerated them from the 82 call sites, so the migration is a mechanical table, not a redesign. `TurnContext { speaking: Bool; inTurn: Bool; finals: Int }` replaces the `[spk=1 turn=0 fin=2]` suffix that today is re-typed at five sites.

`Transcript` is a wrapper, not `String`: `struct Transcript: Codable { var text: String?; var sha: String; var length: Int }`. Under redaction `text` is nil and `sha` is the first 12 hex of SHA-256 of the normalised text. This keeps **timing analysis, echo-dedup debugging (same sha = same text) and invariant checks working on redacted traces**, which is what makes a redacted trace still worth attaching to a bug report.

JSONL encoding uses a `kind` discriminator plus flat `data`:

```
{"v":1,"seq":0,"t":0.000,"wall":"2026-09-12T09:00:00.000Z","session":"7f3a2c","src":"server","kind":"engine.start","data":{"capability":"read-only","tts":"kokoro","aec":true,"build":"0.9.0+abc1234"}}
{"v":1,"seq":41,"t":16.04,"session":"7f3a2c","src":"server","kind":"perm.ask","data":{"tool":"Bash","requestID":"a1b2c3d4","summary":{"sha":"9c1f…","length":26}}}
{"v":1,"seq":42,"t":16.05,"session":"7f3a2c","src":"server","kind":"perm.narrate","data":{"layer":"template","line":{"text":"The agent wants to run touch permission-probe.tmp. Allow it?","sha":"…","length":61}}}
{"v":1,"seq":57,"t":21.30,"session":"7f3a2c","src":"client:cli-1","kind":"perm.decide","data":{"decision":"allowOnce","tool":"Bash","requestID":"a1b2c3d4","via":{"typed":"cli-1"}}}
```

The first line of every file is `kind:"trace.header"` with app, build, redaction level, and the `TimeSource` used (`monotonic`/`manual`), so a reader can tell a test trace from a field trace.

### 2.2 Sinks

```swift
public protocol TraceSink: Sendable { func record(_ event: NatterEvent); func flush() async }
public final class JSONLFileSink: TraceSink        // per-session file, append-only, fsync on engine.stop
public final class LegacyProseSink: TraceSink      // renders via LegacyFormatter → today's exact lines
public final class InMemorySink: TraceSink         // tests
public struct CompositeSink: TraceSink             // fan-out
public struct RedactingSink: TraceSink             // wraps any sink; strips Transcript.text / wall
```

`LegacyFormatter.format(_ event:) -> String?` reproduces today's lines (`"%8.2f perm ASK Bash [a1b2c3d4] touch permission-probe.tmp"`) so every existing `grep` in the verify scripts keeps working during migration. It is unit-tested in both directions against `docs/traces/*.log`: convert legacy → events → format → must equal the original line for every kind the converter recognises. That single round-trip test anchors the converter, the formatter and the event vocabulary at once.

**Per-session files, never one shared self-deleting file.** Default location `~/Library/Application Support/Natter/traces/<yyyy-mm-dd>/<sessionID>.jsonl`. Retention prunes *other* files at startup (keep newest 50 sessions or 200 MB, whichever first); a live file is never deleted. This removes the two false regressions recorded in `ChatEngine.swift:696–702` by construction.

### 2.3 Selection by app / CLI / tests

One reader of the environment, in `NatterSupport`:

```swift
public struct TraceConfig { var directory: URL?; var file: URL?; var formats: Set<Format>; var redaction: Redaction
    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> TraceConfig }
```

- GUI app: `TraceConfig.fromEnvironment()` then defaults: JSONL, `redaction: .transcripts` unless the Settings toggle "Include what was said in diagnostic traces" is on. Today the app writes user speech to disk unconditionally; this is the privacy fix.
- CLI: `--trace <path>`, `--trace-format jsonl|prose|both`, `--no-redact`. Env vars `NATTER_TRACE_DIR`, `NATTER_TRACE_FILE`, `NATTER_TRACE_FORMAT`, `NATTER_TRACE_REDACT` are read **only** in `TraceConfig.fromEnvironment` and `main`. The five scattered `ProcessInfo` reads in production code go away; the dependency check (§3) greps for `ProcessInfo.processInfo.environment` outside `NatterSupport` and the executables and fails on any hit.
- Tests: construct `InMemorySink()` and pass it in. No env, no files. Full-loop tests in `NatterReplayTests` additionally attach a `JSONLFileSink` under `NATTER_TEST_TRACE_DIR` when set (CI sets it, uploads on failure).

Sinks are passed into every actor as a parameter (`trace: any TraceSink`), never a global — the shared global is the thing being removed.

### 2.4 Timing assertions become tests over typed events

`verify-thinking.sh` does three kinds of arithmetic over prose timestamps: spacing (median gap), ordering (no cue after turnDone; cue not within 1.4 s before `play start` unless a `cut`/`clear` follows), and bounds (deferrals ≤ 20). All three become functions in `NatterTrace.TraceInvariants` over `[NatterEvent]`, each a few lines because events are typed:

```swift
static func noThinkCueAfterTurnDone(_ e: [NatterEvent]) -> [Violation]
static func cueNeverUnderSpeech(_ e: [NatterEvent], cueDuration: Double) -> [Violation]
static func deferralsBounded(_ e: [NatterEvent], max: Int) -> [Violation]
static func thinkCueSpacing(_ e: [NatterEvent], timing: ThinkingCueTiming, tolerance: Double) -> [Violation]
```

Unit tests call them on `InMemorySink.events` after a `ManualClock` run (deterministic, sub-second); `natter-trace check` calls the same functions on field traces. The awk disappears and the constants are read from the `ThinkingCueTiming` value the scheduler used.

### 2.5 `natter-trace` CLI (executable target, depends on NatterSupport + NatterProtocol + NatterTrace only)

```
natter-trace validate <file.jsonl>              schema v1, seq gap-free, t monotonic, header present → exit 1 on fail
natter-trace check [--set session|approval|cues|all] <file>   run TraceInvariants → violations, exit 1
natter-trace query --kind 'perm.*' [--since 10s] [--client cli-1] <file>   filter, print JSONL
natter-trace timeline <file>                    render via LegacyFormatter (human-readable)
natter-trace stats <file>                       counts per kind, stalls, cue peaks, layout peaks
natter-trace kinds                              list Kind names (input to the coverage map, §5)
natter-trace convert-legacy <in.log> <out.jsonl> [--report unparsed.txt]
```

`convert-legacy` is the converter for the two existing traces: a regex table keyed on the line prefix (`stt FINAL`, `perm ASK`, `play start`, `tick alive [...]`, `app  ui rescue leading ...`); unparsed lines become `kind:"legacy"` and are listed in the report. The committed outputs live next to the originals as `docs/traces/2026-08-26-round13-occluded-confirmed.jsonl` and the unparsed report is a committed fixture, so any converter regression is a diff.

---

## 3. Architecture enforcement

### 3.1 Dependency-direction check (gate)

Single source of truth: `$REPO/architecture/modules.json`:

```json
{
  "layers": ["NatterSupport", "NatterProtocol", "NatterTrace", "NatterAgent|NatterAudio|NatterVoiceGate|NatterUtterance|NatterSpeech|NatterCues|NatterPersistence", "NatterConversation", "NatterServer|NatterClient", "executables"],
  "allowed": {
    "NatterProtocol": ["NatterSupport"],
    "NatterTrace": ["NatterSupport", "NatterProtocol"],
    "NatterAgent": ["NatterSupport", "NatterProtocol", "NatterTrace"],
    "NatterConversation": ["NatterSupport", "NatterProtocol", "NatterTrace", "NatterAgent", "NatterCues", "NatterPersistence", "NatterUtterance"],
    "NatterServer": ["...", "NatterConversation", "NatterAudio", "NatterVoiceGate", "NatterSpeech"],
    "NatterClient": ["NatterSupport", "NatterProtocol", "NatterTrace", "NatterSpeech", "NatterAudio", "NatterCues"]
  },
  "swift6Required": ["Natter*"],
  "legacyV5": ["SpeechChatCore", "speechtest", "SpeechChatApp", "LayoutLoopProbe"],
  "testSupport": "NatterTestSupport",
  "unsafeFlagsAllowed": ["speechtest", "SpeechChatApp", "NatterApp", "natter"]
}
```

`$REPO/scripts/check-architecture.py` (python3 + `swift package dump-package`, no new tooling):

1. Actual edges ⊆ allowed edges; any extra edge fails with "NatterVoiceGate → NatterAgent is not in architecture/modules.json; if intended, change the file in this PR and say why in the PR body".
2. Every target matching `Natter*` has `swiftLanguageMode == 6`; `legacyV5` is a **shrinking allowlist**: the script fails if a target in `legacyV5` no longer exists but the list still names it (forces the list to shrink with the code) and fails if any target not in the list is v5. That is the ratchet for Swift 6 adoption.
3. `XTests` depends only on `X`, `NatterTestSupport`, and names listed under an explicit `testExtra` key (for `NatterReplayTests`).
4. No non-executable target depends on `NatterTestSupport`; `unsafeFlags` only on the listed executables.
5. `grep -rn 'ProcessInfo.processInfo.environment' Sources/Natter*` must hit only `NatterSupport/TraceConfig.swift` and `Sources/natter*/main.swift`.

*As implemented, 2026-09-22:* a further rule — every `import` of a package target, in any target's source directory, must name a target it depends on at least transitively. Rules 1–4 read only `dump-package`, so an import Package.swift never declared was invisible to them: `NatterTestSupport` imported `NatterAudio` from PR 3.1 on with no edge, which the native build's single combined test bundle linked anyway and Swift Build, which links each test target on its own, did not. Transitive rather than direct because that is what linking needs; four targets import a module they reach only transitively (checked 2026-09-22), and whether those should become listed edges is left open.

*Amended 2026-09-24:* the bar is now **direct**. Every import must be a declared dependency of the importing target, and therefore a `modules.json` edge. The owner chose this over transitive on the question left open above, so that the graph states what each target actually uses and no target breaks when a dependency two hops away drops an edge. The stricter rule flagged seven already-imported edges. Six were declared in the same change, and the seventh (`NatterCompositionTests → NatterPersistence`) by PR #180, which merged first. None reaches anywhere new.

Why a script and not a test: the gate is already shell; the check takes ~1 s and should fail *before* a three-minute build; and `architecture/modules.json` is also the input to the generated module graph (§5), so one file drives both the check and the picture — they cannot disagree.

Also in the gate, for Natter* modules only: `.treatAllWarnings(as: .error)` in their `swiftSettings` (available at tools-version 6.2, no unsafe flags). A warning-free Swift 6 module is the highest-signal "lint" available and it is binary, so it belongs in the gate. Legacy targets keep warnings as warnings.

### 3.2 Lint stance (feasibility checked on this machine: none of the three tools is installed)

| Tool | Feasibility | Recommendation |
|---|---|---|
| **lizard** (`pip install lizard`; supports Swift; function-level NLOC + CCN in ~1 s for this tree) | Easy, no build needed, runs on any tree | **Adopt — review stage, report-only.** It is exactly the per-function delta instrument the vault asks for |
| **SwiftLint** (brew; preinstalled on GitHub macOS images) | Easy, but every rule is an opinion and the vault's own warning is that a style gate burns an agent run on a lint error | **Defer.** Revisit after the refactor with a ≤10-rule allowlist, review-stage only. The compiler-as-linter above covers the correctness end |
| **periphery** (dead code; needs a full indexed build, several minutes; SwiftUI/`@main` false positives) | Workable but slow | **Weekly scheduled CI job, report-only**, writes `docs/metrics/dead-code.md`; surfaces in the periodic audit, not per PR |

Minimal set, therefore: compiler warnings-as-errors (gate), `lizard` deltas (review), periphery (weekly). SwiftLint not in v1.

### 3.3 The ratchet: deltas per PR, not thresholds

`$REPO/scripts/quality-delta.sh <base-ref> <head-ref>` (run by the dev loop's review stage and by CI on PRs):

1. `git worktree add` base and head (the loop already works in worktrees), run `lizard -l swift --csv` on `Sources/` of each.
2. For files touched by the diff, emit `quality-delta.md`:

```
| function | file | NLOC before→after | CCN before→after | verdict |
| Conversation.handle(_:) | NatterConversation/Conversation.swift | 212→238 | 31→34 | WORSE |
| PermissionAsk.riskSuffix | NatterAgent/PermissionAsk.swift | 51→44 | 12→9 | better |
| (new) AudioLease.steal | NatterServer/AudioLease.swift | 18 | 4 | new |
File lengths: ChatEngine.swift 2829→2790 (better). Diff: +412/−97 lines against an issue titled "Add audio lease" (no size expectation stated).
Unit tests touched: 3 files (+2 tests). Files with code changes but no test changes: NatterServer/AudioLease.swift.
`.note(...)` trace events in Sources/Natter*: 14→12 (better).
Swift 5 targets remaining: 4→4.
```

3. "WORSE" rows and "code changed, no test changed" rows are facts, not failures. The script exits 0 always. The only mechanical consequence: if any row is WORSE and the PR body has no `## Quality deltas` section, the review stage is told so and the reviewer's default verdict for that aspect is `QUESTION` ("the PR makes X worse and does not say why") — per the vault's "leave it better, or say plainly why you made it worse".
4. On merge to `main`, CI appends one JSON line per function over the whole tree to `docs/metrics/quality.jsonl` (committed by the CI bot on a `metrics` branch or as a workflow artifact — recommend artifact + a small committed monthly roll-up to keep the repo clean). This is the trend the vault's "quality ratchet" view reads.

*As implemented, 2026-09-22:* `scripts/quality-delta.sh`, with its logic in `scripts/lib/quality_delta.py`.
- **Measurement:** lizard reads both trees straight from git, with no worktrees. It measures Swift under `Sources/` and Python under `scripts/`. `Tests/` is not measured, because a test growing longer is how coverage grows; security tests have their own check.
- **Verdicts:** a row is WORSE if either NLOC or CCN grew, even if the other shrank. A trade is still something to state.
- **Additions to the report above:** a per-file count of lines lizard attributes to no function (natter#162: its Swift reader cannot see computed properties or SwiftUI bodies), and a `.security`-test count among the ratchet numbers. The `.note(...)` count became a count of prose log call sites, because `.note` never existed; `.raw` is the migration case (natter#163).
- **Where it runs:** CI's `quality` workflow (`.github/workflows/quality.yml`, Linux, lizard pinned at 1.24.0) posts the report as one PR comment and fails the PR through `scripts/check-pr-body.py` when a WORSE row has no stated reason. The dev loop's review stage never wired it in and is being retired (natter#159). The trend file in step 4 is not built.

How the review stage surfaces it: `scripts/dev-loop.sh` review stage runs `quality-delta.sh origin/main HEAD` into `$RUN_DIR/quality-delta.md` and the review prompt gains a `{{QUALITY_DELTA}}` block with the instruction: "These numbers are facts, measured by a script. For every WORSE row, either quote the PR body's stated reason or ask for one. Do not comment on rows marked better unless the improvement looks cosmetic." `dev-loop-prompt.md` gains the standing ratchet norm and the `## Quality deltas` PR-body section requirement. The review also receives the `TraceInvariants`/test summary so "what you verified" is partly pre-filled with facts.

---

## 4. Documentation architecture

### 4.1 The shape

```
$REPO/
  CONVENTIONS.md                 harness-neutral rules (the thing CLAUDE.md points at)
  CLAUDE.md                      3 lines: "Read CONVENTIONS.md. Then the README of the module you are touching. Then docs/invariants/INDEX.md if you touch anything it names."
  README.md                      quick start + map of where things are (≤150 lines)
  architecture/modules.json      the allowed DAG (input to the check and the generated graph)
  docs/
    adr/0001-client-server-split.md …        decisions with reasoning, dated, status
    invariants/INV-H4-apply-order.md …       invariant cards (see below), INDEX.md generated
    generated/modules.mmd, coverage-map.md, constants.md   never hand-edited; CI diff-checks them
    metrics/quality.jsonl, layout-loop.jsonl
    traces/legacy/*.log  + converted *.jsonl
    archive/2026-08-actor-refactor-spec.md … frozen, header says "historical; superseded by …"
    DEV-LOOP.md, BUNDLING.md                 operational, kept live
  Sources/NatterX/README.md                  per-module, with a verification stamp
```

### 4.2 ADRs and invariant cards — two different things

- **ADR** = a decision with alternatives and reasoning. Format: `docs/adr/NNNN-slug.md`, frontmatter `status: accepted|superseded-by: NNNN`, `date`, `deciders`, body: Context / Decision / Alternatives rejected / Consequences. Reasoning does not rot, so ADRs carry no "verified against source" stamp. Seed set: client/server split and audio-on-client (vault 2026-08-31), in-process transport first, the ratchet-not-threshold, the three-sources rule, "the script opens the PR, never the agent", swift-testing over XCTest (this document's §1.1), per-session traces.
- **Invariant card** = a property that must hold, with its incident, where it is enforced, and the test that proves it. Format:

```markdown
---
id: INV-H4
title: EngineViewModel.apply assigns status → transcript → partialText, in that order
status: enforced
incident: CLI output corruption when a coalesced snapshot carried assistant growth and a fresh partial (actor refactor, 2026-08-26; actor-refactor-spec §1.7)
enforced_in: NatterClient/Projection.swift#apply(_:via:)
verified_by: NatterClientTests/ProjectionOrderTests/coalescedSnapshotAppliesInOrder
last_verified: 2026-09-12 by test run (CI)
---
## Why
(the prose currently at UIBridge.swift:276–286, moved here verbatim with its date)
```

Seeding: each row of the hazard ledger (L1–L4, G1–G8, H1–H9, R1–R7) becomes one card; rows with no sensible test (e.g. L2 "do not hop Earcons to main") get `status: asserted, verified_by: none — see ADR` so the gap is visible rather than implied. The incident comments in code (`#46` in `PermissionAsk`, the App Nap clamp, TCC EPERM, the gated-tail dedup, the 4-char barge-in gate, the layout loop) become cards `INV-S46-anchor-unconditional`, `INV-S46-clause-undisarmable`, `INV-S81-no-decision-without-input`, `INV-ECHO-own-announcement`, etc. Code comments shrink to `// INV-H4: see docs/invariants/INV-H4-apply-order.md` plus one sentence — the reasoning moves to a dated, versioned place where the periodic audit can read it as intent, which is exactly the vault's three-sources separation.

`$REPO/scripts/check-invariant-refs.sh` (gate, binary): every `INV-*` id in `Sources/` has a card; every card's `enforced_in` symbol exists (grep for the function name in the named file); every `verified_by` test name exists under `Tests/`; no card with `status: enforced` has `verified_by: none`. Cheap, and it turns "the comment says H4" into something that fails when the test is deleted.

### 4.3 Per-module README with a verification stamp

Every `Sources/NatterX/README.md` starts:

```
> Verified against source: 2026-09-12, commit abc1234, by <person or "dev-loop PR #N">.
```

Sections: purpose (one paragraph), public surface (list of types), what it must never depend on (repeats the DAG row), events it emits (kinds), tests that cover it (names), open hazards. `scripts/check-doc-drift.sh` (review stage, report-only) lists modules whose sources changed since the README's stated commit; the reviewer asks "README stamped at X, module changed in this PR — still accurate? If yes, restamp; if no, fix". Under the PR-corrects-the-note convention in `CONVENTIONS.md`, restamping is part of the PR, not a follow-up.

### 4.4 Doc-drift checks that are mechanical

- **Constants are generated, never typed.** `ChatConfig` defaults, `ThinkingCueTiming.production`, `ApprovalTiming.production`, `EchoTiming` (the `6` at ChatEngine.swift:2704 becomes `EchoTiming.announcementWindow`), `speechMuteTailSeconds`, the `>= 4` / `>= 12` barge-in gates — all become named constants with doc comments, and `natter-docgen constants` (a tiny executable or a `swift test` that writes the file) emits `docs/generated/constants.md`. CI fails if regenerating produces a diff. A doc that wants to mention a value links to the generated table by symbol name; `check-doc-drift.sh` flags any `\b\d+(\.\d+)?\s?s\b` literal in `docs/**/*.md` outside `generated/` and `archive/` as "a numeric behaviour claim — reference the symbol instead".
- **Config defaults fixture.** `Tests/Fixtures/config-defaults.json` is asserted equal to `ChatConfig()` by `ConfigDefaultsTests`; the protocol README embeds that fixture between `<!-- fixture:config-defaults.json -->` markers and the drift script diffs the embedded block against the file. This is the direct replacement for the `pauseSeconds: Double = 0.8` table in `ChatEngineAPI.md:14–24`, which today is a copy nothing checks.
- **Protocol message table** in `Sources/NatterProtocol/README.md` is generated from `ProtocolSamples.all` (case name, one-line doc comment, golden fixture link).

### 4.5 Disposition of existing docs

| Doc | Disposition |
|---|---|
| `docs/ChatEngineAPI.md` (347) | **Converted then archived.** §"Behavioral rules" 1–… → invariant cards; config table → generated; target layout → `architecture/modules.json`. Archive the file with a header naming its successors |
| `docs/actor-refactor-spec.md` (1870) | **Converted then archived.** Part C hazard ledger → cards (the seed set); Parts A/B/D/E/F are a completed plan → `docs/archive/` |
| `docs/ACTOR-REFACTOR-PLAN.md` (148) | **Archived** (completed plan; its "Traps" section → cards) |
| `docs/DEBUGGING-HANDOFF.md` (1101) | **Mined then archived.** Rounds 5 (App Nap), 13–14 (rescue path), 16 (TCC EPERM, 4-char gate) → cards/ADRs; "Test recipes (headless)" → `probe-*.sh` headers; the rest is investigation diary and belongs in the archive, where the periodic audit can still read it |
| `docs/PROJECT_LOG.md` (332) | **Split.** "Security model" and "Battle scars" → cards; "Plan forward" → GitHub issues / vault (the vault is the intent store); "Session log" → archive. Retire the file |
| `docs/DEV-LOOP.md` (449) | **Kept, live.** Operational. Add verification stamps to its behaviour claims; its "Not here yet" section is an ADR candidate list |
| `docs/BUNDLING.md` (192) | **Kept, live**, moves next to the app target as `Sources/NatterApp/BUNDLING.md` |
| `README.md` (380) | **Trimmed** to quick start + map; the probe usage sections move to the probes' own headers |
| `docs/traces/*.log` | **Kept** under `docs/traces/legacy/` with converted `.jsonl` siblings and the unparsed report |
| `scripts/dev-loop-prompt.md`, `dev-loop-review-prompt.md` | **Kept**, edited: rules that are conventions move to `CONVENTIONS.md` and the prompts reference it; add the ratchet norm and the `{{QUALITY_DELTA}}` / security-checklist blocks |

`CONVENTIONS.md` content (harness-neutral, no tool syntax): record decisions with reasoning; separate reasoning from dated behaviour claims; a PR that invalidates a note corrects the note (and restamps the README); the ratchet; scope discipline; no plugin macros; never `make-app.sh` on a dogfooding machine; trace discipline (typed events only, `.note` is debt); invariant-card rules; test naming (`<Unit><Property>Tests`, display names are sentences); security-path PRs carry the §7 checklist answers in the body. `CLAUDE.md` becomes the pointer the vault decided on.

---

## 5. Generated architecture views (kept small: two views)

`$REPO/scripts/gen-views.sh` → writes `docs/generated/`, run by CI with `--check` (regenerate into a temp dir, `diff -r`, fail if stale) and by the dev loop before committing.

1. **Module graph** — `swift package dump-package | python3 scripts/gen-module-graph.py architecture/modules.json` → `modules.mmd` (Mermaid; `mmdc` is installed for a PNG if wanted). Nodes coloured by language mode (v5 grey, v6 green), test targets dashed, edges from the real dump; any edge not in `modules.json` drawn red (there should be none if the check passed — the picture and the check read the same file). Because the graph is derived from `dump-package`, a 2,800-line module cannot hide, and a new dependency shows up as a new arrow in the PR's generated-file diff.

2. **What the probes exercise** — `python3 scripts/gen-coverage-map.py`:
   - columns: every `Kind` name from `natter-trace kinds`; rows: test targets and `scripts/probe-*.sh`;
   - a cell is filled when the test source mentions the kind (`.permAsk`, `events(of: .permAsk)`, `kind == "perm.ask"`) or the probe script greps for its legacy line (mapping table from `LegacyFormatter`);
   - output `coverage-map.md` (table) and a Mermaid grouping by module. Kinds with an empty column are the gaps — printed at the bottom as "emitted but never asserted". This is the honest substitute for a coverage percentage the vault asked for: it cannot be gamed by assertion-free tests (a test that never names an event kind fills no cell), and it is derived.

Not in scope now (listed so they are consciously deferred): trust-boundary view, dev-loop state machine, ratchet trend chart.

---

## 6. CI (GitHub Actions)

**Runner reality check first.** `Package.swift` declares `platforms: [.macOS(.v26)]` and tools 6.2, so the runner needs Xcode 26. Verify before relying on it whether GitHub's hosted `macos-15`/`macos-26` image carries Xcode 26 at the time of setup; if not, the natural answer is already in the vault — **a self-hosted runner on the Mac Mini** (label `natter-mini`), which the vault designates as the build machine and which has no mic or speakers, so it is by construction the environment the "can run headless" set is designed for. Design the workflow so `runs-on` is a single variable.

`.github/workflows/ci.yml`, jobs:

| Job | Runs | Notes |
|---|---|---|
| `architecture` | `scripts/check-architecture.py`, `scripts/check-invariant-refs.sh`, `scripts/gen-views.sh --check`, `scripts/check-doc-drift.sh --strict-generated` | ~5 s, no build; fails fast |
| `build` | `swift build` (Natter* with warnings-as-errors) | cache `.build` keyed on `Package.resolved`+toolchain |
| `test` | `swift test --parallel --skip-tag needsAudio --skip-tag needsWindowServer --skip-tag needsClaudeAuth --skip-tag needsFoundationModels` with `NATTER_CI=1 NATTER_TEST_TRACE_DIR=$RUNNER_TEMP/traces` | the narration template sweep is inside this (it is just a parameterised test now) |
| `quality-delta` (PR only) | `scripts/quality-delta.sh origin/${{ base }} HEAD` → PR comment (one comment, updated in place) | report-only |
| `metrics` (push to main) | lizard over the tree → artifact `quality.jsonl` | feeds the trend |
| `dead-code` (schedule: weekly) | periphery → artifact + updates one standing issue | report-only |

Skips are traits on the tests, decided at runtime by `NatterTestSupport.Capabilities`:

```swift
enum Capabilities {
    static let ci = env["NATTER_CI"] == "1"
    static var audioInput: Bool     { !ci && AVCaptureDevice.default(for: .audio) != nil }
    static var windowServer: Bool   { !ci && CGSessionCopyCurrentDictionary() != nil }
    static var claudeAuth: Bool     { !ci && ClaudeCLIHarness.resolveExecutable() != nil && env["NATTER_PROBE_CLAUDE"] == "1" }
    static var foundationModels: Bool { !ci && SystemLanguageModel.default.availability == .available }
}
// usage: @Test(.enabled(if: Capabilities.foundationModels), .tags(.needsFoundationModels))
```

Tags and `enabled(if:)` are both applied: the tag lets CI skip without evaluating (cheap, explicit), the condition protects a developer who runs `swift test` locally with the GUI app holding the mic. Skipped tests are reported as skipped with the reason, never silently passing.

What cannot run in CI and how it is marked: microphone (`needsAudio`), window server / `LayoutLoopProbe` (`needsWindowServer`), live `claude` (`needsClaudeAuth`; the `probe-*.sh` scripts are hand-run or run by the dev loop on the Air only), FoundationModels narrator (`needsFoundationModels`). The remaining probes print a `SKIPPED: <capability>` line and exit 0 when their capability is missing, so the dev loop can call them unconditionally.

Artifacts: on any job failure, upload `$RUNNER_TEMP/traces/**/*.jsonl` (written by the full-loop tests' `JSONLFileSink`), the `swift test` xunit output, and `quality-delta.md`. Retention 14 days. A failing test's trace is then inspectable with `natter-trace timeline` locally — the "reproduce from the flight recorder" workflow `DEBUGGING-HANDOFF.md` describes, without the shared-file problem.

---

## 7. Security review checklist for PRs touching the approval path

Trigger: the diff touches any of `NatterAgent/PermissionAsk*.swift`, `NatterAgent/Narration*.swift`, `NatterAgent/Restrictions.swift`, `NatterConversation/Approvals*.swift`, `NatterServer/AudioLease.swift`, `NatterProtocol/Decision*.swift`, or any test tagged `.security`. The review stage detects this by path and inserts the checklist into the reviewer prompt; the reviewer must answer every question with a yes/no and the evidence (a test name or a line), and an unanswered question forces `QUESTION`.

Principle under test: *nothing the phrase's author (the gated agent) controls may switch off anything deterministic; and no decision exists without a human input that names who gave it and how.*

1. **Does any deterministic part of the announcement — lead-in verb, anchor (program + operand / basename / host), risk clauses — now depend on text the agent wrote (the command, the phrase, a tool argument, a subagent prompt)?** Evidence: `RiskClauseTests` and the anchor test still pass and were not edited to pass.
2. **Did a dedup, "already said", or brevity rule gain a key that the phrase can influence?** (#46 was exactly this: `covered` matched against the phrase.) Point to the `deterministic:` flag or its successor.
3. **Can the change cause `spokenAnnouncement` to omit the anchor when a phrase is present?** Name the test that asserts unconditional anchoring.
4. **Is there any new code path that produces a `perm.decide` / `respond(permission:)` that is not a `DecisionInput` carrying a `ClientID` and a `DecisionVia`?** Timers, defaults, "auto-approve if…", error handlers, reconnection replay. (#81.)
5. **On a timeout, disconnect, or shutdown, is every parked ask refused — never approved, never left dangling?** Evidence: the deny-all test and the `TraceInvariants.everyAskResolvedOnce` check. *(The check exists since 2026-09-26, natter#182; see `docs/SECURITY-REVIEW-CHECKLIST.md`.)*
6. **Can a transcript from a client that does not hold the audio lease reach `PermissionVoiceAnswer.parse`?** Name the guard and the test.
7. **Can any fragment of our own announcement be parsed as an answer?** Did the echo window, normalisation, or the affirmative word list change? (`"allow it"` is the canary.)
8. **Did `PermissionVoiceAnswer`'s word lists or the 4-word limit change?** If words were added, can any of them appear in a narrated announcement or in ordinary conversation at turn end ("okay", "stop")?
9. **Does the change widen `restrictionArguments` for any capability, or move the mapping anywhere the agent's output can reach?** Show the per-capability test still asserts `--permission-prompt-tool stdio` and the deny rules.
10. **Is `allowAlways` persisted through the rule store on every `via`, and does the persisted rule key on the exact tool name only (never on an argument the agent chose)?**
11. **Could the change make an approval decision apply to a different ask than the one announced?** (Ordering of `pendingApprovals`, idempotency on `requestID`, cancel racing decide.) Evidence: the idempotency and unknown-id tests.
12. **Did any test tagged `.security` get deleted, weakened (`#expect` → comment), reparameterised with a smaller corpus, or marked `.disabled`?** List them; each needs a stated reason in the PR body.
13. **Is there a new behaviour claim in a comment or doc here without a date and a test or invariant card behind it?** (The three-sources rule: comments are the weakest source.)

The reviewer's comment ends with the table of 13 answers. "Could not verify" is acceptable as an answer; "not applicable" must say why.

---

## 8. Sequencing (how this lands without pausing the refactor)

Phase 0 — before the first extraction PR (one or two PRs, no production behaviour change):
1. Add `Tests/` with `NatterTestSupport` stubs and the **characterization tests** over today's `SpeechChatCore` pure functions (§1.4), including the narration fixture. Gate becomes `swift build && swift test --filter Characterization && scripts/check-architecture.py` (the check initially encodes today's 4-target graph and the full `legacyV5` list).
2. `CONVENTIONS.md`, `CLAUDE.md` pointer, `architecture/modules.json`, `docs/adr/0001…` recording the decisions above (dated 2026-09-12).
3. Write the **failing** security tests that encode known bugs (always-allow-by-voice persistence) so they are red on purpose and listed as such.

Phase 1 — tracing:
4. `NatterTrace` with `NatterEvent`, `JSONLFileSink`, `LegacyProseSink`, `InMemorySink`, `natter-trace`. Convert `ChatEngine.log(...)` sites mechanically (table in §2.1); the engine writes both prose (to the old path, for the probes) and JSONL (per session). Commit the converted legacy traces and the round-trip test. The verify scripts keep passing unchanged.

Phase 2 — with each module extraction PR (the refactor's own order: leaves first):
5. `NatterCues` + `ThinkingCueScheduler` + `ManualClock` → `ThinkingCueLadderTests`; delete `verify-thinking.sh` and the scale seam in the same PR, naming the moved cases in the PR body.
6. `NatterAgent` with `AgentHarness` and `ScriptedAgentHarness`; `RiskClauseTests` etc. move from characterization to their module.
7. `NatterPersistence` with in-memory stores; the red persistence test turns green.
8. `NatterConversation` with `DecisionInput`/`DecisionVia`; approval-flow tests subsume `verify-permission.sh` y/a/n; the Python driver is retired when `--headless --script` lands.
9. `NatterProtocol` + `InProcessTransport` + `NatterReplayTests`; golden fixtures committed.
10. Hazard ledger → invariant cards, one module at a time as the enforcing code moves; `check-invariant-refs.sh` joins the gate when the first card exists.

Phase 3 — CI and views: workflow file, `gen-views.sh --check`, `quality-delta.sh` wired into the review stage, doc archive moves.

Throughout, the `.note(...)` count and the `legacyV5` list are ratchet metrics: each PR's quality delta shows them, and they only go down.

### Critical Files for Implementation

- `/Users/hevi/Projects/claude_code/natter_refactor/natter/Package.swift` — adds test targets, `NatterTestSupport`, `NatterTrace`, `natter-trace`; `.swiftLanguageMode(.v6)` and `.treatAllWarnings(as: .error)` per new module; the thing `check-architecture.py` reads via `dump-package`.
- `/Users/hevi/Projects/claude_code/natter_refactor/natter/Sources/SpeechChatCore/ChatEngine.swift` — the 72 `log(` sites (lines 696–790 and the call sites) become typed `NatterEvent`s; the approval interception order at 1593–1687 and `resolve` at 2727 are what `DecisionInput`/`DecisionVia` replace; all timing constants at 237–388 become `ThinkingCueTiming`/`ApprovalTiming`.
- `/Users/hevi/Projects/claude_code/natter_refactor/natter/Sources/SpeechChatCore/ToolPermission.swift` — `spokenAnnouncement`, `riskSuffix`, `spokenAnchor`, `PermissionVoiceAnswer.parse`: the first characterization and security tests target these unchanged.
- `/Users/hevi/Projects/claude_code/natter_refactor/natter/Sources/SpeechChatCore/ClaudeStream.swift` — `parse(line:into:)` (262) and `restrictionArguments` (193) are the seams for `ScriptedAgentHarness` and the capability tests; `init` is what the `AgentHarness` protocol wraps.
- `/Users/hevi/Projects/claude_code/natter_refactor/natter/scripts/dev-loop.sh` — gate (1336–1399) gains `check-architecture.py`, `swift test`, `check-invariant-refs.sh`; review stage (919–1221) gains `quality-delta.sh`, the path-triggered security checklist, and the `{{QUALITY_DELTA}}` prompt block.
- `/Users/hevi/Projects/claude_code/natter_refactor/natter/docs/actor-refactor-spec.md` — Part C (lines 1600–1640) is the seed for `docs/invariants/`; the rest is archived.

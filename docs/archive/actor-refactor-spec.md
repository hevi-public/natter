# ChatEngine actor refactor — complete implementation spec

> **Archived 2026-09-13 (PR 8.4): historical, superseded, not maintained
> further.** This was a completed plan by the time the client/server
> re-architecture began (ADR 0001 references it as the prior state), and its
> Part C hazard ledger (L1–L4, G1–G8, H1–H9, R1–R7, plus six `N*` rows) is
> the seed set `docs/invariants/` cards are written from. `docs/invariants/INDEX.md`
> tracks which rows are carded and which remain "to be carded" — do not read
> "carded" as "true today only where a card exists"; the properties are all
> still enforced, only some have not yet had a test named and a card written.
> Parts A/B/D/E/F are the completed migration plan itself and are historical
> narrative, kept for the reasoning.
>
> Successors: `docs/invariants/` (the hazard ledger), `docs/adr/` (the
> decisions this spec's Part D and the vault discussions around it made —
> ADR 0001–0012), and `docs/design/2026-09-12-rearchitecture-plan.md` (the
> plan that superseded this one's remaining scope).

Authoritative inputs: `docs/ACTOR-REFACTOR-PLAN.md`, the four recon reports in this scratchpad
(`recon-callsites.md`, `recon-isolation.md`, `recon-reentrancy.md`, `recon-observation.md`), and the
source at commit `e42dfc4` (branch `actor-refactor`). Where recon and source disagreed, source was
re-verified; every claim relied on below was checked against the files.

All file paths are relative to `/Users/hevi/Projects/claude_code/speech_test`.

## 0. Ground rules (violating any of these is a spec violation)

- **Never touch** endpointing, calibration, dedup, backchannel, continuation, or gated-flush logic
  (`ChatEngine.swift` lines ~938–1364 event handling, ~1432–1604 helpers). Transcript mutations are
  re-routed through `TranscriptLog` (mechanical, see §A.3); the decision logic around them does not
  change by one character.
- `handle(_:)` and `stopInternal()` must contain **zero `await`** after the refactor (they contain
  zero today). Snapshot publication is a synchronous `yield`, never a hop to the MainActor. (G2/G3)
- The snapshot stream is created in `init` and is **never** finished by `stopInternal()`; the
  snapshot pump task is **never** placed in the engine's `tasks` array. (H2)
- `swift build` is the truth; ignore SourceKit diagnostics after cross-target edits.
- Regression metric: after step 4, `tick consumer lag` and `EVENT LOOP STALL` lines must not
  appear in `~/Library/Application Support/SpeechChat/engine-debug.log` for new sessions.

Deliberate deviations from the plan text (evidence-driven; do not "fix" them back):
1. `restorePendingSpeech(_:)` does **NOT** become an Event (plan said it would). An Event yielded
   before `start()` hits a nil continuation and silently destroys the user's reclaimed words —
   AppModel's actual call pattern is post-init/pre-start. It becomes an **init parameter**
   (`restoredPendingSpeech:`) and the public method is deleted. (recon-reentrancy G4,
   recon-observation H6, verified: `eventBuilder` is nil until `startPipeline`, ChatEngine.swift:190/588.)
2. `pendingSpeechText` does **NOT** become the swap-correctness source via the VM mirror (plan said
   "AppModel reads viewModel.pendingSpeechText"). The mirror is stale by design under coalescing.
   `stop()` **returns `EngineFinalState`** computed atomically on the actor; swaps consume that.
   The VM mirror still exists, display/debug only. (recon-reentrancy G3, recon-observation H5.)
3. `noteExternal(_:)` becomes a `nonisolated` yield of a new `.appNote(String)` event; the handler
   logs it. Lines arriving while the engine is not running are dropped, ALMOST like today's
   nil-`debugLogHandle` no-op — with two accepted diagnostic-only deltas: (a) lines arriving during
   the STARTING window are now dropped too (today `debugLogHandle` opens at the top of `start()`,
   before the pipeline awaits, so they were logged; the new path needs `eventBox` set near the end
   of pipeline setup), and (b) lines are stamped at handling time, not call time. Both affect only
   waker forensics, and the waker is deleted in step 5. Do not let D2/D4 log-slice diffs treat
   missing/shifted `app waker:` lines as a regression.

---

# A. TARGET STATE

## A.1 New file: `Sources/SpeechChatCore/UIBridge.swift` (complete, verbatim)

```swift
import Combine
import Foundation

// MARK: - UISnapshot

/// One immutable frame of everything outside the engine observes. Produced on
/// the engine actor at the end of each handled event, but ONLY when something
/// UI-visible actually changed (dirty-flag gated), and pushed through an
/// AsyncStream with `.bufferingNewest(1)`.
///
/// Latest-wins coalescing drops intermediate frames. That is safe because every
/// consumer is level-triggered — the terminal renderer diffs against its own
/// per-turn watermark rather than against the previous frame, assistant text is
/// append-only per id, `isComplete` is monotone per id, and a turn id removed
/// by `continueUtterance` is never re-added. See scratchpad/recon-observation.md §1.
///
/// Deliberately NOT Equatable: a synthesized `==` would compare `transcript`,
/// which is the O(total transcript text) cost the revisions exist to avoid.
/// Compare `transcriptRevision` instead.
public struct UISnapshot: Sendable {
    /// Engine lifecycle state. The CLI's quit trigger is edge-triggered on
    /// `.failed` — it survives coalescing only because `.failed` is terminal
    /// (failAndStop runs stopInternal first; nothing can write status after).
    public let status: ChatStatus

    public let transcript: [ChatTurn]
    /// O(1) change token: bumped by every transcript mutation. The view model
    /// compares this, never the array.
    public let transcriptRevision: UInt64
    /// Bumped only when turns are added or removed, not when text grows.
    /// Currently informational (ChatView keeps its own id-array compare);
    /// kept in the snapshot for a step-5 optimization.
    public let structureRevision: UInt64

    /// Recognized speech preview: finalized segments plus the volatile tail,
    /// refreshed only while no turn is in flight.
    public let partialText: String

    /// Mirror of the mic gate for the talk button. The gate itself is
    /// `micGate` (an NSLock'd flag read on the audio thread) — this value can
    /// lag without any effect on whether the mic is actually live.
    public let micOpen: Bool

    public let claudeSessionID: String?

    /// Recognized-but-unsent speech, nil when empty. Carried explicitly
    /// because it is NOT recoverable from `partialText` (during a turn the
    /// engine accumulates finals/volatile without refreshing partialText).
    /// DISPLAY/DEBUG mirror only — engine swaps must use the EngineFinalState
    /// returned by `stop()`, never this field.
    public let pendingSpeechText: String?

    public init(
        status: ChatStatus, transcript: [ChatTurn],
        transcriptRevision: UInt64, structureRevision: UInt64,
        partialText: String, micOpen: Bool,
        claudeSessionID: String?, pendingSpeechText: String?
    ) {
        self.status = status
        self.transcript = transcript
        self.transcriptRevision = transcriptRevision
        self.structureRevision = structureRevision
        self.partialText = partialText
        self.micOpen = micOpen
        self.claudeSessionID = claudeSessionID
        self.pendingSpeechText = pendingSpeechText
    }
}

// MARK: - EngineFinalState

/// Authoritative last state of an engine, returned by `stop()`, computed on
/// the actor BEFORE teardown clears anything. Engine swaps and terminal saves
/// MUST consume this rather than the view-model mirror (which is one MainActor
/// drain behind by design).
public struct EngineFinalState: Sendable {
    /// The status at the moment stop() was called (pre-teardown) — the
    /// authoritative "was it running" input for restart decisions.
    public let status: ChatStatus
    public let transcript: [ChatTurn]
    public let claudeSessionID: String?
    public let pendingSpeechText: String?
}

// MARK: - TranscriptLog

/// Transcript plus O(1) change tokens. Every mutation goes through these
/// methods; `turns` is private(set) so nothing else CAN change the content,
/// and the revisions therefore cannot silently fall behind it.
/// `revision` bumps on any change; `structureRevision` bumps only when turns
/// are added or removed.
///
/// NOTE deliberately NO `didSet` on `turns` and no property observer anywhere
/// here: an observer on the array would force a full COW copy on every
/// in-place `turns[i].text += delta` (~100x/s during a reply). (H7)
struct TranscriptLog {
    private(set) var turns: [ChatTurn]
    private(set) var revision: UInt64 = 0
    private(set) var structureRevision: UInt64 = 0

    init(restored: [ChatTurn]) { turns = restored }   // seed: revisions stay 0

    mutating func append(_ turn: ChatTurn) {
        turns.append(turn)
        revision &+= 1
        structureRevision &+= 1
    }

    mutating func remove(id: UUID) {
        let before = turns.count
        turns.removeAll { $0.id == id }
        guard turns.count != before else { return }   // no false bump
        revision &+= 1
        structureRevision &+= 1
    }

    mutating func appendText(_ text: String, to id: UUID) {
        guard !text.isEmpty, let i = turns.firstIndex(where: { $0.id == id }) else { return }
        turns[i].text += text
        revision &+= 1
    }

    /// Idempotent: a second markComplete on the same turn must not bump the
    /// revision (stopInternal and bargeIn both call it possibly after
    /// claudeTurnDone already did) — a false bump would make the VM reassign
    /// an equal transcript and re-fire AppModel's store sink.
    mutating func markComplete(id: UUID) {
        guard let i = turns.firstIndex(where: { $0.id == id }), !turns[i].isComplete else { return }
        turns[i].isComplete = true
        revision &+= 1
    }
}

// MARK: - EngineViewModel

/// The ONLY thing SwiftUI and the CLI observe. Fed exclusively by the engine's
/// snapshot stream; seeded synchronously at construction so Combine's
/// replay-to-new-subscriber semantics (which AppModel's `isRestoring` guard
/// and the CLI's `dropFirst()` depend on) keep working unchanged.
@MainActor
public final class EngineViewModel: ObservableObject {
    @Published public private(set) var status: ChatStatus
    @Published public private(set) var transcript: [ChatTurn]
    @Published public private(set) var partialText: String
    @Published public private(set) var micOpen: Bool
    @Published public private(set) var claudeSessionID: String?

    /// Deliberately NOT @Published: nothing renders it, and publishing it
    /// would fire objectWillChange on every volatile STT update — SwiftUI
    /// invalidations that do not exist today. Display/debug mirror only;
    /// swap correctness uses EngineFinalState from stop().
    public private(set) var pendingSpeechText: String?

    public private(set) var transcriptRevision: UInt64
    public private(set) var structureRevision: UInt64

    private var pumpTask: Task<Void, Never>?

    public init(seed: UISnapshot) {
        status = seed.status
        transcript = seed.transcript
        transcriptRevision = seed.transcriptRevision
        structureRevision = seed.structureRevision
        partialText = seed.partialText
        micOpen = seed.micOpen
        claudeSessionID = seed.claudeSessionID
        pendingSpeechText = seed.pendingSpeechText
    }

    /// Called once by ChatEngine.make(). Starts the MainActor pump. The pump
    /// holds the STREAM, not the engine and not the VM (weak). Two
    /// independent shutdown paths, BOTH required:
    /// (1) the engine's `deinit` calls `snapshotOut.finish()` — the runtime
    ///     does NOT end an AsyncStream just because its continuation is
    ///     released (empirically verified on this toolchain; a parked
    ///     consumer waits forever without the explicit finish) — ending the
    ///     `for await` loop;
    /// (2) this VM's own deinit cancels the pump task (cancellation DOES
    ///     unpark a suspended AsyncStream `for await` — verified).
    /// Never remove either believing the other suffices.
    func attach(to snapshots: AsyncStream<UISnapshot>) {
        guard pumpTask == nil else { return }
        pumpTask = Task { @MainActor [weak self] in
            for await snapshot in snapshots {
                guard let self else { return }
                self.apply(snapshot)
            }
        }
    }

    deinit { pumpTask?.cancel() }

    /// ORDER IS LOAD-BEARING — DO NOT REORDER OR ALPHABETIZE. (H4)
    /// `transcript` must be assigned strictly BEFORE `partialText`: the CLI
    /// renderer appends to the current terminal line for transcript growth
    /// and then blows the whole line away with \r ESC[2K for a partial. A
    /// coalesced snapshot can carry both (assistant growth + a fresh partial),
    /// and the other order interleaves them and corrupts the output.
    /// `status` goes first so the CLI's quit sink runs before the renderer
    /// touches the terminal on a terminal `.failed` frame.
    /// Every @Published assignment is guarded — @Published fires
    /// objectWillChange on EVERY assignment, equal or not, and the sinks
    /// hanging off these publishers must fire no more often than today.
    func apply(_ s: UISnapshot) {
        if status != s.status { status = s.status }
        if transcriptRevision != s.transcriptRevision {   // O(1), never compares the array
            transcriptRevision = s.transcriptRevision
            structureRevision = s.structureRevision
            transcript = s.transcript
        }
        if partialText != s.partialText { partialText = s.partialText }
        if micOpen != s.micOpen { micOpen = s.micOpen }
        if claudeSessionID != s.claudeSessionID { claudeSessionID = s.claudeSessionID }
        pendingSpeechText = s.pendingSpeechText           // plain var, no publish
    }
}
```

## A.2 Addition to `Sources/SpeechChatCore/Support.swift` (verbatim, after `GateFlag`)

```swift
/// Thread-safe box for a value shared between the engine actor and its
/// nonisolated control surface — the Event-stream continuation lives here so
/// sendNow()/micPress()/… can stay synchronous and callable from anywhere.
/// Same pattern as Epoch/GateFlag. (G1)
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func set(_ newValue: Value) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}
```

## A.3 `ChatEngine` — exact public surface after step 2

```swift
public actor ChatEngine {

    // Streams / construction -------------------------------------------------

    /// The UI snapshot stream: .bufferingNewest(1), created in init, finished
    /// only by the engine's explicit deinit finish. Consumed by exactly one
    /// EngineViewModel pump.
    public nonisolated let snapshots: AsyncStream<UISnapshot>

    /// `restoredTranscript` pre-populates the transcript for display (forced
    /// isComplete=true); `restoredPendingSpeech` restores unsent speech
    /// carried across an engine swap (replaces the deleted
    /// restorePendingSpeech(_:) method). Synchronous, non-throwing.
    public init(config: ChatConfig,
                restoredTranscript: [ChatTurn] = [],
                restoredPendingSpeech: String? = nil)

    /// Builds a correctly seeded (engine, viewModel) pair and attaches the
    /// snapshot pump. The ONLY sanctioned way to construct an engine outside
    /// tests — constructing the two separately risks a seed/init mismatch.
    @MainActor
    public static func make(config: ChatConfig,
                            restoredTranscript: [ChatTurn] = [],
                            restoredPendingSpeech: String? = nil)
        -> (engine: ChatEngine, viewModel: EngineViewModel)

    /// Shared normalization used by both the engine init and the VM seed —
    /// restored turns are forced isComplete = true.
    public nonisolated static func normalizeRestored(_ turns: [ChatTurn]) -> [ChatTurn]
    /// Shared trim/nil-empty used by both init and seed for pending speech.
    public nonisolated static func normalizePending(_ text: String?) -> String?
    /// The seed snapshot a fresh engine's VM must start from (status .idle,
    /// normalized transcript, revisions 0, partialText = pending ?? "",
    /// micOpen true, claudeSessionID nil).
    public nonisolated static func seedSnapshot(restoredTranscript: [ChatTurn],
                                                restoredPendingSpeech: String?) -> UISnapshot

    /// Ends the snapshot stream. LOAD-BEARING: the runtime does NOT finish
    /// an AsyncStream when the last copy of its continuation is released
    /// (empirically verified) — without this, a parked consumer of
    /// `snapshots` hangs forever and pins the stream storage plus its last
    /// buffered snapshot (a full transcript copy). (H2)
    deinit                                          // body: snapshotOut.finish()

    // Lifecycle (actor-isolated; async from outside) -------------------------

    /// CLI start: commit + full pipeline await — "start returned" still
    /// means "pipeline ready or status == .failed" (the CLI's H1 check
    /// depends on this).
    public func start() async                       // isolated; internal awaits guarded by generation

    /// GUI start (added in step 3): synchronously commits the engine to
    /// running (guard, generation bump, .starting, mic arming) and spawns
    /// the UNBOUNDED pipeline startup (mic-permission dialog, STT model
    /// download) into an engine-owned fire-and-forget task. Returns fast so
    /// the AppModel lifecycle chain is never wedged behind it; a stop()
    /// ordered after it observes running == true and aborts the in-flight
    /// startup through the existing generation machinery — today's
    /// stop-during-start semantics, unchanged.
    public func beginStart()                        // isolated; fast-bounded

    /// Tears everything down; safe to call more than once. Returns the
    /// authoritative state — swaps/termination MUST use it. Field-capture
    /// order inside is load-bearing: status + pendingSpeechText are read
    /// BEFORE stopInternal (which clears finals/volatileText), transcript +
    /// claudeSessionID AFTER it (its markAssistantTurnComplete is the last
    /// transcript mutation; stopInternal clears neither field). Contains no
    /// internal awaits (atomic on the actor). (G3)
    @discardableResult
    public func stop() -> EngineFinalState          // isolated → `await engine.stop()` from outside

    /// Actor-isolated read (await from outside). Used by stop()/makeSnapshot;
    /// external code should prefer EngineFinalState / the VM mirror.
    public var pendingSpeechText: String? { get }   // isolated computed

    /// Actor-isolated stored property; CLI reads it as `await engine.status`
    /// (H1 — the post-start failure check must read the actor, not the VM).
    public private(set) var status: ChatStatus      // isolated

    // Control surface (synchronous, callable from anywhere) ------------------
    // All seven only touch the LockedBox'd continuation; yield on a finished
    // or cleared stream is a safe no-op in every interleaving. (G1)

    public nonisolated func sendNow()
    public nonisolated func interrupt()
    public nonisolated func micPress()
    public nonisolated func micRelease()
    public nonisolated func micToggle()
    public nonisolated func sendText(_ text: String)
    /// Drops a diagnostic line into the flight recorder via the event stream.
    /// Callable from any thread; lines arriving while the engine is not
    /// running are dropped (same as today's nil-handle no-op).
    public nonisolated func noteExternal(_ line: String)
}
```

Removed from the public surface (compile errors at any missed call site are intentional):
- `ObservableObject` conformance and all five `@Published` properties
  (`transcript`, `partialText`, `micOpen`, `claudeSessionID` become private/internal state;
  `status` stays `public private(set)` but actor-isolated).
- `public func restorePendingSpeech(_:)` — replaced by the init parameter.

Internal state changes:
- `private var transcriptLog: TranscriptLog` replaces `@Published var transcript`.
- `private var partialText/micOpen/claudeSessionID` — plain vars with `didSet { uiDirty = true }`.
- `status` — `didSet { uiDirty = true }`.
- `private var uiDirty = false`, `private var lastPublishedRevision: UInt64 = 0`.
- `private nonisolated let snapshotOut: AsyncStream<UISnapshot>.Continuation` (set in init).
- `private nonisolated let eventBox = LockedBox<AsyncStream<Event>.Continuation?>(nil)` replaces
  the actor-isolated `eventBuilder` stored property (set in startPipeline, cleared in stopInternal).
- New `Event` case: `case appNote(String)`.

Emission machinery (verbatim, goes in ChatEngine.swift):

```swift
    // MARK: snapshot publication

    /// Emits at most one snapshot per handled event / lifecycle transition,
    /// and only when UI-visible state actually moved. The transcript check is
    /// self-verifying via the revision counter, so a forgotten didSet cannot
    /// silently stall transcript updates.
    private func flushSnapshotIfDirty() {
        if transcriptLog.revision != lastPublishedRevision { uiDirty = true }
        guard uiDirty else { return }
        uiDirty = false
        lastPublishedRevision = transcriptLog.revision
        snapshotOut.yield(makeSnapshot())
    }

    private func makeSnapshot() -> UISnapshot {
        UISnapshot(
            status: status,
            transcript: transcriptLog.turns,
            transcriptRevision: transcriptLog.revision,
            structureRevision: transcriptLog.structureRevision,
            partialText: partialText,
            micOpen: micOpen,
            claudeSessionID: claudeSessionID,
            pendingSpeechText: pendingSpeechText
        )
    }
```

## A.4 Snapshot stream policy

- Created **in `init`**: `AsyncStream<UISnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))`.
- Never finished by `stopInternal()`/`stop()` — ended ONLY by the engine's explicit
  `deinit { snapshotOut.finish() }`. The explicit call is mandatory: releasing the last copy of
  the continuation does NOT finish an AsyncStream on this toolchain (empirically verified — a
  consumer of a dead engine's stream parks forever without it). (H2)
- The consumer (VM pump) is owned by `EngineViewModel`, never appended to the engine's `tasks`.
- Emission points: `defer { flushSnapshotIfDirty() }` as the FIRST statement of `handle(_:)`
  (covers all ~18 early returns, H8), plus explicit flushes in `start()` (inline after
  `.starting`, and a `defer` for the terminal state) and at the end of `stop()`.
- `.micLevel` and `.tick` events touch no UI-visible property → **0 snapshots/s at idle** (§3.1 of
  recon-observation). `.claudeDelta` emits per delta; `.bufferingNewest(1)` coalesces on the
  MainActor side. Do NOT add engine-side rate limiting.

---

# B. THE FIVE STEPS

Every step ends with `swift build` green. Steps 1–3 each have a per-file edit list;
"anchor" = existing code to locate (copy enough to be unique), followed by the change.

═══════════════════════════════════════════════════════════════════════════════
## STEP 1 — Introduce EngineViewModel while ChatEngine is still `@MainActor`
═══════════════════════════════════════════════════════════════════════════════

Engine stays `@MainActor public final class`. All observation moves to the VM. AppModel keeps its
current synchronous method shapes and keeps reading `engine.status` / `engine.pendingSpeechText`
directly (still legal on the MainActor) — zero behavior change this step.

### 1a. NEW FILE `Sources/SpeechChatCore/UIBridge.swift`
Create with the complete contents of §A.1.

### 1b. `Sources/SpeechChatCore/Support.swift`
Insert the `LockedBox` of §A.2 after the `GateFlag` class. (Unused until step 2; harmless now, and
keeps step 2 confined to ChatEngine.swift + call sites.)

### 1c. `Sources/SpeechChatCore/ChatEngine.swift`

1. Class declaration — anchor:
   ```swift
   @MainActor
   public final class ChatEngine: ObservableObject {
   ```
   → `@MainActor\npublic final class ChatEngine {`

2. Published block — anchor: the five declarations from
   `@Published public private(set) var status: ChatStatus = .idle` through
   `@Published public private(set) var claudeSessionID: String?` (keep the doc comments) →
   ```swift
   public private(set) var status: ChatStatus = .idle { didSet { uiDirty = true } }
   private var transcriptLog: TranscriptLog
   private var partialText: String = "" { didSet { uiDirty = true } }
   /// Whether the mic is currently live. Always true in `.open` mode; in
   /// push-to-talk / toggle it tracks press state (drives the talk button).
   private var micOpen = true { didSet { uiDirty = true } }
   /// The claude session id backing this conversation — set once the
   /// session's init event arrives (same id when resuming). Reaches the app
   /// through UISnapshot / EngineFinalState.
   private var claudeSessionID: String? { didSet { uiDirty = true } }

   // MARK: snapshot stream (see UIBridge.swift)
   public let snapshots: AsyncStream<UISnapshot>
   private let snapshotOut: AsyncStream<UISnapshot>.Continuation
   private var uiDirty = false
   private var lastPublishedRevision: UInt64 = 0
   ```
   Note: `import Combine` at the top of the file can stay (harmless) or be removed once nothing
   else in the file uses it — remove it; the file compiles without it after this step.

3. Init — anchor: the whole `public init(config:restoredTranscript:)` body → replace with:
   ```swift
   /// `restoredTranscript` pre-populates the transcript for display; it is
   /// not re-sent to claude. `restoredPendingSpeech` restores speech captured
   /// from a torn-down engine (config-change swaps) so the user's words
   /// survive the swap — it reappears on the preview line as an unsent
   /// utterance, ready to send.
   public init(config: ChatConfig,
               restoredTranscript: [ChatTurn] = [],
               restoredPendingSpeech: String? = nil) {
       self.config = config
       self.transcriptLog = TranscriptLog(restored: Self.normalizeRestored(restoredTranscript))
       let (stream, continuation) =
           AsyncStream<UISnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
       self.snapshots = stream
       self.snapshotOut = continuation
       if let pending = Self.normalizePending(restoredPendingSpeech) {
           finals = [pending]        // property observers do not fire in init;
           partialText = pending     // the VM seed carries the same values.
       }
   }
   ```
   (Requires `finals`/`partialText` declared before use — they are stored later in the file; Swift
   allows assignment order in init regardless of declaration order once all stored properties are
   initialized; `finals` has a default `= []`, so these assignments are plain overwrites. This is
   why the two lines must come AFTER the three mandatory initializations above them.)

   Directly below the init, add:
   ```swift
   deinit {
       // The runtime does NOT finish an AsyncStream when its continuation
       // is released — finish explicitly, or a consumer parked on
       // `snapshots` after this engine dies waits forever, pinning the
       // stream storage and its last buffered snapshot (a full transcript
       // copy). Empirically verified on this toolchain. (H2)
       snapshotOut.finish()
   }
   ```
   (Legal as a class deinit now and as an actor deinit touching a `nonisolated let` after step 2 —
   both verified to compile in the project's v5 mode.)

4. New statics + factory — insert immediately after the init:
   ```swift
   /// Shared with the VM seed: restored turns are forced complete.
   public nonisolated static func normalizeRestored(_ turns: [ChatTurn]) -> [ChatTurn] {
       turns.map { turn in
           var complete = turn
           complete.isComplete = true
           return complete
       }
   }

   /// Shared with the VM seed: same trim/empty-drop the old
   /// restorePendingSpeech(_:) applied.
   public nonisolated static func normalizePending(_ text: String?) -> String? {
       guard let trimmed = text?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else {
           return nil
       }
       return trimmed
   }

   /// The snapshot a fresh engine's view model must be seeded with —
   /// byte-equal to the engine's own initial state (same normalization, same
   /// zero revisions), so the VM's revision guard suppresses the first
   /// re-publish and AppModel's isRestoring window keeps working. (H9)
   /// claudeSessionID is deliberately nil (the engine's init never sets it;
   /// a non-nil seed would push a redundant store write on every selection).
   public nonisolated static func seedSnapshot(
       restoredTranscript: [ChatTurn],
       restoredPendingSpeech: String?
   ) -> UISnapshot {
       let pending = normalizePending(restoredPendingSpeech)
       return UISnapshot(
           status: .idle,
           transcript: normalizeRestored(restoredTranscript),
           transcriptRevision: 0,
           structureRevision: 0,
           partialText: pending ?? "",
           micOpen: true,
           claudeSessionID: nil,
           pendingSpeechText: pending
       )
   }

   /// The only sanctioned construction path outside tests: engine + seeded
   /// view model built together, pump attached, impossible to mis-pair.
   @MainActor
   public static func make(
       config: ChatConfig,
       restoredTranscript: [ChatTurn] = [],
       restoredPendingSpeech: String? = nil
   ) -> (engine: ChatEngine, viewModel: EngineViewModel) {
       let viewModel = EngineViewModel(seed: seedSnapshot(
           restoredTranscript: restoredTranscript,
           restoredPendingSpeech: restoredPendingSpeech
       ))
       let engine = ChatEngine(
           config: config,
           restoredTranscript: restoredTranscript,
           restoredPendingSpeech: restoredPendingSpeech
       )
       viewModel.attach(to: engine.snapshots)
       return (engine, viewModel)
   }
   ```

5. Delete `public func restorePendingSpeech(_ text: String)` (whole method, incl. doc comment).

6. Insert the `flushSnapshotIfDirty()` + `makeSnapshot()` pair of §A.3 (e.g. right before
   `// MARK: event handling`).

7. `handle(_:)` — anchor: `private func handle(_ event: Event) {\n        logEvent(event)` →
   ```swift
   private func handle(_ event: Event) {
       // Emit at most one coalesced UI snapshot per event, on EVERY return
       // path — the switch below has ~18 early returns and a post-switch
       // emit would be skipped by all of them. (H8)
       defer { flushSnapshotIfDirty() }
       logEvent(event)
   ```

8. `start()` — two flush edits:
   - anchor `status = .starting\n        openDebugLog()` → insert `defer { flushSnapshotIfDirty() }`
     as the FIRST line of `start()` (before `guard !running`), and after the line
     `if config.micMode != .open { log("mic mode \(config.micMode.rawValue): starting gated") }`
     insert `flushSnapshotIfDirty()` (so `.starting`/micOpen reach the UI before the
     possibly-seconds-long `startPipeline` await, instead of at start()'s end).

9. `stop()` — anchor:
   ```swift
   public func stop() {
       if running { stopInternal() }
       status = .idle
   }
   ```
   → append `flushSnapshotIfDirty()` after `status = .idle`. (Signature still `Void` this step.)

10. Transcript mutation sites → `TranscriptLog` (the complete list; there is no eighth site —
    verified by grep for `transcript` in the file):

    | anchor (existing code) | replacement |
    |---|---|
    | `self.transcript = restoredTranscript.map { … }` in init | already handled by edit 3 |
    | `.claudeDelta` case: `if let id = currentAssistantTurnID,\n   let index = transcript.firstIndex(where: { $0.id == id }) {\n    transcript[index].text += text\n}` | `if let id = currentAssistantTurnID { transcriptLog.appendText(text, to: id) }` |
    | `continueUtterance`: `if let id = currentUserTurnID {\n    transcript.removeAll { $0.id == id }\n}` | `if let id = currentUserTurnID { transcriptLog.remove(id: id) }` |
    | `continueUtterance`: `if let id = currentAssistantTurnID {\n    transcript.removeAll { $0.id == id }\n}` | `if let id = currentAssistantTurnID { transcriptLog.remove(id: id) }` |
    | `sendUtterance`: `transcript.append(ChatTurn(id: userID, role: .user, text: utterance, isComplete: true))` | `transcriptLog.append(ChatTurn(id: userID, role: .user, text: utterance, isComplete: true))` |
    | `appendTurnsIfNeeded`: `transcript.append(ChatTurn(id: assistantID, role: .assistant, text: "", isComplete: false))` | `transcriptLog.append(ChatTurn(id: assistantID, role: .assistant, text: "", isComplete: false))` |
    | `markAssistantTurnComplete`: `if let id = currentAssistantTurnID,\n   let index = transcript.firstIndex(where: { $0.id == id }) {\n    transcript[index].isComplete = true\n}` | `if let id = currentAssistantTurnID { transcriptLog.markComplete(id: id) }` |
    | `appendNotice`: `transcript.append(ChatTurn(id: UUID(), role: .notice, text: text, isComplete: true))` | `transcriptLog.append(ChatTurn(id: UUID(), role: .notice, text: text, isComplete: true))` |

    Note on `appendText`'s `guard !text.isEmpty` and `markComplete`'s idempotence guard: text
    content is bit-identical to today, but there IS one accepted second-order delta — today an
    empty `.claudeDelta` (and a repeat markComplete) still fired `@Published` → AppModel sink →
    `convo.updatedAt = Date()` + a debounced store write; the guards make those emit nothing.
    Strictly fewer spurious store writes — an improvement, listed in §E's accepted deltas, not a
    claim of byte-exact store-write cadence.

### 1d. `Sources/SpeechChatApp/AppModel.swift`

1. Anchor `@Published private(set) var engine: ChatEngine?` → add below it:
   ```swift
   /// The engine's MainActor mirror — the only thing views observe. Always
   /// assigned in the same synchronous stretch as `engine`; the pair must
   /// never be updated independently. (G8)
   @Published private(set) var viewModel: EngineViewModel?
   ```
2. `init` — anchor:
   ```swift
   let newEngine = ChatEngine(config: initialConfig, restoredTranscript: initial.turns)
   engine = newEngine
   ```
   →
   ```swift
   let (newEngine, newVM) = ChatEngine.make(config: initialConfig, restoredTranscript: initial.turns)
   engine = newEngine
   viewModel = newVM
   ```
3. `applyToSelectedChat` — anchor:
   ```swift
   let newEngine = ChatEngine(config: Self.withDefaultWorkspace(cfg), restoredTranscript: convo.turns)
   if let pendingSpeech { newEngine.restorePendingSpeech(pendingSpeech) }
   engine = newEngine
   ```
   →
   ```swift
   let (newEngine, newVM) = ChatEngine.make(
       config: Self.withDefaultWorkspace(cfg),
       restoredTranscript: convo.turns,
       restoredPendingSpeech: pendingSpeech
   )
   engine = newEngine
   viewModel = newVM
   ```
   (`let pendingSpeech = engine?.pendingSpeechText` and the `switch engine?.status` wasRunning
   read stay DIRECT ENGINE READS this step — still MainActor-legal, zero staleness.)
4. `select` — anchor:
   ```swift
   let newEngine = ChatEngine(config: engineConfig, restoredTranscript: convo.turns)
   engine = newEngine
   ```
   →
   ```swift
   let (newEngine, newVM) = ChatEngine.make(config: engineConfig, restoredTranscript: convo.turns)
   engine = newEngine
   viewModel = newVM
   ```
   Also in `select`'s deselect branch — anchor `engine = nil\n            selectedConversationID = nil`
   → add `viewModel = nil` after `engine = nil`. And in `delete` — anchor
   `engine = nil\n            selectedConversationID = nil` → same `viewModel = nil` insertion.
5. `bindEngine` — anchor `guard let engine else { return }` and the two sink setups →
   ```swift
   private func bindEngine(to conversationID: UUID) {
       guard let viewModel else { return }

       transcriptSink = viewModel.$transcript
           .sink { [weak self] turns in
           // …body unchanged…
   ```
   and `sessionIDSink = engine.$claudeSessionID` → `sessionIDSink = viewModel.$claudeSessionID`
   (operator chain and both closure bodies byte-identical).

### 1e. `Sources/SpeechChatApp/ChatView.swift`

1. Anchor `@ObservedObject var engine: ChatEngine` →
   ```swift
   /// Observed render state. The engine itself is held un-observed below,
   /// only for its (synchronous, nonisolated-after-step-2) control calls.
   @ObservedObject var viewModel: EngineViewModel
   let engine: ChatEngine
   ```
2. Receiver rename `engine.` → `viewModel.` at exactly these reads (all verified against source;
   METHOD calls `engine.sendNow()/interrupt()/micPress()/micRelease()/micToggle()/sendText(...)`
   are NOT touched):
   - `Text(engine.partialText.isEmpty ? " " : engine.partialText)` (both occurrences on the line)
     and `.opacity(engine.partialText.isEmpty ? 0 : 1)`
   - `ForEach(engine.transcript)`; `.animation(.snappy(duration: 0.25), value: engine.transcript.map(\.id))`;
     `.onChange(of: engine.transcript)`; `guard let last = engine.transcript.last` (in `.onAppear`);
     `!engine.transcript.isEmpty` (jump-button overlay); `guard let last = engine.transcript.last`
     (in `jumpToBottomButton`)
   - the seven `switch engine.status` (statusIcon, statusForeground, statusGlass, statusLabel,
     isRunning, canInterrupt, inputPrompt)
   - `engine.micOpen` in statusLabel guard, and the seven `engine.micOpen` reads in
     `talkButton`/`talkLabel`
3. `handleSpaceKey` — anchor:
   ```swift
   guard let liveEngine = model.engine else { return event }
   let running: Bool
   switch liveEngine.status {
   ```
   →
   ```swift
   guard let liveEngine = model.engine, let liveVM = model.viewModel else { return event }
   // Status from the MainActor mirror: this NSEvent-monitor closure must
   // return synchronously and cannot await the actor. The mirror can lag
   // around start/stop boundaries; worst case a Space press yields into a
   // stopped engine's cleared continuation — a documented no-op.
   let running: Bool
   switch liveVM.status {
   ```
   (`liveEngine.micPress()/micToggle()/micRelease()` below stay on `liveEngine`.)

### 1f. `Sources/SpeechChatApp/SpeechChatApp.swift`

Anchor:
```swift
if let engine = model.engine {
    ChatView(engine: engine)
        .id(model.selectedConversationID)
```
→
```swift
if let engine = model.engine, let viewModel = model.viewModel {
    ChatView(viewModel: viewModel, engine: engine)
        .id(model.selectedConversationID)
```

### 1g. `Sources/speechtest/Chat.swift`

1. Anchor `let engine = ChatEngine(config: config)` →
   `let (engine, viewModel) = ChatEngine.make(config: config)`
2. The three sinks: `engine.$transcript` → `viewModel.$transcript`, `engine.$partialText` →
   `viewModel.$partialText`, `engine.$status` → `viewModel.$status` (bodies + `.dropFirst()`
   untouched). **Binding stays BEFORE `await engine.start()` — H3; do not reorder.**
3. The two `engine.status` failure checks and the keypress `MainActor.run` block are untouched
   this step (still MainActor-legal direct reads).

### Step 1 exit criteria
`swift build` green; CLI + GUI behave identically (verification D1). Known step-1-only transient:
store writes now trail the engine by one MainActor drain (the pump hop), so a same-drain engine
swap can drop the final transcript delta from the store until step 3's `settleConversation`
closes it. Acceptable only because steps 1–3 land together — do not ship step 1 alone for long.

═══════════════════════════════════════════════════════════════════════════════
## STEP 2 — Flip `@MainActor final class` → `actor`
═══════════════════════════════════════════════════════════════════════════════

Scope: ChatEngine.swift isolation flip + Chat.swift awaits + FOUR mechanical shims in AppModel so
the target compiles. The shims leave a **known transient race** (replacement engine may start
before the old one finished stopping, and swap reads use the possibly-stale VM mirror). Step 3
replaces every shimmed body wholesale. Do not field-test GUI engine swaps between steps 2 and 3;
the CLI path is fully correct after this step.

### 2a. `Sources/SpeechChatCore/ChatEngine.swift`

1. Declaration — anchor `@MainActor\npublic final class ChatEngine {` → `public actor ChatEngine {`.
   Update the class doc comment's last paragraph: "consumed by a single MainActor loop" →
   "consumed by a single loop on this actor (cooperative pool); the MainActor only ever sees
   coalesced UISnapshot values".
2. Snapshot stream decls — `public let snapshots` → `public nonisolated let snapshots`;
   `private let snapshotOut` → `private nonisolated let snapshotOut`.
3. Event continuation → locked box (G1). Anchor
   `private var eventBuilder: AsyncStream<Event>.Continuation?` →
   ```swift
   /// The Event-stream continuation, boxed so the nonisolated control funcs
   /// can yield without touching the actor. Set in startPipeline, cleared in
   /// stopInternal; yield on a finished/cleared stream is a safe no-op. (G1)
   private nonisolated let eventBox = LockedBox<AsyncStream<Event>.Continuation?>(nil)
   ```
   Then, every former `eventBuilder` stored-property use:
   - `startPipeline` — anchor `self.eventBuilder = eventBuilder` → `eventBox.set(eventBuilder)`
   - `installMicTap` — anchor `guard let analyzerFormat, let eventBuilder, let inputBuilder else {`
     → `guard let analyzerFormat, let eventBuilder = eventBox.get(), let inputBuilder else {`
   - `stopInternal` — anchor `eventBuilder?.finish()` → `eventBox.get()?.finish()`; anchor
     `eventBuilder = nil` → `eventBox.set(nil)`
   (`inputBuilder`/`sentenceBuilder` stay actor-isolated stored properties — only isolated code
   touches them.)
4. Control funcs → nonisolated. For each of `sendNow/interrupt/micPress/micRelease/micToggle/sendText`:
   `public func X(…) { eventBuilder?.yield(.…) }` →
   `public nonisolated func X(…) { eventBox.get()?.yield(.…) }` (doc comments unchanged).
5. `noteExternal` — replace whole method (stale doc comment included):
   ```swift
   /// App-layer components (the event-loop waker) drop their diagnostics
   /// into the same flight recorder, keeping freeze forensics on one
   /// timeline. Callable from any thread; routed through the event stream so
   /// the log write happens on the actor. Lines arriving while the engine is
   /// not running are dropped (same as the old nil-file-handle no-op).
   public nonisolated func noteExternal(_ line: String) {
       eventBox.get()?.yield(.appNote(line))
   }
   ```
   Add to `enum Event`: `case appNote(String)` (after `.spokenEnd`). Add to `logEvent`'s switch:
   `case .appNote: break` (the handler itself logs; don't double-log). Add to `handle`'s switch,
   after the `.spokenEnd` case:
   ```swift
   case .appNote(let line):
       log("app  \(line)")
   ```
6. `stop()` → returns final state (G3). Anchor the whole `public func stop()` body →
   ```swift
   /// Tears everything down; safe to call more than once. Returns the
   /// authoritative state — engine swaps and the termination path MUST
   /// consume this instead of the (coalescing-stale) VM mirror.
   /// No internal awaits: atomic on the actor. (G3)
   ///
   /// FIELD-CAPTURE ORDER IS LOAD-BEARING (review P4/F3):
   /// - `status` and `pendingSpeechText` BEFORE stopInternal() — it clears
   ///   `finals`/`volatileText` (pendingSpeech's source), and stop()
   ///   overwrites status with .idle;
   /// - `transcript` and `claudeSessionID` AFTER it — stopInternal's
   ///   markAssistantTurnComplete() is the LAST transcript mutation, and a
   ///   pre-capture would make settleConversation persist an
   ///   isComplete=false last turn that the still-bound mirror sink then
   ///   contradicts (nondeterministic store content + a spurious updatedAt
   ///   sidebar reorder on every plain Stop). stopInternal never clears the
   ///   transcript or claudeSessionID (verified against its clear-list,
   ///   ChatEngine.swift:860-932).
   @discardableResult
   public func stop() -> EngineFinalState {
       let preStatus = status
       let prePending = pendingSpeechText
       if running { stopInternal() }
       status = .idle
       flushSnapshotIfDirty()
       return EngineFinalState(
           status: preStatus,
           transcript: transcriptLog.turns,
           claudeSessionID: claudeSessionID,
           pendingSpeechText: prePending
       )
   }
   ```
7. Event-loop task shape (G5). Anchor (end of `startPipeline`):
   ```swift
   tasks.append(Task { [weak self] in
       for await event in events {
           guard let self, self.running, self.generation == gen else { break }
           self.handle(event)
       }
   })
   ```
   → (the old shape relied on MainActor being a GLOBAL actor; on an instance actor a `[weak self]`
   closure is nonisolated and would force per-event awaits, tearing the guard-then-handle atomicity)
   ```swift
   // Event loop: an actor-isolated method so every handle(event) is a
   // synchronous actor call — the guard and the handle stay one atomic
   // stretch. Strong self is deliberate: stopInternal's finish()+cancel()
   // ends the loop deterministically, releasing the actor. (G5)
   tasks.append(Task { await self.run(events: events, generation: gen) })
   ```
   and insert the method after `startPipeline`:
   ```swift
   private func run(events: AsyncStream<Event>, generation gen: Int) async {
       for await event in events {
           guard running, generation == gen else { break }
           handle(event)
       }
   }
   ```
8. Comment truth-maintenance (no behavior): in the big comment above the event-loop task, replace
   "consumes the merged stream on the MainActor" wording with "on the engine actor"; in `micGate`'s
   doc comment "flipped on the MainActor" → "flipped on the engine actor"; in the tap-callback
   comment nothing changes. Update the `.transcript` doc line "mutated only from the event loop /
   MainActor" → "event loop / actor".
9. Everything else in the file — startPipeline's awaits + `checkStillStarting` guards, stopInternal,
   handle, calibration, dedup, continuation, gated flush, ticker thread, detached pumps, Earcons,
   NotificationCenter observer, beginActivity/setpriority, openDebugLog/log — is UNCHANGED. The
   compiler must not force any other edit; if it appears to, re-read recon-isolation.md (every
   framework call was compile-probed clean on an actor in Swift 5/6 modes) before touching anything.

### 2b. `Sources/speechtest/Chat.swift`

1. Anchor `if case .failed(let message) = engine.status {\n        throw CLIError(message)` →
   ```swift
   // MUST read the actor, not the VM mirror: start()'s catch sets .failed on
   // the actor before returning, but the mirror is an async hop behind — a
   // mirror read here would print "chat ready" and exit 0 on a failed start. (H1)
   if case .failed(let message) = await engine.status {
       throw CLIError(message)
   }
   ```
2. Anchor `if case .failed(let message) = engine.status {\n        failure = message` →
   `if case .failed(let message) = await engine.status {` (same H1 comment optional).
3. Anchor `engine.stop()` (after the quit loop) → `_ = await engine.stop()`.
4. The Space-key `await MainActor.run { … engine.sendNow() … }` block compiles unchanged
   (nonisolated calls); leave byte-identical. (Optional simplification deferred to step 5.)

### 2c. `Sources/SpeechChatApp/AppModel.swift` — the four temporary shims (all replaced in step 3)

1. `stop()` — anchor `engine?.stop()` (inside `func stop()`) →
   `if let engine { Task { _ = await engine.stop() } }  // TEMP step-2 shim — replaced in step 3`
2. `prepareForTermination()` — anchor `engine?.stop()\n        store.saveNow(conversations)` →
   ```swift
   if let engine { Task { _ = await engine.stop() } }  // TEMP: cannot block; step 3 moves this
   store.saveNow(conversations)                        // to applicationShouldTerminate
   ```
3. `applyToSelectedChat` — three shims:
   - anchor `switch engine?.status {` → `switch viewModel?.status {  // TEMP mirror read — step 3 replaces with desiredRunning intent`
   - anchor `let pendingSpeech = engine?.pendingSpeechText` →
     `let pendingSpeech = viewModel?.pendingSpeechText  // TEMP mirror read — step 3 uses EngineFinalState`
   - anchor `engine?.stop()` (the bare statement after the pendingSpeech line) →
     `if let old = engine { Task { _ = await old.stop() } }  // TEMP: unordered vs start() — step 3 serializes`
4. `select` — anchor `if let pendingSpeech = engine?.pendingSpeechText, let oldID = selectedConversationID {`
   → `if let pendingSpeech = viewModel?.pendingSpeechText, let oldID = selectedConversationID {  // TEMP`
   and anchor `engine?.stop()` (below `stemControl.deactivate()`) → `if let old = engine { Task { _ = await old.stop() } }  // TEMP`
5. `delete` — anchor `engine?.stop()` → `if let old = engine { Task { _ = await old.stop() } }  // TEMP`

(`AppModel.start()`'s `Task { await engine.start() }`, the stem `micToggle()` closure, and the
waker `noteExternal` hop all compile against the actor unchanged.)

### Step 2 exit criteria
`swift build` green; CLI headless runs correct in open + toggle modes; flight-recorder stall lines
absent for those runs (verification D2). GUI builds but swap paths carry the documented transient
race until step 3.

═══════════════════════════════════════════════════════════════════════════════
## STEP 3 — AppModel async lifecycle flows + app termination
═══════════════════════════════════════════════════════════════════════════════

Replaces every step-2 shim with the FIFO-chain scheme (G6), authoritative final-state settlement
(H5), and `.terminateLater` termination (G7). All bodies below are COMPLETE replacements.

Chain discipline (review P2 — violating this re-wedges the app): every op placed on the
lifecycle chain must be FAST-BOUNDED — a `stop()`, a `beginStart()` commit, construction, store
writes. NEVER a whole-pipeline `await engine.start()`: `start()` suspends unboundedly at the
mic-permission dialog and STT model download, and a chain wedged behind it makes the Stop button
dead, leaves conversation switches showing no engine indefinitely, and keeps the old mic hot.
That is why `beginStart()` exists (§3a-0).

Restart-intent discipline (review P3/F1): whether a swap auto-restarts its replacement engine is
decided by `desiredRunning` — the user's last lifecycle gesture, written synchronously at gesture
time and RE-READ by each op at execution time. Neither a gesture-time mirror read (stale across
queued stops) nor the op-time `final.status` (loses history across superseded swaps) orders
correctly on its own; last-gesture-intent converges every interleaving to what the user asked for
last. A `.failed` final status additionally vetoes the intent (a self-died engine is never
resurrected by a config tweak).

### 3a-0. `Sources/SpeechChatCore/ChatEngine.swift` — split `start()` for the chain

Anchor: the whole `public func start() async { … }` method (lines 367–409, including its doc
comment) → replace with (the prefix and the do/catch bodies are today's code VERBATIM — only the
method boundaries are new; the `[... verbatim ...]` markers below mean copy the existing lines
unchanged):

```swift
    /// CLI start: commits, then awaits the full pipeline startup — "start
    /// returned" still means "pipeline ready or status == .failed", which
    /// the CLI's post-start failure check (H1) depends on.
    public func start() async {
        guard let gen = commitStart() else { return }
        await runStartPipeline(generation: gen)
    }

    /// GUI start: commits synchronously, then spawns the UNBOUNDED pipeline
    /// startup (mic-permission dialog, STT model download) into a
    /// fire-and-forget task — exactly today's AppModel
    /// `Task { await engine.start() }` shape, moved inside the engine so
    /// the commit is ordered BEFORE the task fires. Returns immediately, so
    /// the AppModel lifecycle chain is never blocked behind it; a stop()
    /// ordered after it observes running == true and aborts the in-flight
    /// startup via the existing generation machinery (checkStillStarting at
    /// every resume) — today's stop-during-start semantics, unchanged.
    /// Deliberately NOT appended to `tasks`: cancelling a task parked in
    /// requestAccess / model download is an untested semantic change; the
    /// generation machinery is the abort mechanism, as today.
    public func beginStart() {
        guard let gen = commitStart() else { return }
        Task { await self.runStartPipeline(generation: gen) }
    }

    /// Synchronous start prefix: flips `running`, bumps the generation,
    /// sets `.starting`, arms the mic per mode. nil = already running.
    private func commitStart() -> Int? {
        guard !running else { return nil }
        running = true
        generation &+= 1
        let gen = generation
        status = .starting
        openDebugLog()
        [... beginActivity / setpriority clamp lines + comments, verbatim from today's start() ...]
        micArmed = config.micMode == .open
        micGate.set(micArmed)
        micOpen = micArmed
        if config.micMode != .open { log("mic mode \(config.micMode.rawValue): starting gated") }
        flushSnapshotIfDirty()   // .starting + micOpen reach the UI before the long startup
        return gen
    }

    /// The long half: today's do/catch around startPipeline, verbatim.
    private func runStartPipeline(generation gen: Int) async {
        defer { flushSnapshotIfDirty() }
        do {
            try await startPipeline(generation: gen)
            if running, generation == gen { status = .listening }
        } catch is StartAborted {
            [... today's comment, verbatim ...]
        } catch {
            if running, generation == gen {
                stopInternal()
                status = .failed(error.localizedDescription)
            }
        }
    }
```

This supersedes step 1c.8's flush placement: in step 1, apply 1c.8 as written (start() is still
one method there); this split carries the same two flushes (commitStart's trailing inline flush =
1c.8's mid-start flush; runStartPipeline's defer = the terminal one). Net flush behavior
identical; the guard-fails-early case emits nothing in both shapes (nothing is dirty).

### 3a. `Sources/SpeechChatApp/AppModel.swift`

1. New stored properties — insert after `private var isRestoring = false`:
   ```swift
   /// FIFO chain of engine lifecycle operations. EVERY engine start/stop in
   /// the app flows through this chain, so teardown of one engine strictly
   /// precedes startup of its successor even across rapid gestures. Ops
   /// must be fast-bounded (stop / beginStart / construct) — never a whole
   /// pipeline startup. (G6, review P2)
   private var lifecycleChain: Task<Void, Never>?
   /// Bumped by every enqueue; shutdownForTermination uses it to detect the
   /// chain growing while being drained. (review F9)
   private var chainGeneration = 0
   /// Bumped synchronously by every swap gesture; an op re-checks it before
   /// constructing anything, so a superseded swap can never build (or
   /// resurrect) an obsolete engine.
   private var swapEpoch = 0
   /// The user's last lifecycle intent, written SYNCHRONOUSLY at gesture
   /// time: Start → true; Stop, select, delete → false. Ops RE-READ it at
   /// execution time, so a queue of ops converges on the LAST gesture
   /// regardless of interleaving — the sole authority for whether a config
   /// swap auto-restarts its replacement. (review P3/F1)
   private var desiredRunning = false
   /// Quit in progress: no op may start or auto-restart an engine, and no
   /// superseded swap may construct one. (review F9)
   private var isTerminating = false
   /// Unsent speech harvested from a stopped engine whose replacement swap
   /// was superseded before construction — consumed by the next swap that
   /// builds an engine for the SAME conversation. It must never outlive the
   /// selection that produced it: select()/delete() drain it into the
   /// visible `[unsent speech: …]` notice path, or hour-old words could
   /// resurface on a later re-config and auto-send in open mic. (review F2/P5)
   private var carriedSpeech: (conversationID: UUID, text: String)?

   /// Enqueues an engine lifecycle op strictly after all previously enqueued
   /// ops. Called synchronously on the MainActor, so chain order == gesture
   /// order.
   private func enqueueLifecycle(_ op: @escaping @MainActor () async -> Void) {
       chainGeneration += 1
       let previous = lifecycleChain
       lifecycleChain = Task { @MainActor in
           await previous?.value
           await op()
       }
   }

   /// Writes an engine's authoritative final state into a conversation
   /// record — same semantics as the transcript/session sinks (updatedAt
   /// bump, title derivation), but only when something actually changed, so
   /// a stop with a caught-up mirror doesn't reorder the sidebar.
   private func settleConversation(_ id: UUID, from final: EngineFinalState) {
       guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
       let convo = conversations[index]
       let turnsChanged = convo.turns != final.transcript
       let sessionChanged = final.claudeSessionID != nil
           && convo.claudeSessionID != final.claudeSessionID
       guard turnsChanged || sessionChanged else { return }
       updateConversation(id) { convo in
           if turnsChanged {
               convo.turns = final.transcript
               convo.updatedAt = Date()
               if convo.title.isEmpty,
                  let firstUser = final.transcript.first(where: { $0.role == .user }) {
                   let trimmed = firstUser.text.trimmingCharacters(in: .whitespacesAndNewlines)
                   if !trimmed.isEmpty { convo.title = String(trimmed.prefix(40)) }
               }
           }
           if sessionChanged { convo.claudeSessionID = final.claudeSessionID }
       }
   }

   private func takeCarriedSpeech(for id: UUID) -> String? {
       guard let carried = carriedSpeech, carried.conversationID == id else { return nil }
       carriedSpeech = nil
       return carried.text
   }
   ```

2. `start()` — replace whole body:
   ```swift
   func start() {
       guard engine != nil, !isTerminating else { return }
       desiredRunning = true
       if currentMicMode != .open {
           stemControl.activate { [weak self] in self?.engine?.micToggle() }
       }
       // Waker delivery stats land in the engine's flight recorder so the
       // freeze forensics stay on one timeline.
       waker.onStats = { line in
           Task { @MainActor [weak self] in self?.engine?.noteExternal(line) }
       }
       waker.start()
       // The engine reference is resolved INSIDE the op, at execution time:
       // if a swap was enqueued between this gesture and this op running,
       // FIFO order guarantees the swap already published its replacement,
       // and we start the CURRENT engine — never a torn-down instance.
       // desiredRunning is re-read then too: a Stop gesture landing after
       // this Start but before the op runs must win (last-gesture intent).
       // beginStart, not start(): the op must stay fast-bounded — the
       // pipeline startup (permission dialog, model download) runs in an
       // engine-owned task and never wedges the chain. (review P2)
       enqueueLifecycle { [weak self] in
           guard let self, self.desiredRunning, !self.isTerminating,
                 let engine = self.engine else { return }
           await engine.beginStart()
       }
   }
   ```

3. `stop()` — replace whole body:
   ```swift
   func stop() {
       desiredRunning = false   // gesture intent: any queued start op skips (review P3)
       waker.stop()
       stemControl.deactivate()
       guard let engine else { return }
       let convoID = selectedConversationID   // captured at gesture time
       // Sinks stay BOUND here (unlike select/apply/delete): the engine
       // survives and may be restarted — cancelling would orphan future
       // updates. Safe because stop()'s field-capture order makes
       // final.transcript identical to the mirror's terminal frame, so
       // settle and the late sink write are content-idempotent and the
       // settle's change guard suppresses the double updatedAt bump. (P6)
       enqueueLifecycle { [weak self] in
           let final = await engine.stop()
           guard let self, let convoID else { return }
           // The Combine mirror may be one drain behind; settle the record
           // from the authoritative final read. (H5)
           self.settleConversation(convoID, from: final)
       }
   }
   ```

4. DELETE `prepareForTermination()` entirely. Add in its place:
   ```swift
   /// Synchronous, idempotent store flush — callable from any termination path.
   func flushStoreNow() {
       store.saveNow(conversations)
   }

   /// Stops the non-engine machinery synchronously (both are sync APIs).
   func stopAncillary() {
       waker.stop()
       stemControl.deactivate()
   }

   /// Terminal engine shutdown: joins the FIFO chain (so an in-flight swap
   /// finishes its teardown first), stops the live engine, settles its final
   /// state into the store record, then drains the whole chain. (G7)
   func shutdownForTermination() async {
       isTerminating = true      // no op may start/auto-restart/construct from here on (F9)
       desiredRunning = false
       if let engine {
           let convoID = selectedConversationID
           enqueueLifecycle { [weak self] in
               let final = await engine.stop()
               guard let self, let convoID else { return }
               self.settleConversation(convoID, from: final)
           }
       }
       // An op already executing while we drain may enqueue further ops (a
       // mid-flight swap's stop/settle). Auto-restart is gated off by
       // isTerminating, so the chain quiesces — drain until it stops
       // growing rather than awaiting one stale head. (review F9)
       while true {
           let observed = chainGeneration
           await lifecycleChain?.value
           if chainGeneration == observed { break }
       }
   }
   ```

5. `applyToSelectedChat(_:)` — replace whole body:
   ```swift
   func applyToSelectedChat(_ newConfig: ChatConfig) {
       guard let id = selectedConversationID,
             conversations.contains(where: { $0.id == id }) else {
           return
       }
       // ---- SYNCHRONOUS PHASE (one MainActor stretch, before any await) ----
       swapEpoch += 1
       let myEpoch = swapEpoch
       // desiredRunning is deliberately NOT touched: a config change
       // preserves the current run intent (running stays running, stopped
       // stays stopped); the op re-reads it at execution time.
       // Cancel first: the dying engine's late mirror updates must never
       // write the store again (they'd race the settle below).
       transcriptSink?.cancel()
       sessionIDSink?.cancel()
       waker.stop()
       stemControl.deactivate()
       let oldEngine = engine
       currentMicMode = newConfig.micMode
       // Snapshot the config NOW so effectiveConfig (and the quick pickers
       // bound to it) reflect the change without flicker.
       updateConversation(id) { $0.configSnapshot = ConversationConfigSnapshot(newConfig) }
       // ---- ASYNC PHASE (FIFO; old teardown strictly before new startup) ----
       enqueueLifecycle { [weak self] in
           guard let self else { return }
           var final: EngineFinalState?
           if let oldEngine { final = await oldEngine.stop() }
           if let final {
               self.settleConversation(id, from: final)
               // Recognized-but-unsent speech lives only in the engine;
               // stop() destroyed it. Stash it BEFORE the supersession check
               // so a follow-on swap of this conversation still restores it
               // (audit finding: a mid-utterance settings tweak must not eat
               // the user's words).
               if let pending = final.pendingSpeechText {
                   self.carriedSpeech = (id, pending)
               }
               // An engine that died on its own is never resurrected by a
               // config tweak: veto the standing intent. Written BEFORE the
               // supersession check so the veto also survives into a
               // follow-on swap's restart decision. A later explicit Start
               // resets it. (H5's coalesced-.failed hazard, closed without
               // consulting the stale mirror.)
               if case .failed = final.status { self.desiredRunning = false }
           }
           guard self.swapEpoch == myEpoch else { return }   // superseded: never build/start
           guard !self.isTerminating else { return }          // quitting: never construct (F9)
           guard let convo = self.conversations.first(where: { $0.id == id }) else { return }
           var cfg = newConfig
           // Session id from the authoritative read first — the record can
           // miss a .claudeReady still in flight through the mirror. (H5)
           cfg.resumeSessionID = final?.claudeSessionID ?? convo.claudeSessionID
           let (newEngine, newVM) = ChatEngine.make(
               config: Self.withDefaultWorkspace(cfg),
               restoredTranscript: convo.turns,
               restoredPendingSpeech: self.takeCarriedSpeech(for: id)
           )
           self.engine = newEngine
           self.viewModel = newVM
           self.isRestoring = true
           self.bindEngine(to: id)
           self.isRestoring = false
           // Restart decision = the user's LAST lifecycle gesture, re-read
           // NOW (op time): supersession cannot lose it (review F1 — a
           // superseded op's final.status knowledge dies with it, but the
           // intent doesn't), an intervening Stop press wins over an
           // earlier Apply (review P3), and the .failed veto above already
           // excluded a self-died engine. start() re-checks the intent in
           // its own op too, so even a Stop landing between here and that
           // op's execution is honored.
           if self.desiredRunning { self.start() }   // enqueues the start op AFTER this one — FIFO
       }
   }
   ```

6. `select(_:)` — replace whole body:
   ```swift
   func select(_ id: UUID?) {
       guard id != selectedConversationID else { return }
       // ---- SYNCHRONOUS PHASE ----
       swapEpoch += 1
       let myEpoch = swapEpoch
       desiredRunning = false   // a fresh selection never auto-starts (parity with today)
       transcriptSink?.cancel()
       sessionIDSink?.cancel()
       waker.stop()
       stemControl.deactivate()
       let oldEngine = engine
       let oldID = selectedConversationID
       // Detail pane shows a neutral placeholder (see 3b, review F4) until
       // the op publishes the new pair — never the OLD conversation's
       // transcript under the NEW selection.
       engine = nil
       viewModel = nil
       guard let id, conversations.contains(where: { $0.id == id }) else {
           selectedConversationID = nil
           enqueueLifecycle { [weak self] in
               // Stop FIRST, unconditionally — never gated on self/oldID,
               // or a nil guard could leak a running engine.
               var final: EngineFinalState?
               if let oldEngine { final = await oldEngine.stop() }
               guard let self, let oldID else { return }
               if let final { self.settleConversation(oldID, from: final) }
               // Drain the stash too: a superseded swap may hold words the
               // (already stopped) engine no longer knows about. (F2)
               self.appendUnsentSpeechNotices(
                   carried: self.takeCarriedSpeech(for: oldID),
                   pending: final?.pendingSpeechText,
                   to: oldID
               )
           }
           return
       }
       selectedConversationID = id
       // ---- ASYNC PHASE ----
       enqueueLifecycle { [weak self] in
           // Stop FIRST, unconditionally — never gated on self/oldID.
           var final: EngineFinalState?
           if let oldEngine { final = await oldEngine.stop() }
           guard let self else { return }
           if let oldID {
               if let final {
                   // Settle FIRST, then the notices — the settle writes
                   // final.transcript wholesale and would clobber a notice
                   // appended before it (the exact ordering bug the old
                   // sink-cancel comment guarded).
                   self.settleConversation(oldID, from: final)
               }
               // Both sources, oldest first: the stash (a superseded swap's
               // harvest — the engine just stopped was built AFTER that
               // harvest, or is nil entirely) and the engine's own final
               // words. In practice at most one is non-nil. Draining here is
               // what keeps carriedSpeech from outliving its selection. (F2/P5)
               self.appendUnsentSpeechNotices(
                   carried: self.takeCarriedSpeech(for: oldID),
                   pending: final?.pendingSpeechText,
                   to: oldID
               )
           }
           guard self.swapEpoch == myEpoch, !self.isTerminating else { return }
           guard let convo = self.conversations.first(where: { $0.id == id }) else { return }
           let engineConfig = Self.engineConfig(for: convo, base: self.config)
           // restoredPendingSpeech is deliberately nil: carried speech is a
           // SAME-conversation config-swap mechanism. Selection changes
           // surface unsent words as a notice in the conversation they
           // belong to (the drain above) — never silently re-arm them for
           // auto-send on a later re-selection. (F2)
           let (newEngine, newVM) = ChatEngine.make(
               config: engineConfig,
               restoredTranscript: convo.turns,
               restoredPendingSpeech: nil
           )
           self.engine = newEngine
           self.viewModel = newVM
           self.currentMicMode = engineConfig.micMode
           self.isRestoring = true
           self.bindEngine(to: id)
           self.isRestoring = false
       }
   }

   /// Switching conversations can't carry unsent speech forward (it belongs
   /// to the OLD chat) — preserve it visibly there instead of silently
   /// destroying it (audit finding), including words stranded in the
   /// carried stash by a superseded swap (review F2).
   private func appendUnsentSpeechNotices(carried: String?, pending: String?, to conversationID: UUID) {
       let texts = [carried, pending].compactMap { $0 }
       guard !texts.isEmpty else { return }
       updateConversation(conversationID) { convo in
           for text in texts {
               convo.turns.append(ChatTurn(
                   id: UUID(), role: .notice,
                   text: "[unsent speech: \(text)]", isComplete: true
               ))
           }
       }
   }
   ```

7. `delete(_:)` — replace whole body:
   ```swift
   func delete(_ id: UUID) {
       if id == selectedConversationID {
           swapEpoch += 1
           desiredRunning = false
           transcriptSink?.cancel()
           sessionIDSink?.cancel()
           waker.stop()
           stemControl.deactivate()
           let oldEngine = engine
           engine = nil
           viewModel = nil
           selectedConversationID = nil
           // Record is being deleted — stop only, nothing to settle, and
           // the carried stash for it dies with it. (F2/P5. A still-queued
           // superseded op can re-stash for the dead UUID afterwards; that
           // single-slot entry is unreachable garbage — UUIDs are never
           // reused — and is overwritten by the next stash. Ignore.)
           _ = takeCarriedSpeech(for: id)
           enqueueLifecycle { _ = await oldEngine?.stop() }
       }

       conversations.removeAll { $0.id == id }
       store.scheduleSave(conversations)

       if selectedConversationID == nil, let next = sortedConversations.first {
           select(next.id)   // its op enqueues AFTER the stop op above — FIFO
       }
   }
   ```

### 3b. `Sources/SpeechChatApp/SpeechChatApp.swift` — AppDelegate replacement

Replace the whole `AppDelegate` class (keep the doc comment, updated):
```swift
/// App delegate whose sole job is cleanup at quit: stop the live engine
/// (which shuts down the persistent `claude -p` and TTS worker subprocesses)
/// and flush the debounced store write. stop() is async on the engine actor,
/// and applicationWillTerminate cannot await — so termination goes through
/// applicationShouldTerminate + .terminateLater with a 3s deadline. (G7)
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    private var terminationInFlight = false
    private var cleanupDone = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if cleanupDone { return .terminateNow }
        if terminationInFlight { return .terminateLater }   // Cmd+Q again while waiting:
                                                            // no second racer pair, and
                                                            // replyOnce guards the reply
        guard let model else { return .terminateNow }
        // Synchronous, before anything can hang: flush the debounced store
        // write and stop the non-engine machinery.
        model.flushStoreNow()
        model.stopAncillary()
        terminationInFlight = true
        // Two INDEPENDENT unstructured tasks racing to replyOnce; the loser
        // is simply abandoned (process exit reclaims it). Deliberately NOT
        // a task group: withTaskGroup implicitly awaits ALL children at
        // closure exit, and the shutdown child is not cancellation-
        // interruptible (Task<Void,Never>.value cannot exit early, and a
        // wedged AVAudioEngine teardown ignores cancellation) — a group
        // would hang the reply forever in exactly the wedged case the 3s
        // deadline exists for. (review P1)
        Task { @MainActor [weak self] in
            await model.shutdownForTermination()
            self?.replyOnce(sender)
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.replyOnce(sender)
        }
        return .terminateLater
    }

    /// Single-shot: whichever racer arrives first flushes the settled state
    /// and replies; the second call is a no-op (MainActor-serialized).
    private func replyOnce(_ sender: NSApplication) {
        guard !cleanupDone else { return }
        cleanupDone = true
        model?.flushStoreNow()   // capture the settled final state
        sender.reply(toApplicationShouldTerminate: true)
    }

    /// Belt and braces for termination paths that bypass shouldTerminate:
    /// the store flush is sync and idempotent. Subprocesses die on their own
    /// when the app's pipe FDs close (claude -p and tts_worker exit on stdin
    /// EOF); the unbuffered FileHandle log loses nothing unclosed.
    func applicationWillTerminate(_ notification: Notification) {
        model?.flushStoreNow()
    }
}
```

Watch item (cannot be proven by any build): whether SwiftUI's `@NSApplicationDelegateAdaptor`
bridge forwards `applicationShouldTerminate` and honors `.terminateLater` +
`reply(toApplicationShouldTerminate:)` is runtime behavior of the SwiftUI/AppKit bridge — the app
has never used this path. D3.3 is the proof and is MANDATORY; "app exits but tts_worker survives"
is the signature of the adaptor not forwarding, and the fallback in that case is subprocess-EOF
cleanup plus the willTerminate flush (data safe, teardown unclean). If the double-Cmd+Q probe
misbehaves, the fix is returning `.terminateCancel` for the re-entrant call.

### 3c. `Sources/SpeechChatApp/SpeechChatApp.swift` — switch placeholder (review F4)

`select()` now publishes the new pair asynchronously, so between the sync phase and the op there
is a window where a conversation IS selected but `engine == nil`. Today that window renders
`EmptyConversationView` ("No Conversation Selected") — a wrong statement under a highlighted
sidebar row. Anchor:
```swift
} else {
    EmptyConversationView()
}
```
→
```swift
} else if model.selectedConversationID != nil {
    // A conversation IS selected; its engine swap is in flight on the
    // lifecycle chain. Neutral placeholder — never "No Conversation
    // Selected" under a highlighted sidebar row. Typically visible for
    // tens of ms; longer only when the old engine's stop is slow.
    ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
} else {
    EmptyConversationView()
}
```
The brief placeholder is an accepted behavior delta, listed in §E and observed in D3.2.

### Step 3 exit criteria
`swift build` green; GUI swap-torture and Cmd+Q checks pass (verification D3).

═══════════════════════════════════════════════════════════════════════════════
## STEP 4 — Field verification (no code)
═══════════════════════════════════════════════════════════════════════════════
See D4. Success = zero `tick consumer lag` / `EVENT LOOP STALL` lines in a real occluded-window
session; sends fire on pauses hands-off; UI may lag while occluded and catch up on focus (cosmetic,
expected).

═══════════════════════════════════════════════════════════════════════════════
## STEP 5 — Cleanup (EventLoopWaker gating)
═══════════════════════════════════════════════════════════════════════════════

Phase A (gate off, keep code):
1. `AppModel.swift` — insert above `private let waker = EventLoopWaker()`:
   ```swift
   /// The engine no longer lives on the MainActor, so the waker no longer
   /// protects anything engine-side; it only smooths UI drains. Gated off
   /// for field verification — delete it (and this flag) if the engine
   /// stays perfect. See ACTOR-REFACTOR-PLAN.md step 5.
   private static let wakerEnabled = false
   ```
   In `start()`: wrap the two waker lines —
   `if Self.wakerEnabled { waker.onStats = { … }; waker.start() }`. (The `waker.stop()` calls
   elsewhere are harmless no-ops; leave them.)
2. Re-run the step-4 field session. Engine metrics must stay clean (UI staleness while occluded is
   in-budget).

Phase B (verified-good ⇒ delete). Items 1–3 first, item 4 LAST — the `noteExternal(line)` call
site lives inside the multi-line `waker.onStats = { … }` closure, so deleting the engine method
before completing item 2 is a mid-step compile error (review B2):
1. Delete `Sources/SpeechChatApp/EventLoopWaker.swift`.
2. `AppModel.swift`: delete `wakerEnabled`, the `waker` property, the WHOLE multi-line
   `waker.onStats = { … }` statement (not just lines containing `waker.` — that leaves a dangling
   `Task {…} }` fragment), every other statement whose receiver is `waker` (whole statements),
   and `func noteWakerReceived()`.
3. `ChatView.swift`: in `installKeyMonitor`, change the matching mask back to `[.keyDown, .keyUp]`
   and delete the whole `if event.type == .applicationDefined { … }` block (waker delivery proof +
   needsDisplay kick).
4. (Only after 2 is fully applied.) `ChatEngine.swift`: delete `noteExternal`, the `.appNote`
   event case, and its `logEvent`/`handle` arms (their only caller was the waker) — delete,
   matching the plan ("the delivery-counter plumbing can go with it").
5. Update `docs/BUNDLING.md` and `docs/DEBUGGING-HANDOFF.md` (remove waker operational notes; add a
   line that the actor refactor superseded it).
6. `swift build`, one more CLI run + GUI smoke.

---

# C. HAZARD LEDGER

Every MUST-HOP/verdict, guard, and coalescing hazard from the recon reports, with its resolution
and location. (recon-isolation returned exactly one MUST HOP and zero UNCERTAIN.)

| # | Source | Hazard | Resolution | Where |
|---|---|---|---|---|
| L1 | isolation #16 (the only MUST HOP TO MAIN) | `@Published`×5 + ObservableObject cannot live on a background actor | Strip all publishing from the engine; `UISnapshot` via `.bufferingNewest(1)` stream → `EngineViewModel` on the MainActor; not one `@Published` left behind | Steps 1c/2a; §A.1/§A.3 |
| L2 | isolation #9 | Earcons/NSSound off-main | **No hop** — compile-proven nonisolated; `.sent` must keep working while the MainActor is frozen (it's the "I heard you" cue). Do not "fix" | No edit; note in step 2a.9 |
| L3 | isolation caveat 1 | AVAudioEngine graph mutation must stay serialized | All graph mutation (startPipeline, handleAudioConfigChange, stopInternal) remains actor-isolated; nothing else touches `audio` | Step 2a (no extra edit) |
| L4 | isolation caveat 3 / reentrancy G5 | Event-loop task must inherit actor isolation; `[weak self]` closure on an instance actor is nonisolated | Actor-isolated `run(events:generation:)` + `Task { await self.run(…) }` at end of startPipeline; per-event guard unchanged | Step 2a.7 |
| G1 | reentrancy | Nonisolated control funcs can't read actor-isolated `eventBuilder` | `LockedBox<AsyncStream<Event>.Continuation?>` — nonisolated `let`, set in startPipeline, cleared in stopInternal; yield-after-finish is a no-op | §A.2; step 2a.3/2a.4 |
| G2 | reentrancy / observation | `handle()` must never gain an await (atomicity + no MainActor re-coupling) | Snapshot publication is `snapshotOut.yield(...)` inside `flushSnapshotIfDirty()`; convention documented in the defer comment | Step 1c.7 |
| G3 | reentrancy | `stop()`/`stopInternal` must stay await-free; callers need post-stop truth | `stop() -> EngineFinalState` computed before teardown; stopInternal untouched (all-sync teardown APIs) | Step 2a.6 |
| G4 / H6 | reentrancy / observation | `restorePendingSpeech` as an Event is silently dropped pre-start (nil continuation) | Becomes the `restoredPendingSpeech:` init parameter; method deleted; `normalizePending` shares the trim semantics with the seed | Step 1c.3/1c.5 |
| G6 / H10 | reentrancy / observation §5.4 | Async stop + sync AppModel = two live mic taps / resurrection under rapid double-swap | FIFO `lifecycleChain` (fast-bounded ops only — `beginStart`, never whole `start()`; review P2) + `swapEpoch` bumped synchronously + instance capture + epoch re-check before any construction; restart intent via `desiredRunning` re-read at op time (review P3/F1); `carriedSpeech` preserves speech across supersession and is drained by select/delete (review F2/P5) | Step 3a |
| G7 | reentrancy §3 | `applicationWillTerminate` cannot await the engine | `applicationShouldTerminate` → `.terminateLater`, sync `flushStoreNow`+`stopAncillary` first, then TWO independent unstructured racer tasks (shutdown vs 3s sleep) to a single-shot `replyOnce` — never a task group (implicit await of the uncancellable child would hang the reply; review P1); `isTerminating` + chain-growth drain loop close the mid-flight-swap race (review F9); one-line willTerminate flush kept | Step 3b |
| G8 | reentrancy | A dying engine's late snapshot repainting the new conversation | Per-engine VM (`make()` pairs them); `engine`/`viewModel` published together; old VM simply stops receiving when its engine deallocates; sinks cancelled in the sync swap phase | Steps 1d, 3a |
| H1 | observation | CLI post-start/pre-teardown failure checks against the mirror race → exit 0 on failure | Both `Chat.swift` status checks read `await engine.status` (the actor), never the VM | Step 2b.1/2b.2 |
| H2 | observation | Snapshot stream finished by stopInternal ⇒ terminal `.failed` never delivered ⇒ CLI hangs on quitEvents | Stream + continuation created in `init`, finished ONLY by the explicit `deinit { snapshotOut.finish() }` (continuation release alone does NOT finish an AsyncStream — verified; review B1); pump not in `tasks`; stopInternal untouched w.r.t. it | Step 1c.3; §A.4 |
| H3 | observation | `dropFirst()` must swallow only the seeded `.idle` replay | VM seeded `.idle` at construction; CLI binds all three sinks BEFORE `await engine.start()` (order preserved verbatim); GUI binds inside the same MainActor stretch as `make()` | Steps 1g, 3a bodies |
| H4 | observation §1.7 | Coalesced snapshot carrying assistant growth + fresh partial corrupts CLI output if applied partial-first | `apply(_:)` assigns `status` → `transcript` → `partialText` → … with a DO-NOT-REORDER comment | §A.1 `apply` |
| H5 | observation §1.4/1.5/5.3 | Swap reads of pendingSpeech/sessionID/transcript-tail from the mirror lose the last drain (silent fresh claude session, lost words) | `EngineFinalState` from `stop()` (field-capture order per review P4/F3) consumed inside the FIFO op: `settleConversation`, `resumeSessionID = final?.claudeSessionID ?? convo.claudeSessionID`, `restoredPendingSpeech` from final; restart decision = `desiredRunning` (last gesture, re-read at op time) with a `.failed`-final veto — closes the coalesced-away-`.failed` hazard AND supersession/Stop-ordering (review P3/F1) | Step 3a.5/3a.6 |
| H7 | observation | `didSet` on the transcript array forces a COW copy per token delta | `TranscriptLog` has no observer; revisions bumped inside mutators; engine-side dirty detection via `revision != lastPublishedRevision` in `flushSnapshotIfDirty` | §A.1; step 1c |
| H8 | observation | Emit appended after the switch is skipped by ~18 early returns | `defer { flushSnapshotIfDirty() }` first statement of `handle` | Step 1c.7 |
| H9 | observation §2 | VM created empty ⇒ restored conversation renders blank + first tick re-fires the store sink and bumps `updatedAt` on mere selection | Seeded VM (same normalization, same zero revisions via `seedSnapshot`) + revision-guarded `apply`; `isRestoring` pattern preserved unchanged | §A.1; step 1c.4 |
| N1 | callsites #2 / observation §1.6 | `handleSpaceKey` (sync NSEvent monitor) can't await actor status | Reads `model.viewModel!.status` mirror; staleness window documented in code (worst case: a press yields into a cleared continuation → no-op). WIDER than the Space key alone (review F5): for the whole applyToSelectedChat stop+construct window the old stopped pair stays published, so ANY control gesture (Space, Send Now, typed send — `sendTyped` still clears the draft) silently no-ops and the status capsule shows the old terminal frame. Delta vs today is only the added stop+construct stretch (gestures during the new engine's startup were dropped identically today); probed in D3.6 | Step 1e.3; step 3a.5 |
| N2 | callsites #5 | `noteExternal` touches actor-isolated log handle | `nonisolated` yield of `.appNote`; handler logs on the actor; not-running lines dropped (parity with today's nil-handle no-op); stale "MainActor only" doc comment rewritten | Step 2a.5 |
| N3 | callsites #10/#11 | Every construction site needs a paired, seeded VM; `engine`/`viewModel` must swap atomically | `ChatEngine.make(...)` is the only construction path (3 AppModel sites + 1 CLI site); pair assigned in one synchronous stretch everywhere | Steps 1d, 1g, 3a |
| N4 | observation §2.3 | Seed/init divergence on `isComplete` normalization or pending-speech trimming | `normalizeRestored` / `normalizePending` shared by engine init and `seedSnapshot`; single source of truth | Step 1c.4 |
| N5 | reentrancy §2 | `stop()` on a never-started engine must be a cheap no-op that still returns restored pending speech | It is: `running == false` skips stopInternal; `pendingSpeechText` reads `finals` set by init — no edit needed, listed so nobody "optimizes" the early return differently | — |
| N6 | observation §3.1 | Naive per-event emission = 16 snapshots/s at idle, full ChatView invalidation each | Dirty-flag gating (didSet on 4 scalars + revision check for transcript): 0/s at idle; `.claudeDelta` rate uncapped by design (buffering coalesces); VM equality guards stop equal-value republish | §A.3; §A.1 |
| R1 | review B1 | Continuation release does NOT finish an AsyncStream: dead engine's stream parks its consumer forever, pins last snapshot | Explicit `deinit { snapshotOut.finish() }`; VM's deinit-cancel kept as the independent second path | Step 1c.3; §A.1 |
| R2 | review P1 | `withTaskGroup` deadline illusory: closure exit implicitly awaits the uncancellable shutdown child → Cmd+Q hangs in exactly the wedged case | Two independent unstructured racers + MainActor-serialized single-shot `replyOnce`; loser abandoned, process exit reclaims it | Step 3b |
| R3 | review P2 | Whole-`start()` chain op wedges the FIFO at the mic-permission dialog / model download: Stop dead, switches stuck, hot mic | `beginStart()` = fast actor-side commit + engine-owned fire-and-forget pipeline task (today's shape, ordered); chain ops are fast-bounded by rule; CLI keeps full-await `start()` for H1 | Step 3a-0; 3a.2 |
| R4 | review P3/F1 | Restart decision from `final.status` loses history across supersession (running conv ends stopped) and from gesture-time mirror loses queued Stops (Apply-then-Stop ends running) | `desiredRunning`: last-gesture intent written sync at gesture time, re-read at op execution, `.failed`-final veto; converges every interleaving on the last gesture | Step 3a.1/3a.2/3a.3/3a.5 |
| R5 | review P4/F3 | `final.transcript` captured before stopInternal's markAssistantTurnComplete ⇒ settle persists isComplete=false + spurious updatedAt on every plain Stop | stop() field-capture split: status/pendingSpeech before stopInternal, transcript/sessionID after | Step 2a.6 |
| R6 | review F2/P5 | `carriedSpeech` outliving its selection: silent loss of the unsent-words notice now, haunted auto-send hours later | select()/delete() drain the stash into the `[unsent speech: …]` notice path; select never seeds `restoredPendingSpeech`; single-slot stash bounded | Step 3a.6/3a.7 |
| R7 | review F9 | Quit racing a mid-flight swap: chain grows during the drain; a wasRunning restart could launch subprocesses at exit | `isTerminating` gates construction and auto-restart; `chainGeneration` drain loop awaits until the chain stops growing; 3s deadline still caps | Step 3a.4 |

---

# D. VERIFICATION

Shared facts: the flight recorder `~/Library/Application Support/SpeechChat/engine-debug.log` is
**shared** by every engine in every process (CLI and the user's bundled app append to the same
file), delimited per session by `=== engine start …` / `=== engine stop`. It rotates (deletes) at
>2MB on engine start. Always attribute lines to YOUR run: note the byte offset before starting
(`LOG=~/Library/"Application Support"/SpeechChat/engine-debug.log; OFF=$(stat -f%z "$LOG")`), then
inspect only `tail -c +$((OFF+1)) "$LOG"`. **Do not run mic-driven tests while the user's app
session is live** (shared mic + interleaved log sessions).

Helper — CLI output normalizer (the VM's equality guards legitimately drop *redundant identical*
partial-line repaints; terminal-visible content must be identical, raw bytes may differ only in
those repeats). Save as `scratchpad/normalize_cli.py`:
```python
import sys
# Simulate CR + ESC[2K line discipline: what a terminal would actually display.
out = []
for line in sys.stdin.buffer.read().decode(errors="replace").split("\n"):
    disp = ""
    for seg in line.split("\r"):
        seg = seg.replace("\x1b[2K", "")
        if seg:
            disp = seg          # each CR segment overwrites the line
    out.append(disp)
print("\n".join(out))
```

## D1 — after step 1 (behavior identical, engine still MainActor)

1. `swift build` → last line `Build complete!` (both before and after; treat any warning delta as
   suspect).
2. Baseline BEFORE starting step 1 (on clean `actor-refactor` HEAD), capture reference output:
   ```
   swift build
   .build/debug/speechtest speak "The quick brown fox jumps over the lazy dog" --out /tmp/sample.wav
   OFF=$(stat -f%z ~/Library/"Application Support"/SpeechChat/engine-debug.log)
   ( { sleep 40; printf '\n'; } | .build/debug/speechtest chat --aec off > /tmp/before.txt 2>&1 & ); sleep 6 && afplay /tmp/sample.wav && sleep 36
   ```
   After step 1, repeat into `/tmp/after1.txt`.
3. Compare: `python3 scratchpad/normalize_cli.py < /tmp/before.txt > /tmp/b.n; python3 scratchpad/normalize_cli.py < /tmp/after1.txt > /tmp/a.n; diff /tmp/b.n /tmp/a.n`
   → expected: identical **structure** — same `chat ready…`/mode banner lines, a `you:` line whose
   text is the recognized sample, a `claude:` reply line, `\nbye`. (Reply TEXT differs run to run —
   claude is nondeterministic; compare line kinds/prefixes and the you: content, not the reply
   prose. If a byte-exact check is wanted, compare only lines matching `^(chat ready|speak when|mic mode|you:|bye$)`.)
4. Flight recorder for your session slice: must contain `=== engine start` … `SEND …` …
   `=== engine stop`, and `grep -c "tick consumer lag\|EVENT LOOP STALL"` on the slice → `0`
   (headless CLI never stalled historically — a nonzero here means step 1 broke something).
5. GUI smoke: `swift run SpeechChatApp` (or `./make-app.sh`): restored conversation renders
   immediately on launch (H9 — a blank transcript here means the seed is wrong); Start → speak →
   send fires; transcript + partial line update; sidebar does NOT reorder on mere selection
   (select a non-newest conversation, confirm order unchanged — the `updatedAt` guard).

## D2 — after step 2 (the flip)

1. `swift build` → `Build complete!`.
2. CLI open-mic run: exactly the D1 recipe → same expected output; **additionally** the session
   slice must show `0` occurrences of `tick consumer lag` and `EVENT LOOP STALL`.
3. CLI toggle-mode run (exercises gated flush + the nonisolated control path):
   ```
   OFF=$(stat -f%z "$LOG")
   ( { sleep 4; printf ' '; sleep 8; printf ' '; sleep 20; printf '\n'; } | .build/debug/speechtest chat --mic toggle --aec off > /tmp/after2t.txt 2>&1 & ); sleep 6 && afplay /tmp/sample.wav && sleep 30
   ```
   Expected in the log slice: `key  micToggle`, `mic OPEN (toggle)`, `mic CLOSED — waiting for the
   recognizer tail, then send`, `gated flush [...]`, `SEND …` — i.e. the gated pipeline works
   end-to-end through the nonisolated → LockedBox → actor path.
4. Failure path (H1): `.build/debug/speechtest chat --workspace /nonexistent_dir_xyz` (or
   temporarily rename the `claude` binary) → must exit NON-zero with the failure on stderr, not
   print "chat ready"+"bye"/exit 0. Restore afterwards.
5. Interrupt-during-speech CLI check (nonisolated sendNow): during a long reply press Space —
   log shows `key  forceSend` immediately (delivery is not queued behind the actor).
6. Earcons audible check — EXPLICIT pass/fail (review F8): `.sent` audibly plays at each SEND in
   these runs. NSSound now fires from the cooperative pool; the compile probe proved it builds,
   only this run proves it plays. If silent, that is a real finding — do NOT "fix" by hopping to
   main (L2: `.sent` must sound while the MainActor is frozen); escalate instead.

Grep caveats for D2 and D4 (review notes): (a) a mid-session audio-device change runs a
synchronous `audio.start()` inside `handle()` and can legitimately print ONE `tick consumer lag`
line — same as today; a device change during the run is the only excusable source. (b) Post-step-2
slices drop `app waker:` lines during the starting window and stamp the rest at handling time
(§0 deviation 3) — not a regression.

## D3 — after step 3 (AppModel flows + termination)

All in the bundled app: `./make-app.sh` (it quits the running instance; verify process freshness
with `ps -o lstart -p $(pgrep -x SpeechChat)` vs your build time — historical trap).
1. Swap torture: Start a conversation in open mic, begin speaking, and mid-utterance flip the
   model picker, then the capability picker, then mic mode, as fast as possible. Expected:
   - app never has two live engines: log slice shows strictly alternating
     `=== engine start` / `=== engine stop` (never two starts without a stop between);
   - `pgrep -fl tts_worker | wc -l` ≤ 1 once settled (transient overlap of a dying process is OK
     for <1s); same for `pgrep -fl "claude -p"` minus the user's own terminals;
   - the words spoken before the first flip appear on the preview line of the final engine
     (carried speech survived the multi-swap) — send them and confirm claude receives the full
     utterance;
   - conversation context survives: ask "what did I just tell you?" — the resumed session
     remembers (session id was not lost to mirror staleness).
2. Rapid conversation switching: create 3 conversations, click between them rapidly while one is
   running. Expected: no crash, at most one running engine (log), unsent speech from the running
   one lands as a `[unsent speech: …]` notice in ITS conversation, and each selected conversation
   renders its own transcript — never a flash of another conversation's turns; a brief neutral
   spinner during the switch is the expected new placeholder (review F4), never the
   "No Conversation Selected" empty state while a sidebar row is highlighted.
3. Termination: start a conversation (subprocesses live), Cmd+Q. Expected: app exits within ~3.5s;
   log slice ends with `=== engine stop` (a quit landing mid-swap may legitimately end with a
   settle after it — no fresh `=== engine start` may follow, that would mean the isTerminating
   gate failed); `pgrep -fl tts_worker` empty within a few seconds; `conversations.json` contains
   the final transcript (open it: last turns present). Press Cmd+Q twice fast: still exactly one
   clean exit (no double-reply crash). MANDATORY (review B3): "app exits but tts_worker survives"
   means the SwiftUI adaptor did not forward `applicationShouldTerminate` — stop and rethink 3b,
   do not proceed to step 4.
4. Stop button: press Stop mid-reply → status Idle, subprocesses exit, pressing Start again works
   (chain did not wedge). Also: NO spurious sidebar reorder from a plain Stop (the settle guard —
   review P4).
5. Space key across swaps (field-bug regression): toggle mode, use Space, switch mic mode
   ptt→toggle via picker, Space must still drive the mic (monitor resolves the live engine/VM
   through `model`).
6. Stop-mid-swap gesture order (review P3): with a conversation running, flip the model picker and
   IMMEDIATELY press Stop (inside ~200ms). Expected: replacement engine is built, configured, and
   IDLE — mic dead, no subprocess restart. Then: flip a picker twice fast mid-utterance with no
   Stop (review F1) — the final replacement engine must be RUNNING and keep the spoken words.
7. Chain-wedge probe (review P2): `tccutil reset Microphone <bundle-id>`, launch, press Start —
   the permission dialog appears. While it is UNANSWERED: press Stop, switch conversations, press
   Start again. Every gesture must respond immediately (no dead Stop button, no permanently empty
   detail pane). Then answer the dialog; the app must settle consistent with the last gesture.
8. Gesture-into-dying-engine probe (review F5): flip the model picker and hit Space / Send Now
   within ~100ms. Expected: the press is either honored by the new engine or visibly moot (status
   shows the swap settling) — never a crash, never a half-applied send.

## D4 — field verification (step 4)

1. One headless CLI run per mode (D2 recipes 2–3).
2. The historical trigger, bundled: `./make-app.sh`, start an open-mic conversation, then fully
   OCCLUDE the window behind another app and keep talking with pauses for several minutes;
   optionally add CPU load. Then:
   ```
   tail -c +$((OFF+1)) "$LOG" | grep -c "tick consumer lag"     # expect 0
   tail -c +$((OFF+1)) "$LOG" | grep -c "EVENT LOOP STALL"      # expect 0
   tail -c +$((OFF+1)) "$LOG" | grep "endpoint fire" | head     # sends fired hands-off while occluded
   ```
   The transcript VIEW may lag while occluded and must catch up the moment the window is
   revealed — cosmetic, in-budget. Sends/replies/audio must have continued throughout.
3. Only after a clean field session proceed to step 5; repeat this same session shape after
   phase A (waker gated off) and once more after phase B (waker deleted).

---

# E. BEHAVIOR-PRESERVATION CHECKLIST

| Behavior | Must hold | How to check |
|---|---|---|
| CLI rendering | Terminal-visible output identical to pre-refactor: deferred `you:` lines printed right before the reply's first output, streaming `claude:` growth on one line, `[tool…]` markers inline, notices on their own lines, `\r`-rewritten partial line. Raw bytes may differ ONLY by dropped redundant repaints of an identical partial line (VM equality guard) — after `normalize_cli.py`, structure identical | D1.3 / D2.2 |
| Endpointing timing | `endpoint fire [tIdle=… vIdle=… via=…]` values statistically unchanged (pauseSeconds untouched); no new `endpoint hold` reasons; calibration lines (`CALIBRATE thr=…`) appear as before | Compare log slices from D1 baseline vs D2/D4 runs |
| Gated-mode flush | All four flush reasons still reachable (`tail settled` / `pre-settled` / `recognizer quiet` / `ceiling`); toggle close → exactly one `SEND` with the full tail; reopen cancels a pending flush | D2.3; GUI toggle session |
| Store save semantics | Debounced ~1s writes during streaming; selection does NOT bump `updatedAt`/reorder the sidebar (isRestoring + seeded VM + revision guard); title derived from first user turn; final state settled on stop/swap/quit **without** spurious `updatedAt` bumps when nothing changed (settleConversation's change guard) | D1.5; D3.2/D3.3; watch `conversations.json` mtime while idle-selected |
| Transcript withdrawal on continuation | Resume speech within `newThoughtSeconds` before any reply audio finishes → `CONTINUE` in log, user+partial-assistant bubbles removed in GUI, merged utterance re-sent once; CLI: no stranded output beyond today's documented stale-`you:` artifact (a fully-coalesced add+remove now prints nothing — a strict improvement, accepted) | GUI: interrupt yourself mid-reply-synthesis; grep `CONTINUE` |
| Earcons | `.sent` plays at every SEND, `.failure` on failAndStop, `.recovered` after audio-config recovery — including while the window is occluded / MainActor starved (they run on the actor, never hopped to main) | D4.2 occluded session, audible check |
| Key monitor across engine swaps | Space drives the mic after any number of mic-mode/engine swaps (monitor closure resolves `model.engine`/`model.viewModel` at event time, never a captured instance) | D3.5 |
| Session continuity across swaps | `claudeSessionID` never silently dropped by a swap (resume from `EngineFinalState` first); "what did I just say?" answered correctly after a picker flip mid-conversation | D3.1 |
| Unsent-speech preservation | Config swap: words survive into the new engine's preview line (even across superseded rapid swaps, via `carriedSpeech`); conversation switch: words preserved as `[unsent speech: …]` notice in the OLD conversation, appended AFTER the final-transcript settle | D3.1 / D3.2 |
| CLI failure exit | Failed start → non-zero exit + message on stderr (never "chat ready"/exit 0); engine `.failed` mid-run → quit path with `printFinalSegment(failure)` | D2.4 |
| Mic gate ground truth | `micGate` (audio-thread lock) remains the only gate; `micOpen` staleness in the VM can never leak audio — verify gated mode: close mic, speak, nothing transcribes (`stt` lines absent while closed) | GUI ptt session + log |
| Dedup/backchannel/interrupt-ack | `backchannel ignored`, `gated tail duplicate dropped`, `interrupt ack consumed` lines still appear in equivalent situations; `pendingInterruptAcks` behavior untouched (no code in those paths changed) | Log slice review across D2–D4 sessions |
| App termination | Cmd+Q from a live conversation: subprocesses shut down, store flushed, exit ≤ ~3.5s even if a stop wedges (deadline); double-Cmd+Q safe | D3.3 |
| Flight recorder | Regression metric literally: `tick consumer lag` + `EVENT LOOP STALL` count 0 in every post-step-2 session slice (one line excusable per mid-session audio-device change — same as today) | D2–D4 |

## E.2 Accepted behavior deltas (signed off — do not "fix", do not fail verification on them)

1. Stop button edge: `isRunning` flips back only when the `.idle` frame drains — a fast
   Stop-then-click-again calls `stop()` twice instead of toggling; the third click starts.
   *Superseded 2026-09-24 by natter#43 / ADR 0015: the second click now lands on a disabled
   "Stopping…" button and the engine is stopped once. Text above left as signed off.*
2. VM `status`/`micOpen` lag one MainActor drain everywhere (talk-button tint, status capsule).
   `micGate` — the audio-thread ground truth — is unaffected.
3. GUI/CLI streaming text becomes chunkier under load (coalescing); content identical.
4. A config swap on an engine that FAILED between gesture and op does not auto-restart the
   replacement (`.failed`-final veto on `desiredRunning`) — deliberate (H5/R4).
5. An empty `.claudeDelta` (or repeat markComplete) no longer fires the sink → no spurious
   `updatedAt` bump / debounced store write (F7) — strictly fewer writes.
6. Conversation switch shows a brief neutral spinner while the swap op runs (F4) — never the
   old conversation's turns, never "No Conversation Selected" under a highlighted row.
7. `noteExternal` lines during the STARTING window are dropped, and all lines are stamped at
   handling time (F6) — waker diagnostics only; the waker is deleted in step 5.
8. Gestures landing in the applyToSelectedChat stop+construct window silently no-op into the
   dying engine's cleared continuation (F5/N1) — bounded by the window; probed in D3.8.
9. Rapid lifecycle gestures converge on the LAST gesture's intent; intermediate states may be
   skipped entirely (a Start immediately followed by Stop may never start the pipeline at all).

---

# F. REVIEW DISPOSITION

Every problem raised by the three adversarial reviews (critique-concurrency, critique-behavior,
critique-buildability), with its verdict. 19 raised: 18 FIXED, 1 DEFERRED-TO-IMPLEMENTATION,
0 rejected. Where a reviewer proposed a specific mechanism, "fixed differently" names the
mechanism actually adopted and why.

| # | Raised by | Problem (one line) | Verdict | Resolution |
|---|---|---|---|---|
| P1 | concurrency | `withTaskGroup` termination deadline hangs forever on a wedged stop (implicit await of uncancellable child) | FIXED | Two independent unstructured racer tasks + single-shot `replyOnce`; loser abandoned (step 3b, R2) — adopted the reviewer's correction verbatim |
| P2 | concurrency | FIFO chain wedges unboundedly behind whole-`start()` (permission dialog / model download): Stop dead, switches stuck, hot mic | FIXED | `beginStart()` split: chain awaits only the synchronous commit; pipeline runs in an engine-owned fire-and-forget task (today's shape); catch-sets-`.failed` moved into `runStartPipeline`; CLI keeps full-await `start()` for H1 (step 3a-0, R3) |
| P3 | concurrency | Apply-then-Stop gesture order ends with the engine RUNNING (auto-restart op enqueues after the stop op) | FIXED (differently) | Not the proposed `startSuppressEpoch` — its op-time capture mis-orders the auto-restart case (capture after the bump passes the guard). `desiredRunning` last-gesture intent, written sync at gesture time and re-read at op execution, orders every interleaving including this one (R4); D3.6 probes it |
| P4 | concurrency | `EngineFinalState.transcript` captured before `markAssistantTurnComplete` → settle persists isComplete=false + spurious updatedAt on plain Stop | FIXED | stop() field-capture split (status/pendingSpeech pre-, transcript/sessionID post-stopInternal), per the reviewer's code; verified against stopInternal's clear-list (step 2a.6, R5) |
| P5 | concurrency | `carriedSpeech` unbounded retention: stale words resurface much later | FIXED (differently) | Not a timestamp expiry — drain-on-selection-change: select()/delete() consume the stash into the notice path, so it cannot outlive the selection burst that produced it (R6) |
| P6 | concurrency | stop() leaves sinks bound; settle-vs-sink write order unspecified | FIXED | Invariant stated in stop()'s op comment: sinks stay bound deliberately; content-idempotence holds BY the P4 fix, not by accident |
| F1 | behavior | Superseded swap loses `wasRunning`: rapid picker flips on a running conversation end STOPPED | FIXED (differently) | Not a carried-running stash (its epoch bookkeeping re-opens the Stop-ordering hole) — `desiredRunning` survives supersession by construction since it is not derived from any per-op observation (R4); D3.6 probes both halves |
| F2 | behavior | carriedSpeech limbo: notice silently lost on select-away; haunted auto-send on re-selection | FIXED | select()/delete() drain the stash into `[unsent speech: …]` (both select branches); select constructs with `restoredPendingSpeech: nil` — carried speech is a same-conversation swap mechanism only (R6) |
| F3 | behavior | Same defect as P4, traced to the store contradiction | FIXED | Same fix as P4 |
| F4 | behavior | select() flashes "No Conversation Selected" + unreachable pane during the swap op | FIXED | Neutral `ProgressView` placeholder when `selectedConversationID != nil && engine == nil` (step 3c); listed as accepted delta E.2.6; D3.2 observes it. Sync-construction (reviewer's option c) rejected: it would seed the re-selected conversation from a not-yet-settled record on rapid A→B→A, showing a transcript the store then contradicts |
| F5 | behavior | Whole apply stop+construct window: gestures silently no-op, status flashes stale — N1 understated it | FIXED (documented) | N1 widened to the full window; accepted delta E.2.8; new probe D3.8. Stronger fix out of scope (delta vs today is only the added stop+construct stretch) |
| F6 | behavior | noteExternal "identical to today" claim false: starting-window lines dropped, timestamps shift | FIXED (documented) | §0 deviation 3 rewritten with both deltas; D2/D4 grep caveat added; accepted delta E.2.7 (waker dies in step 5) |
| F7 | behavior | appendText empty-delta guard changes store-write cadence; "exactly reproduce" overstated | FIXED (documented) | 1c.10 note rewritten: text bit-identical, cadence strictly improved; accepted delta E.2.5 |
| F8 | behavior | Earcons on the cooperative pool proven only by compile probe | FIXED (verification) | D2.6: explicit audible pass/fail line; escalation path stated (no main-hop allowed — L2) |
| F9 | behavior | Termination races a mid-flight swap: chain grows during the single await; restart at exit | FIXED | `isTerminating` gates construction + auto-restart; `chainGeneration` drain loop; D3.3 wording covers the mid-swap quit slice (R7) |
| F10 | behavior | Accepted-in-budget deltas never listed for sign-off | FIXED | §E.2 added, including the reviewer's four items |
| B1 | buildability | Continuation release does NOT finish an AsyncStream — "engine deinit ends the stream" is empirically false; consumers park forever | FIXED | Explicit `deinit { snapshotOut.finish() }` (verified to compile in both class and actor form and to flip the reviewer's smoke test from hang to pass); §A.1/§A.4/H2 rewritten to name the real mechanism (R1) |
| B2 | buildability | Step 5 Phase B literal execution breaks (multi-line waker statement; item order) | FIXED | Phase B rewritten: whole-statement deletion, item 4 explicitly ordered after item 2 |
| B3 | buildability | `@NSApplicationDelegateAdaptor` forwarding of `applicationShouldTerminate`/`.terminateLater` unprovable by build | DEFERRED-TO-IMPLEMENTATION | Runtime-only verifiable; D3.3 made mandatory with the exact failure signature ("exits but tts_worker survives") and a stop-the-line instruction; degradation path (subprocess-EOF cleanup + willTerminate flush) documented in 3b |

Post-revision consistency check (performed after all fixes were applied):
- Step-1 call-site list (1d–1g) unchanged by the review and still matches the final
  EngineViewModel shape (§A.1 unchanged except the attach comment); the only step-1 code addition
  is the engine `deinit`, which touches no call site.
- Every ledger row (L*, G*, H*, N*, R*) now names a resolution present in the final step bodies;
  H5/G6/G7/N1/H2 were rewritten to match.
- Steps still compile independently: steps 1/2/5 were machine-verified by the buildability review
  (its copy at `scratchpad/buildcheck/` includes the B1 deinit fix); step 2's only post-review
  change is the stop() field reorder (same types, same anchors). Step 3's bodies changed most
  (beginStart split, desiredRunning, racer termination) and were NOT machine-built in their final
  form — they use only constructs the probes already verified (actor-isolated methods,
  `Task { await self.… }`, `if case` patterns, optional-chained actor calls), but the implementer
  must treat step 3's `swift build` as a real checkpoint, not a formality.

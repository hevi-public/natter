import Foundation

// EngineLifecycleCoordinator — the engine-lifecycle state machine that used to be
// nine private fields and four gesture handlers on `AppModel` (plan §3 PR 7.1).
//
// Why it lives in NatterClient and not in the app: the whole machine only ever needs
// three things from an engine — commit a start, stop it and read two facts off the
// final state — so it is expressible against the two protocols below without naming
// `ChatEngine`, `ChatConfig` or `EngineFinalState`. That buys a Swift 6 module with a
// real test target (`Tests/NatterClientTests`), where a fake engine with controllable
// `stop()` latency can pin the orderings that no GUI probe can reproduce on demand.
// The app half that CANNOT move — which conversation record a final state settles
// into, how a replacement engine is built, what the sidebar shows — stays on AppModel
// and is handed in as closures, called at the exact points the inline code called it.
//
// It is deliberately NOT a general task queue. Every method is one named user gesture
// with its own hazard semantics (a config swap carries unsent speech forward and may
// auto-restart; a selection change drains the speech into a notice and never
// restarts), and the ledger rows are attached to the gesture they constrain:
// G6/H10 (two live mic taps / resurrection under rapid double-swap), R3 (chain ops
// stay fast-bounded), R4 (restart intent is the last gesture, re-read at op time,
// with a `.failed` veto), R6 (`carriedSpeech` must not outlive its selection),
// R7 (quit racing a mid-flight swap) — `docs/archive/actor-refactor-spec.md` Part C.
//
// The whole thing shrinks to `shutdownForTermination` once the client subscribes to
// conversations instead of swapping engines (plan §1.4, §B.7).

// MARK: - What the coordinator needs from an engine

/// The two facts the lifecycle machine reads off a stopped engine's authoritative
/// final state. Everything else on it (transcript, session id) is the app's business
/// and reaches the app's own closures as the concrete type.
public protocol LifecycleFinalState: Sendable {
    /// The engine had ALREADY failed when it was stopped — it died on its own rather
    /// than being torn down. Vetoes the standing run intent, so a config tweak never
    /// resurrects it (H5's coalesced-`.failed` hazard; accepted delta E.2.4).
    var diedOnItsOwn: Bool { get }
    /// Recognized-but-unsent words that `stop()` destroyed. They live only in the
    /// engine, so they are harvested here or lost (R6).
    var unsentSpeech: String? { get }
}

/// An engine as the lifecycle chain sees it.
///
/// `beginStart` is the FAST-BOUNDED commit, never a whole pipeline startup: a chain
/// op that awaited the mic-permission dialog or an STT model download would wedge the
/// FIFO, and with it Stop and every conversation switch (R3, review P2).
public protocol LifecycleEngine: AnyObject, Sendable {
    associatedtype FinalState: LifecycleFinalState
    func beginStart() async
    func stop() async -> FinalState
}

// MARK: - The coordinator

/// Owns every engine start and stop in the app, in gesture order.
///
/// State it holds and nobody else may: the FIFO chain, the swap epoch, the user's
/// last run intent, the quit flag and the one-slot unsent-speech stash.
@MainActor
public final class EngineLifecycleCoordinator<Engine: LifecycleEngine> {
    public typealias Final = Engine.FinalState

    /// FIFO chain of engine lifecycle operations. EVERY engine start/stop in the app
    /// flows through this chain, so teardown of one engine strictly precedes startup
    /// of its successor even across rapid gestures. Ops must be fast-bounded (stop /
    /// beginStart / construct) — never a whole pipeline startup. (G6, review P2)
    private var lifecycleChain: Task<Void, Never>?
    /// Bumped by every enqueue; `shutdownForTermination` uses it to detect the chain
    /// growing while being drained. (review F9)
    private var chainGeneration = 0
    /// Bumped synchronously by every swap gesture; an op re-checks it before
    /// constructing anything, so a superseded swap can never build (or resurrect) an
    /// obsolete engine.
    private var swapEpoch = 0
    /// The user's last lifecycle intent, written SYNCHRONOUSLY at gesture time:
    /// Start → true; Stop, select, delete → false. Ops RE-READ it at execution time,
    /// so a queue of ops converges on the LAST gesture regardless of interleaving —
    /// the sole authority for whether a config swap auto-restarts its replacement.
    /// (review P3/F1)
    private var desiredRunning = false
    /// Quit in progress: no op may start or auto-restart an engine, and no superseded
    /// swap may construct one. (review F9)
    private var terminating = false
    /// Unsent speech harvested from a stopped engine whose replacement swap was
    /// superseded before construction — consumed by the next swap that builds an
    /// engine for the SAME conversation. It must never outlive the selection that
    /// produced it: `switchSelection`/`discard` drain it into the visible
    /// `[unsent speech: …]` notice path, or hour-old words could resurface on a later
    /// re-config and auto-send in open mic. (review F2/P5)
    private var carriedSpeech: (conversationID: UUID, text: String)?

    public init() {}

    /// Quit in progress. Read by the app so a Start gesture arriving after Cmd+Q does
    /// not even light up its side-cars (the waker, the AirPods stem).
    public var isTerminating: Bool { terminating }

    /// Enqueues an engine lifecycle op strictly after all previously enqueued ops.
    /// Called synchronously on the MainActor, so chain order == gesture order.
    private func enqueueLifecycle(_ op: @escaping @MainActor () async -> Void) {
        chainGeneration += 1
        let previous = lifecycleChain
        lifecycleChain = Task { @MainActor in
            await previous?.value
            await op()
        }
    }

    /// Reads the stash, but only for the conversation that produced it: carried speech
    /// is a SAME-conversation mechanism (R6/F2).
    private func peekCarriedSpeech(for id: UUID) -> String? {
        guard let carried = carriedSpeech, carried.conversationID == id else { return nil }
        return carried.text
    }

    /// Reads and clears it. Clearing is deferred until an engine has actually been
    /// built, so a build that finds no record to build for does not eat the words
    /// (it is the same "only where it is consumed" rule the inline code had, where
    /// `takeCarriedSpeech` was an argument to the construction itself).
    private func takeCarriedSpeech(for id: UUID) -> String? {
        let text = peekCarriedSpeech(for: id)
        if text != nil { carriedSpeech = nil }
        return text
    }

    // MARK: Start / stop

    /// Start gesture. Records the intent synchronously, then enqueues the commit.
    ///
    /// The engine reference is resolved INSIDE the op, at execution time: if a swap
    /// was enqueued between this gesture and this op running, FIFO order guarantees
    /// the swap already published its replacement, and we start the CURRENT engine —
    /// never a torn-down instance. `desiredRunning` is re-read then too: a Stop
    /// gesture landing after this Start but before the op runs must win
    /// (last-gesture intent). `beginStart`, not a whole start: the op must stay
    /// fast-bounded — the pipeline startup (permission dialog, model download) runs
    /// in an engine-owned task and never wedges the chain. (review P2/P3)
    public func start(engine resolveEngine: @escaping @MainActor () -> Engine?) {
        desiredRunning = true
        enqueueLifecycle { [weak self] in
            guard let self, self.desiredRunning, !self.terminating,
                  let engine = resolveEngine() else { return }
            await engine.beginStart()
        }
    }

    /// Stop gesture. The engine is captured HERE, at gesture time: this stops the
    /// instance the user was looking at, and a swap enqueued afterwards tears down
    /// whatever it published itself.
    ///
    /// `settle` receives the authoritative final read because the Combine mirror may
    /// be one drain behind (H5). Sinks stay BOUND across this op (unlike a swap): the
    /// engine survives and may be restarted, so cancelling would orphan future
    /// updates — safe because `stop()`'s field-capture order makes the final
    /// transcript identical to the mirror's terminal frame. (review P6)
    public func stop(_ engine: Engine?, settle: @escaping @MainActor (Final) -> Void) {
        desiredRunning = false   // gesture intent: any queued start op skips (review P3)
        guard let engine else { return }
        enqueueLifecycle {
            let final = await engine.stop()
            settle(final)
        }
    }

    // MARK: Same-conversation swap (config change)

    /// Stops the current engine and replaces it with one built from the new config,
    /// for the SAME conversation — the per-chat quick selectors and the settings
    /// sheet's Apply.
    ///
    /// `desiredRunning` is deliberately NOT touched: a config change preserves the
    /// current run intent (running stays running, stopped stays stopped); the op
    /// re-reads it at execution time.
    ///
    /// - Parameters:
    ///   - oldEngine: the engine to tear down, captured by the caller's synchronous
    ///     phase (it has already unpublished it).
    ///   - conversationID: the conversation both engines belong to.
    ///   - settle: writes the final state into that conversation's record. Runs
    ///     BEFORE anything else touches the record.
    ///   - build: constructs, publishes and binds the replacement; gets the final
    ///     state (the session id on it is fresher than the record's, H5) and the
    ///     carried speech for this conversation. Returns false when there is nothing
    ///     to build for — e.g. the record vanished — and then nothing is restarted.
    ///   - restart: the app's own Start gesture, replayed. Enqueues its op AFTER this
    ///     one, so FIFO still holds.
    public func reconfigure(
        stopping oldEngine: Engine?,
        conversation conversationID: UUID,
        settle: @escaping @MainActor (Final) -> Void,
        build: @escaping @MainActor (_ final: Final?, _ carriedSpeech: String?) -> Bool,
        restart: @escaping @MainActor () -> Void
    ) {
        swapEpoch += 1
        let myEpoch = swapEpoch
        // ---- ASYNC PHASE (FIFO; old teardown strictly before new startup) ----
        enqueueLifecycle { [weak self] in
            guard let self else { return }
            var final: Final?
            if let oldEngine { final = await oldEngine.stop() }
            if let final {
                settle(final)
                // Recognized-but-unsent speech lives only in the engine; stop()
                // destroyed it. Stash it BEFORE the supersession check so a follow-on
                // swap of this conversation still restores it (audit finding: a
                // mid-utterance settings tweak must not eat the user's words).
                if let pending = final.unsentSpeech {
                    self.carriedSpeech = (conversationID, pending)
                }
                // An engine that died on its own is never resurrected by a config
                // tweak: veto the standing intent. Written BEFORE the supersession
                // check so the veto also survives into a follow-on swap's restart
                // decision. A later explicit Start resets it. (H5's coalesced-.failed
                // hazard, closed without consulting the stale mirror.)
                if final.diedOnItsOwn { self.desiredRunning = false }
            }
            guard self.swapEpoch == myEpoch else { return }   // superseded: never build/start
            guard !self.terminating else { return }            // quitting: never construct (F9)
            guard build(final, self.peekCarriedSpeech(for: conversationID)) else { return }
            _ = self.takeCarriedSpeech(for: conversationID)   // consumed by a real construction
            // Restart decision = the user's LAST lifecycle gesture, re-read NOW (op
            // time): supersession cannot lose it (review F1 — a superseded op's
            // final.status knowledge dies with it, but the intent doesn't), an
            // intervening Stop press wins over an earlier Apply (review P3), and the
            // .failed veto above already excluded a self-died engine. The app's Start
            // re-checks the intent in its own op too, so even a Stop landing between
            // here and that op's execution is honored.
            if self.desiredRunning { restart() }
        }
    }

    // MARK: Selection change

    /// Discards the selected conversation's engine and builds one for another
    /// conversation (or for none, when the selection is cleared).
    ///
    /// - Parameters:
    ///   - oldEngine: the outgoing engine, captured by the caller's synchronous phase.
    ///   - oldID: the conversation it belonged to, if any.
    ///   - newID: the conversation to build for, or nil when the selection is cleared.
    ///   - settle: writes the outgoing final state into the OLD conversation's record.
    ///   - drainUnsentSpeech: surfaces unsent words in the conversation they belong
    ///     to. Both sources are passed, oldest first: the stash (a superseded swap's
    ///     harvest) and the engine's own final words. In practice at most one is
    ///     non-nil. Draining here is what keeps `carriedSpeech` from outliving its
    ///     selection. (F2/P5)
    ///   - build: constructs, publishes and binds the new engine. It is NOT given any
    ///     carried speech: a selection change surfaces unsent words as a notice in the
    ///     conversation they belong to — never silently re-arms them for auto-send on
    ///     a later re-selection. (F2)
    public func switchSelection(
        stopping oldEngine: Engine?,
        from oldID: UUID?,
        to newID: UUID?,
        settle: @escaping @MainActor (UUID, Final) -> Void,
        drainUnsentSpeech: @escaping @MainActor (_ conversationID: UUID, _ carried: String?, _ pending: String?) -> Void,
        build: @escaping @MainActor (UUID) -> Void
    ) {
        swapEpoch += 1
        let myEpoch = swapEpoch
        desiredRunning = false   // a fresh selection never auto-starts (parity with today)
        enqueueLifecycle { [weak self] in
            // Stop FIRST, unconditionally — never gated on self/oldID, or a nil guard
            // could leak a running engine.
            var final: Final?
            if let oldEngine { final = await oldEngine.stop() }
            guard let self else { return }
            if let oldID {
                if let final {
                    // Settle FIRST, then the notices — the settle writes the final
                    // transcript wholesale and would clobber a notice appended before
                    // it (the exact ordering bug the old sink-cancel comment guarded).
                    settle(oldID, final)
                }
                drainUnsentSpeech(oldID, self.takeCarriedSpeech(for: oldID), final?.unsentSpeech)
            }
            guard let newID else { return }
            guard self.swapEpoch == myEpoch, !self.terminating else { return }
            build(newID)
        }
    }

    // MARK: Delete

    /// The selected conversation's record is going away: stop its engine, nothing to
    /// settle, and the carried stash for it dies with it.
    ///
    /// (F2/P5. A still-queued superseded op can re-stash for the dead UUID
    /// afterwards; that single-slot entry is unreachable garbage — UUIDs are never
    /// reused — and is overwritten by the next stash. Ignore.)
    public func discard(_ oldEngine: Engine?, conversationID: UUID) {
        swapEpoch += 1
        desiredRunning = false
        _ = takeCarriedSpeech(for: conversationID)
        enqueueLifecycle { _ = await oldEngine?.stop() }
    }

    // MARK: Termination

    /// Terminal engine shutdown: joins the FIFO chain (so an in-flight swap finishes
    /// its teardown first), stops the live engine, settles its final state into the
    /// store record, then drains the whole chain. (G7)
    public func shutdownForTermination(
        stopping engine: Engine?,
        settle: @escaping @MainActor (Final) -> Void
    ) async {
        terminating = true      // no op may start/auto-restart/construct from here on (F9)
        desiredRunning = false
        if let engine {
            enqueueLifecycle {
                let final = await engine.stop()
                settle(final)
            }
        }
        await drainChain()
    }

    /// An op already executing while we drain may enqueue further ops (a mid-flight
    /// swap's stop/settle). Auto-restart is gated off by `terminating`, so the chain
    /// quiesces — drain until it stops growing rather than awaiting one stale head.
    /// (review F9)
    private func drainChain() async {
        while true {
            let observed = chainGeneration
            await lifecycleChain?.value
            if chainGeneration == observed { break }
        }
    }

    /// Test seam: await the chain exactly as termination does, without declaring
    /// termination. The product always drains through `shutdownForTermination`.
    func quiesceForTesting() async {
        await drainChain()
    }

    /// Test seam: the run intent a queued op would re-read.
    var runIntentForTesting: Bool { desiredRunning }

    /// Test seam: words stranded by a superseded swap, still waiting for a successor.
    var carriedSpeechForTesting: (conversationID: UUID, text: String)? { carriedSpeech }
}

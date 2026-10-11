import Combine
import Foundation
import NatterProtocol
import NatterSupport

// ConversationViewModel — today's `EngineViewModel`, moved verbatim from
// `SpeechChatCore/UIBridge.swift` (lines 125–365 at commit d226fd5) in PR 6.2
// (plan §1.1, §B.7: "same field order rule (H4), same per-field equality
// guards, same `drainLatest` rescue reading a `Mutex<ClientViewState?>` box").
//
// What changed: the name, `UISnapshot` → `ClientViewState`, and four members
// that were `internal` became `public` because the thing that drives them is now
// in another module (`attach`, `apply`, `ApplySource`, `diagnostics`).
// `SpeechChatCore` kept `public typealias EngineViewModel =
// ConversationViewModel`.
//
// What did NOT change, and must not: the assignment ORDER in `apply` (H4), the
// per-property equality guards, the two independent pump-shutdown paths, the
// `drainLatest` rescue and every diagnostic line it writes. The MainActor
// starvation this exists for is an OS problem the split does not touch
// (plan §6 risk 7).

// MARK: - ConversationViewModel


/// The ONLY thing SwiftUI and the CLI observe. Fed exclusively by the engine's
/// snapshot stream; seeded synchronously at construction so Combine's
/// replay-to-new-subscriber semantics (which AppModel's `isRestoring` guard
/// and the CLI's `dropFirst()` depend on) keep working unchanged.
@MainActor
public final class ConversationViewModel: ObservableObject {
    @Published public private(set) var status: ChatStatus
    @Published public private(set) var transcript: [ChatTurn]
    @Published public private(set) var partialText: String
    @Published public private(set) var micOpen: Bool
    /// The engine's live barge-in policy — what the UI's control reflects.
    @Published public private(set) var bargeIn: BargeInMode
    @Published public private(set) var claudeSessionID: String?
    /// The concrete model this session resolved to (see ClientViewState).
    @Published public private(set) var activeModel: String?
    /// Tool approvals waiting on the user, oldest first. Published: the
    /// approval card and the CLI renderer both key off it, and it changes
    /// only when an ask arrives or is answered.
    @Published public private(set) var pendingApprovals: [PermissionAsk]
    /// The file changes the agent asked for, oldest first — the Changes
    /// window's list (ADR 0017). Published only when one is added.
    @Published public private(set) var fileEdits: [FileEdit]
    public private(set) var fileEditRevision: UInt64
    /// The latest thing the agent asked to have shown, or nil (ADR 0018,
    /// natter#202 phase B). Published only when a new one arrives, same
    /// rule as `fileEdits`. `AppModel` observes it to open/refresh the
    /// Changes window.
    @Published public private(set) var displayRequest: DisplayRequest?
    public private(set) var displayRequestRevision: UInt64
    /// The reply sentence being spoken, as the bubble lights it, or nil
    /// (natter#135). Published when it moves: a few times a reply, once per
    /// sentence.
    @Published public private(set) var speakingChunk: SpeakingChunk?

    /// Deliberately NOT @Published: nothing renders it, and publishing it
    /// would fire objectWillChange on every volatile STT update — SwiftUI
    /// invalidations that do not exist today. Display/debug mirror only;
    /// swap correctness uses EngineFinalState from stop().
    public private(set) var pendingSpeechText: String?

    public private(set) var transcriptRevision: UInt64
    public private(set) var structureRevision: UInt64

    private var pumpTask: Task<Void, Never>?

    /// The engine's newest-emitted snapshot, for the rescue path. Read by
    /// drainLatest() from ChatView's NSEvent monitor — main-thread code that
    /// demonstrably runs while queued MainActor jobs starve (round-11 v3).
    private var rescueSource: LockedBox<ClientViewState?>?

    /// Routed to engine.noteExternal by make() — instrumentation lands in the
    /// flight recorder ON THE ACTOR, which stays alive during freezes, so the
    /// lines are stamped in near-real-time.
    public var diagnostics: ((String) -> Void)?

    private var lastAppliedSeq: UInt64
    private var staleSkips = 0
    /// Oldest transcript apply not yet confirmed by a SwiftUI update pass:
    /// (revision, when first applied, emit→apply lag of that first apply).
    private var pendingRender: (rev: UInt64, at: Date, emitLag: TimeInterval)?
    private var lastUILagLogAt = Date.distantPast
    private var lastRenderStaleLogAt = Date.distantPast
    private var lastRenderObservedLogAt = Date.distantPast
    private var lastRescueLeadLogAt = Date.distantPast
    private var lastPumpRevivedLogAt = Date.distantPast

    /// Consecutive genuinely-NEW frames applied via .rescue with no
    /// intervening pump apply of ANY frame. This — not emit→apply age — is
    /// the signature of a WORKING rescue: when the rescue works it applies
    /// every frame within ≤250ms of emission, so the `age > 1.0` lag line
    /// can never fire, and with .bufferingNewest(1) the pump has no backlog
    /// of old frames to log at freeze end either. A run of 3+ means the
    /// pump job has been parked for ~750ms+ while frames kept flowing —
    /// starvation by definition, with zero healthy false positives (a
    /// healthy pump applies within ms of each yield; losing the waker race
    /// once or twice in a row is the most it can do).
    private var rescueLeadRun = 0
    private var rescueLeadSince = Date.distantPast

    public enum ApplySource: String { case pump, rescue }

    public init(seed: ClientViewState) {
        status = seed.status
        transcript = seed.transcript
        transcriptRevision = seed.transcriptRevision
        structureRevision = seed.structureRevision
        partialText = seed.partialText
        micOpen = seed.micOpen
        bargeIn = seed.bargeIn
        claudeSessionID = seed.claudeSessionID
        activeModel = seed.activeModel
        pendingApprovals = seed.pendingApprovals
        fileEdits = seed.fileEdits
        fileEditRevision = seed.fileEditRevision
        displayRequest = seed.displayRequest
        displayRequestRevision = seed.displayRequestRevision
        speakingChunk = seed.speakingChunk
        pendingSpeechText = seed.pendingSpeechText
        lastAppliedSeq = seed.seq
    }

    /// Called once by `InProcessComposition.make()`. Starts the MainActor pump. The pump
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
    public func attach(to viewStates: AsyncStream<ClientViewState>, rescue: LockedBox<ClientViewState?>) {
        guard pumpTask == nil else { return }
        rescueSource = rescue
        pumpTask = Task { @MainActor [weak self] in
            for await frame in viewStates {
                guard let self else { return }
                self.apply(frame, via: .pump)
            }
        }
    }

    deinit { pumpTask?.cancel() }

    // INV-H4: see docs/invariants/INV-H4-apply-order.md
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
    public func apply(_ s: ClientViewState, via source: ApplySource) {
        // ANY pump apply — new, equal, or stale — proves the pump job ran,
        // i.e. the MainActor queue drained. Ends a rescue-covered stretch and
        // stamps its retrospective summary (the only surviving record of a
        // covered freeze: .bufferingNewest(1) leaves no old frames for the
        // pump to log at drain time, so freeze end must be marked HERE).
        if source == .pump { notePumpApply() }
        // Monotonic guard: never apply a frame older than one already applied
        // (rescue can overtake a starved pump job holding an earlier frame).
        guard s.seq >= lastAppliedSeq else {
            staleSkips += 1
            return
        }
        // The rescue re-reads the SAME box 4x/s, and the engine only emits
        // when UI state actually moved — so during any quiet stretch the box
        // legitimately holds a frame many seconds old. Re-applying it is a
        // harmless no-op, but MEASURING it is not: an unqualified age check
        // would report "lag" for every idle second and bury the real signal.
        // Lag is only meaningful for a frame that is genuinely new to us.
        let isNewFrame = s.seq > lastAppliedSeq
        lastAppliedSeq = s.seq
        let age = Date().timeIntervalSince(s.emittedAt)
        // Real-time Outcome-B/C evidence: the rescue is MOVING the mirror
        // while the pump is parked. Without this line a fully-working rescue
        // is silent (ages stay < 250ms) and success is indistinguishable
        // from "no freeze happened".
        if isNewFrame, source == .rescue {
            if rescueLeadRun == 0 { rescueLeadSince = Date() }
            rescueLeadRun += 1
            if rescueLeadRun >= 3, Date().timeIntervalSince(lastRescueLeadLogAt) > 2.0 {
                lastRescueLeadLogAt = Date()
                let coveredFor = Date().timeIntervalSince(rescueLeadSince)
                diagnostics?("ui rescue leading n=\(rescueLeadRun) for=\(String(format: "%.1f", coveredFor))s seq=\(s.seq) rev=\(s.transcriptRevision) (pump starved; rescue moving the mirror)")
            }
        }
        // Mirror of the engine's `tick consumer lag` line, for the UI leg:
        // >1s emit→apply lag = the mirror is starving. via= says which path
        // finally moved it. Rate-limited like the tick line (2s).
        if isNewFrame, age > 1.0, Date().timeIntervalSince(lastUILagLogAt) > 2.0 {
            lastUILagLogAt = Date()
            diagnostics?("ui snapshot lag \(String(format: "%.1f", age))s via=\(source.rawValue) seq=\(s.seq) rev=\(s.transcriptRevision) skips=\(staleSkips) (emitted but not applied)")
        }
        if status != s.status { status = s.status }
        if transcriptRevision != s.transcriptRevision {   // O(1), never compares the array
            transcriptRevision = s.transcriptRevision
            structureRevision = s.structureRevision
            transcript = s.transcript
            // Leg 2 of the measurement: this apply is not confirmed until a
            // SwiftUI update pass consumes it (noteRenderPass). Keep the
            // OLDEST unconfirmed 'at' so `ui render stale` reports the full
            // age of the stall, not the age of the newest frame in it.
            if pendingRender == nil {
                pendingRender = (s.transcriptRevision, Date(), age)
            } else {
                pendingRender!.rev = s.transcriptRevision   // keep oldest 'at'
            }
        }
        if partialText != s.partialText { partialText = s.partialText }
        if micOpen != s.micOpen { micOpen = s.micOpen }
        if bargeIn != s.bargeIn { bargeIn = s.bargeIn }
        if claudeSessionID != s.claudeSessionID { claudeSessionID = s.claudeSessionID }
        if activeModel != s.activeModel { activeModel = s.activeModel }
        if pendingApprovals != s.pendingApprovals { pendingApprovals = s.pendingApprovals }
        if fileEditRevision != s.fileEditRevision {        // O(1), like the transcript's
            fileEditRevision = s.fileEditRevision
            fileEdits = s.fileEdits
        }
        if displayRequestRevision != s.displayRequestRevision {
            displayRequestRevision = s.displayRequestRevision
            displayRequest = s.displayRequest
        }
        // After the transcript, outside the order H4 constrains: the row it names
        // is already in place when it lands.
        if speakingChunk != s.speakingChunk { speakingChunk = s.speakingChunk }
        pendingSpeechText = s.pendingSpeechText           // plain var, no publish
    }

    /// The pump ran (with any frame — even one the rescue already applied).
    /// If a rescue-covered stretch was in progress, close it with a
    /// retrospective line: this fires exactly at freeze end (the buffered
    /// re-delivery / first fresh frame the drained queue processes) and is
    /// the durable record that the pump starved for `for=` seconds while
    /// the rescue kept the mirror moving. Unreachable in a healthy session
    /// (run never reaches 3). Rate-limited in case a freeze drains one job
    /// at a time and re-starves repeatedly.
    private func notePumpApply() {
        if rescueLeadRun >= 3, Date().timeIntervalSince(lastPumpRevivedLogAt) > 2.0 {
            lastPumpRevivedLogAt = Date()
            let coveredFor = Date().timeIntervalSince(rescueLeadSince)
            diagnostics?("ui pump revived after rescue covered n=\(rescueLeadRun) frames for=\(String(format: "%.1f", coveredFor))s skips=\(staleSkips)")
        }
        rescueLeadRun = 0
    }

    /// Synchronous rescue: apply the newest engine snapshot NOW, from runloop
    /// event dispatch (ChatView's monitor), bypassing the starved queued-job
    /// path. Idempotent — same apply(), same guards — and ordered (seq).
    /// Also the real-time reporter for "applied but never rendered": this is
    /// the only main-thread code guaranteed to run during starvation.
    public func drainLatest() {
        if let snap = rescueSource?.get() {
            apply(snap, via: .rescue)
        }
        if let pending = pendingRender {
            let staleFor = Date().timeIntervalSince(pending.at)
            if staleFor > 1.0, Date().timeIntervalSince(lastRenderStaleLogAt) > 2.0 {
                lastRenderStaleLogAt = Date()
                diagnostics?("ui render stale \(String(format: "%.1f", staleFor))s rev=\(pending.rev) (applied but not rendered)")
            }
        }
    }

    /// Called from ChatView's `.onChange(of: viewModel.transcript)` — which
    /// runs inside a SwiftUI update transaction, proving the view graph
    /// consumed the applied transcript. (Pixels additionally need a CA
    /// commit — see the waker's loopObs counter for that precondition.)
    public func noteRenderPass() {
        guard let pending = pendingRender else { return }
        pendingRender = nil
        let after = Date().timeIntervalSince(pending.at)
        // Interesting when the RENDER leg was stalled (after > 1s: an
        // Outcome-C stall resolving — rescue-applied frames have emitLag
        // ≈ 0.25s, so gating on emitLag alone would silence exactly the
        // freeze-end confirmation this line exists for) OR when the apply
        // itself was starvation-era (emitLag > 1s: the Outcome-D drain).
        // Neither condition is reachable in a healthy session.
        if after > 1.0 || pending.emitLag > 1.0,
           Date().timeIntervalSince(lastRenderObservedLogAt) > 2.0 {
            lastRenderObservedLogAt = Date()
            diagnostics?("ui render observed rev=\(pending.rev) after=\(String(format: "%.1f", after))s emitLag=\(String(format: "%.1f", pending.emitLag))s")
        }
    }
}

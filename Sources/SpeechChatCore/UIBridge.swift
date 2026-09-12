import Combine
import Foundation
import NatterSupport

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
    /// False during reply playback when `bargeIn` is `.off`.
    public let micOpen: Bool

    /// The engine's LIVE barge-in policy, which the app can change
    /// mid-session without a rebuild — so `ChatConfig.bargeIn` is only ever
    /// the seed, and this is what the UI must display.
    public let bargeIn: BargeInMode

    public let claudeSessionID: String?

    /// The concrete model id the CLI reported for this session, nil until its
    /// init event arrives. The launch argument may be an alias, so this is
    /// what "which model am I actually talking to" has to be read from.
    public let activeModel: String?

    /// Tool-permission requests parked on the user's answer, oldest first.
    /// The claude subprocess is blocked on each of these, so a non-empty
    /// list means the conversation is waiting, not stuck.
    public let pendingApprovals: [PermissionAsk]

    /// Recognized-but-unsent speech, nil when empty. Carried explicitly
    /// because it is NOT recoverable from `partialText` (during a turn the
    /// engine accumulates finals/volatile without refreshing partialText).
    /// DISPLAY/DEBUG mirror only — engine swaps must use the EngineFinalState
    /// returned by `stop()`, never this field.
    public let pendingSpeechText: String?

    /// Monotonic emission counter (per engine; seed = 0, first emission = 1).
    /// apply() drops frames older than the last applied one — the rescue path
    /// can overtake a pump job that was resumed with a frame and then starved
    /// before applying it; without this guard that job would roll the UI
    /// backward when a real keypress finally drains it.
    public let seq: UInt64
    /// When the engine emitted this frame. Apply-side lag = Date() - emittedAt
    /// is the direct measurement of MainActor mirror starvation.
    public let emittedAt: Date

    public init(
        status: ChatStatus, transcript: [ChatTurn],
        transcriptRevision: UInt64, structureRevision: UInt64,
        partialText: String, micOpen: Bool, bargeIn: BargeInMode,
        claudeSessionID: String?, activeModel: String?,
        pendingApprovals: [PermissionAsk],
        pendingSpeechText: String?,
        seq: UInt64, emittedAt: Date
    ) {
        self.status = status
        self.transcript = transcript
        self.transcriptRevision = transcriptRevision
        self.structureRevision = structureRevision
        self.partialText = partialText
        self.micOpen = micOpen
        self.bargeIn = bargeIn
        self.claudeSessionID = claudeSessionID
        self.activeModel = activeModel
        self.pendingApprovals = pendingApprovals
        self.pendingSpeechText = pendingSpeechText
        self.seq = seq
        self.emittedAt = emittedAt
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
    /// The engine's live barge-in policy — what the UI's control reflects.
    @Published public private(set) var bargeIn: BargeInMode
    @Published public private(set) var claudeSessionID: String?
    /// The concrete model this session resolved to (see UISnapshot).
    @Published public private(set) var activeModel: String?
    /// Tool approvals waiting on the user, oldest first. Published: the
    /// approval card and the CLI renderer both key off it, and it changes
    /// only when an ask arrives or is answered.
    @Published public private(set) var pendingApprovals: [PermissionAsk]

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
    private var rescueSource: LockedBox<UISnapshot?>?

    /// Routed to engine.noteExternal by make() — instrumentation lands in the
    /// flight recorder ON THE ACTOR, which stays alive during freezes, so the
    /// lines are stamped in near-real-time.
    var diagnostics: ((String) -> Void)?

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

    enum ApplySource: String { case pump, rescue }

    public init(seed: UISnapshot) {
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
        pendingSpeechText = seed.pendingSpeechText
        lastAppliedSeq = seed.seq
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
    func attach(to snapshots: AsyncStream<UISnapshot>, rescue: LockedBox<UISnapshot?>) {
        guard pumpTask == nil else { return }
        rescueSource = rescue
        pumpTask = Task { @MainActor [weak self] in
            for await snapshot in snapshots {
                guard let self else { return }
                self.apply(snapshot, via: .pump)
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
    func apply(_ s: UISnapshot, via source: ApplySource) {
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

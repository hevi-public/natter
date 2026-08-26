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

import Foundation
import NatterProtocol

// ClientViewState — today's `UISnapshot`, moved verbatim from
// `SpeechChatCore/UIBridge.swift` (lines 1–103 at commit d226fd5) in PR 6.2
// (plan §1.1: NatterClient "produces `ClientViewState` (today's `UISnapshot`)
// through the coalescing stream plus the `latestViewState` rescue box"; §B.7 is
// the field-by-field mapping).
//
// Only the NAME changed. `SpeechChatCore` kept `public typealias UISnapshot =
// ClientViewState` (ClientReexports.swift) so `SpeechChatApp`, `speechtest` and
// the characterization tests compile unchanged.
//
// §B.7's new fields — `conversationID`, `queue`, `artifacts`, `lease`,
// `audioHolder`, `otherConversations` — are deliberately absent. Each needs a
// producer (the exchange queue, an artifact source, a second device) and a
// consumer (a view that renders it), and a frame carrying a field nothing fills
// and nothing reads is a claim about code that does not exist. The composition
// §B.7 describes — `status` from `stateCore.phase` plus local audio facts,
// `transcript` reduced from sequenced events — is 6.3's cutover; until then this
// frame is built from the legacy state and `Projection` shadows it (see
// `ShadowProjection`).

// MARK: - ClientViewState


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
public struct ClientViewState: Sendable {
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

    /// The file changes the agent asked for this session, oldest first — the
    /// Changes window's list (ADR 0017). Wire-derived, like the transcript.
    public let fileEdits: [FileEdit]
    /// O(1) change token for `fileEdits`, bumped only when one is added; the
    /// view model compares this, never the array (H7's rule).
    public let fileEditRevision: UInt64
    /// The latest thing the agent asked to have shown, or nil (ADR 0018,
    /// natter#202 phase B). Wire-derived, like `fileEdits`.
    public let displayRequest: DisplayRequest?
    /// O(1) change token for `displayRequest`, same rule as `fileEditRevision`.
    public let displayRequestRevision: UInt64
    /// The reply sentence being spoken, as the bubble lights it, or nil
    /// (natter#135). A device fact like `micOpen`: playback is this client's, so
    /// it is never on the wire.
    public let speakingChunk: SpeakingChunk?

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
        fileEdits: [FileEdit] = [], fileEditRevision: UInt64 = 0,
        displayRequest: DisplayRequest? = nil, displayRequestRevision: UInt64 = 0,
        speakingChunk: SpeakingChunk? = nil,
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
        self.fileEdits = fileEdits
        self.fileEditRevision = fileEditRevision
        self.displayRequest = displayRequest
        self.displayRequestRevision = displayRequestRevision
        self.speakingChunk = speakingChunk
        self.seq = seq
        self.emittedAt = emittedAt
    }
}


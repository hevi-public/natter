import Foundation
import NatterProtocol

// ClientProjection — the client's own view of the conversation, reduced from the
// wire (plan §1.3, §B.7; PR 6.3, replacing PR 6.2's `ShadowProjection`).
//
// 6.2 folded the `ServerMessage`s into a `Projection` BESIDE the legacy state and
// compared the two on every frame, so that the cutover could be made on
// measurements instead of on argument. This is the cutover: what the app displays
// —  transcript, parked approvals, session id, resolved model, and the server's
// half of `ChatStatus` — is built from here, and the server's `TranscriptLog`
// stays the authoritative SERVER-side copy rather than the view's source.
//
// Two things it adds on top of `NatterProtocol.Projection`, both because a VIEW is
// not a fold:
//
//  1. `[ChatTurn]` with stable identities. The wire carries no row id (see
//     `TranscriptEntry`), so `Projection` mints one per row and keeps it for the
//     row's life; this turns those into the `ChatTurn`s every call site above the
//     library already spells, and caches the array so one frame costs one build.
//
//  2. The two revision counters (H7). They are derived from what each folded
//     message actually changed (`Projection.Change`), never from comparing
//     transcripts: comparing is the O(total text) cost the counters exist to
//     avoid. `transcriptRevision` bumps on any change, `structureRevision` only
//     when rows are added or removed — the same rule as `TranscriptLog`, which is
//     what the view model's guards are calibrated against.

/// The conversation as this client knows it, plus the change tokens the view
/// model compares.
public final class ClientProjection {
    private var projection: Projection
    /// Bumped by every change a frame would show — the client's half of the host's
    /// dirty check, in the same spirit as `SessionServer.stateVersion`.
    public private(set) var version: UInt64 = 0
    public private(set) var transcriptRevision: UInt64 = 0
    public private(set) var structureRevision: UInt64 = 0
    /// Bumped only when a file edit is added, so the view model can guard the
    /// Changes window's list without comparing it (the H7 rule, for edits).
    public private(set) var fileEditRevision: UInt64 = 0
    /// Bumped only when a new display request arrives (ADR 0018, natter#202
    /// phase B) — same reasoning as `fileEditRevision`, one bit for the one
    /// thing a display-aware view needs to know changed.
    public private(set) var displayRequestRevision: UInt64 = 0
    /// How many envelopes have been folded in, so "nothing has arrived yet" is
    /// distinguishable from "nothing has changed".
    public private(set) var envelopeCount = 0

    private var cachedTurns: [ChatTurn]
    private var cachedTurnsVersion: UInt64 = 0
    private var cachedApprovals: [PermissionAsk] = []
    private var cachedApprovalsVersion: UInt64 = 0
    private var reportedDivergences: Set<String> = []

    /// Seeded with the rows the app restored from disk, identities included: the
    /// `snapshot` that arrives when this client subscribes is those same rows coming
    /// back, and `Projection` recognises them and keeps the ids. Without the seed a
    /// restored conversation would flash empty between `init` and `subscribe`, and
    /// then come back with every row re-identified.
    public init(restored: [ChatTurn] = []) {
        projection = Projection(
            restored: restored.map(TranscriptEntry.init), rowIDs: restored.map(\.id))
        cachedTurns = restored
    }

    /// Folds one envelope in and moves exactly the counters it touched.
    public func apply(_ envelope: ServerEnvelope) {
        envelopeCount += 1
        let change = projection.apply(envelope)
        guard !change.isEmpty else { return }
        if change.contains(.transcript) { transcriptRevision &+= 1 }
        if change.contains(.rows) { structureRevision &+= 1 }
        if change.contains(.fileEdits) { fileEditRevision &+= 1 }
        if change.contains(.displayRequest) { displayRequestRevision &+= 1 }
        version &+= 1
    }

    // MARK: - what a frame is built from

    /// The transcript as the app spells it. Rebuilt only when something changed.
    /// Each turn carries the `origin` and `createdAt` the fold stamped it with
    /// (natter#243, natter#245), which is what the app persists.
    public var turns: [ChatTurn] {
        if cachedTurnsVersion != version || cachedTurns.count != projection.rowIDs.count {
            cachedTurns = zip(projection.rowIDs, projection.state.transcript).map { id, entry in
                ChatTurn(
                    id: id, role: Self.role(entry.role), text: entry.text,
                    isComplete: entry.isComplete, origin: entry.origin,
                    createdAt: entry.createdAt)
            }
            cachedTurnsVersion = version
        }
        return cachedTurns
    }

    /// The assistant row reply deltas are landing in, or nil when none is open
    /// (natter#135: the row a reply sentence lights). An open assistant row is
    /// always the last row (`ConversationState.markAssistantTurnComplete`), so it
    /// is read off the end rather than kept.
    public var openReplyRowID: UUID? {
        guard let last = projection.state.transcript.last, last.role == .assistant, !last.isComplete
        else { return nil }
        return projection.rowIDs.last
    }

    /// The parked asks as the card and the CLI spell them.
    ///
    /// `PermissionAsk.displayName` is filled with `friendlyName`, which is what the
    /// wire carries and what every call site reads; the mapping is idempotent
    /// (`ApprovalPhrasing.friendlyName` returns `displayName` when it is non-empty,
    /// and for an MCP tool derives the label from the tool name regardless), so a
    /// reconstructed ask displays exactly what the original did. `spokenAnnouncement`
    /// is deliberately dropped here: a client never composes or re-speaks an
    /// announcement from a displayed ask (ADR 0010 §1) — the line it speaks comes
    /// from the `.speak` effect.
    public var pendingApprovals: [PermissionAsk] {
        if cachedApprovalsVersion != version {
            cachedApprovals = projection.state.pendingApprovals.map { request in
                PermissionAsk(
                    requestID: request.id.rawValue,
                    toolName: request.toolName,
                    displayName: request.friendlyName,
                    inputSummary: request.summary,
                    rawArgument: request.rawArgument,
                    rawArgumentIsStructured: request.rawArgumentIsStructured,
                    askedAt: request.askedAt)
            }
            cachedApprovalsVersion = version
        }
        return cachedApprovals
    }

    /// The server's half of the composed status, nil until the first `stateCore`
    /// (which is the subscribe snapshot's, so: nil only before subscribing).
    public var conversationPhase: ConversationPhase? { projection.state.stateCore?.phase }
    /// The file changes the agent asked for this session, oldest first.
    public var fileEdits: [FileEdit] { projection.fileEdits }
    /// The latest thing the agent asked to have shown, or nil (ADR 0018,
    /// natter#202 phase B).
    public var displayRequest: DisplayRequest? { projection.displayRequest }
    public var claudeSessionID: String? { projection.state.stateCore?.harness?.sessionID }
    public var activeModel: String? { projection.state.stateCore?.harness?.resolvedModel }
    public var cursor: Seq? { projection.cursor }
    public var pendingApprovalCount: Int { projection.state.pendingApprovals.count }

    /// Back to empty, for a restart: the next session's view is its own.
    public func reset() {
        projection = Projection(restored: [], rowIDs: [])
        fileEditRevision &+= 1
        displayRequestRevision &+= 1
        cachedTurns = []
        cachedTurnsVersion = version
        cachedApprovals = []
        cachedApprovalsVersion = version
        reportedDivergences.removeAll()
        envelopeCount = 0
        version &+= 1
    }

    // MARK: - the consistency check

    /// Does the wire describe the conversation the SERVER holds? At most one line
    /// per distinct divergence, or nil when they agree.
    ///
    /// PR 6.2 ran this as evidence for the cutover, gated on the projection having
    /// caught up — because it had not, by one event, on every turn. The hop is
    /// synchronous now, so the gate is gone and the check is strict: the two are
    /// compared at the same `Seq`, every frame. It is kept (rather than deleted with
    /// the cutover) because the server's `TranscriptLog` does NOT go away — it is
    /// the authoritative server-side copy — and this is the only thing that asserts
    /// the wire is a faithful rendering of it on a real session. Report-only, DEBUG
    /// at its call site, and `once` per signature so a streaming reply cannot write
    /// a hundred identical lines.
    public func divergence(
        transcript legacy: [ChatTurn], pendingApprovals legacyAsks: [PermissionAsk]
    ) -> String? {
        guard envelopeCount > 0 else { return nil }
        if let line = transcriptDivergence(legacy) { return once(line.signature, line.text) }
        if let line = approvalDivergence(legacyAsks) { return once(line.signature, line.text) }
        return nil
    }

    private func once(_ signature: String, _ text: String) -> String? {
        guard reportedDivergences.insert(signature).inserted else { return nil }
        return text
    }

    private func transcriptDivergence(
        _ legacy: [ChatTurn]
    ) -> (signature: String, text: String)? {
        let wire = projection.state.transcript
        let expected = legacy.map(TranscriptEntry.init)
        guard wire != expected else { return nil }
        let counts = "(n wire=\(wire.count) legacy=\(expected.count))"
        for index in 0..<max(wire.count, expected.count) {
            let left = index < wire.count ? wire[index] : nil
            let right = index < expected.count ? expected[index] : nil
            guard left != right else { continue }
            let kind: String
            if left == nil { kind = "missing" } else if right == nil { kind = "extra" }
            else if left!.role != right!.role { kind = "role" }
            else if left!.text != right!.text { kind = "text" }
            else if left!.isComplete != right!.isComplete { kind = "complete" }
            else if left!.origin != right!.origin { kind = "origin" }
            else { kind = "created" }
            return (
                "transcript[\(index)]:\(kind)",
                "app projection mismatch transcript[\(index)] \(kind)"
                + " wire=\(describe(left)) legacy=\(describe(right)) \(counts)")
        }
        return ("transcript:count", "app projection mismatch transcript \(counts)")
    }

    /// `role/done|open/"text"`, then ` origin=…` and ` at=…` only when the row has
    /// them, so a row that predates both reads as it always did.
    private func describe(_ entry: TranscriptEntry?) -> String {
        guard let entry else { return "-" }
        var line = "\(entry.role.rawValue)/\(entry.isComplete ? "done" : "open")"
            + "/\"\(String(entry.text.prefix(30)))\""
        if let origin = entry.origin { line += " origin=\(origin.rawValue)" }
        // `%.0f`, not `Int(_:)`: this prints what a peer sent, and a time that is not
        // a sane number must not be what stops a diagnostic.
        if let at = entry.createdAt { line += String(format: " at=%.0f", at.timeIntervalSince1970) }
        return line
    }

    private func approvalDivergence(
        _ legacy: [PermissionAsk]
    ) -> (signature: String, text: String)? {
        let wire = projection.state.pendingApprovals.map(\.id.rawValue)
        let expected = legacy.map(\.requestID)
        guard wire != expected else { return nil }
        return (
            "approvals",
            "app projection mismatch approvals wire=[\(wire.joined(separator: ","))]"
            + " legacy=[\(expected.joined(separator: ","))]")
    }

    private static func role(_ role: TranscriptEntry.Role) -> ChatTurn.Role {
        switch role {
        case .user: return .user
        case .assistant: return .assistant
        case .notice: return .notice
        }
    }
}

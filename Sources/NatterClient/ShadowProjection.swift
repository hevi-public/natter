import Foundation
import NatterProtocol

// ShadowProjection — the evidence 6.3 needs before it cuts the source of truth
// over (plan §3 Phase 6.2/6.3).
//
// After 6.2 the client half CAN derive the transcript and the parked approvals
// from the `ServerMessage`s it receives over the transport. It does not — the
// legacy state is still the source of truth, because switching producers and
// moving code in the same PR means a diff where "it still works" proves nothing.
// Instead the wire messages feed this, and each published frame compares the two.
// A divergence is logged once, as `app projection mismatch …`, and the pivot then
// has a list of exactly where the wire is not yet a faithful description of what
// the app shows — measured on real sessions instead of argued about.
//
// "Once" is per DIVERGENCE, not per frame: a reply streaming 100 deltas into a
// transcript whose shape already differs would otherwise write 100 identical
// lines. The signature is the position and the kind of difference, never the text,
// so growing text does not defeat it.

/// The wire-derived view, beside the legacy one, with a one-line report when they
/// disagree.
public final class ShadowProjection {
    private var projection = Projection()
    private var reported: Set<String> = []
    /// How many envelopes have been folded in — so a silent projection (nothing
    /// arriving at all) is distinguishable from an agreeing one.
    public private(set) var envelopeCount = 0

    public init() {}

    public func apply(_ envelope: ServerEnvelope) {
        envelopeCount += 1
        projection.apply(envelope)
    }

    public var state: Projection.State { projection.state }
    /// The highest `Seq` folded in; nil before the first sequenced envelope. The
    /// host compares it with the server's latest to know whether a comparison is
    /// even meaningful yet — see `divergence`.
    public var cursor: Seq? { projection.cursor }

    /// The legacy transcript and approvals, as the wire describes them.
    public var transcript: [TranscriptEntry] { projection.state.transcript }
    public var pendingApprovalIDs: [String] {
        projection.state.pendingApprovals.map(\.id.rawValue)
    }

    /// At most one line per distinct divergence, or nil when the two agree.
    ///
    /// `upTo` is the server's highest stamped `Seq`, and a comparison only happens
    /// when this projection has reached it. Measured on the headless probe before
    /// this guard existed: every report was the fan-out being BEHIND, because the
    /// envelopes reach the event loop through two detached pumps and the frame that
    /// triggers the check is published synchronously in the same handled event that
    /// produced them. That is a property of the in-process wiring (ADR 0003 makes
    /// the pivot's link synchronous, which removes it), not a disagreement about
    /// what the conversation is — and three lag reports per turn would bury the
    /// structural gaps this exists to find.
    ///
    /// Nothing is reported before the first envelope arrives either: an empty
    /// projection beside a restored transcript is not a disagreement, it is a client
    /// that has not been told anything yet (and a restored transcript is exactly
    /// that — history the server replayed to nobody).
    public func divergence(
        transcript legacy: [ChatTurn], pendingApprovals: [PermissionAsk], upTo latest: Seq
    ) -> String? {
        guard envelopeCount > 0, projection.cursor == latest else { return nil }
        if let line = transcriptDivergence(legacy) { return once(line.signature, line.text) }
        if let line = approvalDivergence(pendingApprovals) { return once(line.signature, line.text) }
        return nil
    }

    private func once(_ signature: String, _ text: String) -> String? {
        guard reported.insert(signature).inserted else { return nil }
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
            else { kind = "complete" }
            return (
                "transcript[\(index)]:\(kind)",
                "app projection mismatch transcript[\(index)] \(kind)"
                + " wire=\(describe(left)) legacy=\(describe(right)) \(counts)")
        }
        return ("transcript:count", "app projection mismatch transcript \(counts)")
    }

    private func describe(_ entry: TranscriptEntry?) -> String {
        guard let entry else { return "-" }
        return "\(entry.role.rawValue)/\(entry.isComplete ? "done" : "open")"
            + "/\"\(String(entry.text.prefix(30)))\""
    }

    private func approvalDivergence(
        _ legacy: [PermissionAsk]
    ) -> (signature: String, text: String)? {
        let wire = pendingApprovalIDs
        let expected = legacy.map(\.requestID)
        guard wire != expected else { return nil }
        return (
            "approvals",
            "app projection mismatch approvals wire=[\(wire.joined(separator: ","))]"
            + " legacy=[\(expected.joined(separator: ","))]")
    }

    /// Back to empty, for a restart. The reported set goes too: the next session's
    /// divergences are its own.
    public func reset() {
        projection = Projection()
        reported.removeAll()
        envelopeCount = 0
    }
}

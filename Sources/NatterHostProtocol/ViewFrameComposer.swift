import NatterProtocol

/// Fills in each outgoing frame's transcript patch, remembering what was SENT.
///
/// Owned by whatever writes frames, and called at write time rather than when
/// the engine produced the state: a frame dropped in favour of a newer one was
/// never sent, so a patch computed against it would leave the frontend without
/// its base. Diffing against the last frame actually written is what makes
/// newest-wins coalescing safe for a patch (ADR 0015).
public struct ViewFrameComposer: Sendable {
    private var sent: [ChatTurn]?
    private var sentEngineGen: UInt64?

    public init() {}

    /// The next frame's patch starts at row 0 (`HostCommand.resync`).
    public mutating func requestResync() {
        sent = nil
    }

    /// `frame` with its `transcript` patch filled in for `transcript`. A new
    /// `engineGen` starts over from row 0, since row identity is per engine.
    public mutating func compose(_ frame: ViewFrame, transcript: [ChatTurn]) -> ViewFrame {
        if sentEngineGen != frame.engineGen {
            sent = nil
            sentEngineGen = frame.engineGen
        }
        var out = frame
        out.transcript = Self.patch(from: sent, to: transcript)
        sent = transcript
        return out
    }

    /// The smallest tail replacement that turns `old` into `new`; nil when they
    /// are equal, everything from row 0 when there is no `old`. Rows compare by
    /// value (id, role, text, completeness), so a growing assistant row is one
    /// replaced row and a withdrawn exchange is a shorter tail.
    public static func patch(from old: [ChatTurn]?, to new: [ChatTurn]) -> TranscriptPatch? {
        guard let old else { return TranscriptPatch(from: 0, rows: new) }
        let shared = min(old.count, new.count)
        let firstDifference = (0..<shared).first { old[$0] != new[$0] } ?? shared
        if firstDifference == shared, old.count == new.count { return nil }
        return TranscriptPatch(from: firstDifference, rows: Array(new[firstDifference...]))
    }
}

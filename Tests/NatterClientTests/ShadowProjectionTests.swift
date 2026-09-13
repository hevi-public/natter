import Foundation
import NatterClient
import NatterProtocol
import Testing

/// `ShadowProjection` — the consistency check 6.3 cuts over on. What is asserted is
/// that it AGREES when the wire really does describe the transcript, that it says
/// something specific when it does not, and that it says it once.
struct ShadowProjectionTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let conversationID = ConversationID(
        rawValue: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!)
    static let exchangeID = ExchangeID(
        rawValue: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!)

    private func envelope(_ seq: UInt64, _ body: ServerMessage) -> ServerEnvelope {
        ServerEnvelope(
            seq: Seq(rawValue: seq), conversationID: Self.conversationID, at: Self.t0, body: body)
    }

    /// One clean turn, in the order `ConversationReducer` emits it: the user's
    /// bubble, the assistant row opening on the first delta, the text, a tool
    /// notice, and the turn closing.
    private func oneTurn(_ shadow: ShadowProjection) {
        shadow.apply(envelope(1, .exchangeAccepted(ExchangeAccepted(
            exchangeID: Self.exchangeID, input: "what time is it",
            queuePosition: 0, acceptedAt: Self.t0))))
        shadow.apply(envelope(2, .turnState(TurnStateChange(
            exchangeID: Self.exchangeID, state: .sent, at: Self.t0))))
        shadow.apply(envelope(3, .turnState(TurnStateChange(
            exchangeID: Self.exchangeID, state: .streaming, at: Self.t0))))
        shadow.apply(envelope(4, .replyDelta(ReplyDelta(
            exchangeID: Self.exchangeID, blockIndex: 0, text: "It is "))))
        shadow.apply(envelope(5, .replyDelta(ReplyDelta(
            exchangeID: Self.exchangeID, blockIndex: 0, text: "half past four."))))
        shadow.apply(envelope(6, .toolActivity(ToolActivity(
            exchangeID: Self.exchangeID, toolName: "Bash", friendlyName: "a shell command",
            phase: .started))))
        shadow.apply(envelope(7, .turnState(TurnStateChange(
            exchangeID: Self.exchangeID, state: .done(.ok), at: Self.t0))))
    }

    private func legacyTurn() -> [ChatTurn] {
        [
            ChatTurn(id: UUID(), role: .user, text: "what time is it", isComplete: true),
            ChatTurn(id: UUID(), role: .assistant, text: "It is half past four.", isComplete: true),
            ChatTurn(id: UUID(), role: .notice, text: "[Bash…]", isComplete: true),
        ]
    }

    @Test("a wire-described turn agrees with the legacy transcript")
    func agreement() {
        let shadow = ShadowProjection()
        oneTurn(shadow)
        #expect(shadow.divergence(
            transcript: legacyTurn(), pendingApprovals: [], upTo: Seq(rawValue: 7)) == nil)
        #expect(shadow.transcript.map(\.role) == [.user, .assistant, .notice])
        #expect(shadow.transcript[1].text == "It is half past four.")
    }

    /// The gate that keeps the report useful. Measured on the headless probe: the
    /// fan-out reaches the event loop through two detached pumps, so the frame that
    /// triggers the check is usually published one event ahead of the projection —
    /// and three "the wire is behind" lines per turn would bury a real structural
    /// gap.
    @Test("nothing is reported while the projection is behind the server")
    func behindIsNotADisagreement() {
        let shadow = ShadowProjection()
        oneTurn(shadow)
        // The server has stamped 8; this projection has only applied 7.
        #expect(shadow.divergence(
            transcript: legacyTurn(), pendingApprovals: [], upTo: Seq(rawValue: 8)) == nil)
    }

    @Test("nothing is reported before the first envelope arrives")
    func emptyProjectionIsSilent() {
        let shadow = ShadowProjection()
        #expect(shadow.envelopeCount == 0)
        #expect(shadow.divergence(
            transcript: legacyTurn(), pendingApprovals: [], upTo: Seq(rawValue: 0)) == nil)
    }

    @Test("a row the wire never described is named, with its position and both sides")
    func missingRowIsNamed() throws {
        let shadow = ShadowProjection()
        oneTurn(shadow)
        var legacy = legacyTurn()
        legacy.insert(
            ChatTurn(id: UUID(), role: .notice, text: "[a tool — denied (interrupted)]",
                     isComplete: true),
            at: 3)
        let line = try #require(shadow.divergence(
            transcript: legacy, pendingApprovals: [], upTo: Seq(rawValue: 7)))
        #expect(line.hasPrefix("app projection mismatch transcript[3] missing"))
        // Texts are cut at 30 characters: a trace line is for reading, and the
        // position plus the head of both sides is what identifies the row.
        #expect(line.contains("legacy=notice/done/\"[a tool — denied (interrupted)\""))
        #expect(line.contains("(n wire=3 legacy=4)"))
    }

    @Test("one line per divergence, not one per frame")
    func reportedOnce() {
        let shadow = ShadowProjection()
        oneTurn(shadow)
        var legacy = legacyTurn()
        legacy[1].text = "It is half past five."
        #expect(shadow.divergence(
            transcript: legacy, pendingApprovals: [], upTo: Seq(rawValue: 7)) != nil)
        #expect(shadow.divergence(
            transcript: legacy, pendingApprovals: [], upTo: Seq(rawValue: 7)) == nil,
            "the same divergence a second time is noise")
        // A DIFFERENT divergence at the same index still gets its line: the
        // signature is the position and the kind, so a text difference does not
        // silence a later role difference.
        legacy[1] = ChatTurn(id: UUID(), role: .notice, text: "x", isComplete: true)
        #expect(shadow.divergence(
            transcript: legacy, pendingApprovals: [], upTo: Seq(rawValue: 7)) != nil)
    }

    /// Growing assistant text must not defeat the dedup: a reply streams ~100
    /// deltas, and a signature that included the text would write ~100 lines.
    @Test("text that keeps growing produces one line, not one per delta")
    func growingTextIsOneLine() {
        let shadow = ShadowProjection()
        oneTurn(shadow)
        var lines = 0
        for extra in ["x", "xy", "xyz", "xyzw"] {
            var legacy = legacyTurn()
            legacy[1].text += extra
            if shadow.divergence(
                transcript: legacy, pendingApprovals: [], upTo: Seq(rawValue: 7)) != nil {
                lines += 1
            }
        }
        #expect(lines == 1)
    }

    @Test("the parked asks are compared by id, oldest first")
    func approvalsAreCompared() throws {
        let shadow = ShadowProjection()
        oneTurn(shadow)
        shadow.apply(envelope(8, .approvalRequested(ApprovalRequest(
            id: ApprovalID(rawValue: "req-1"), conversationID: Self.conversationID,
            exchangeID: Self.exchangeID, toolName: "Bash", friendlyName: "a shell command",
            summary: "ls", rawArgument: "ls", rawArgumentIsStructured: false,
            spokenAnnouncement: "Allow it?", askedAt: Self.t0))))
        let ask = PermissionAsk(
            requestID: "req-1", toolName: "Bash", displayName: "Bash", inputSummary: "ls",
            askedAt: Self.t0)
        #expect(shadow.pendingApprovalIDs == ["req-1"])
        #expect(shadow.divergence(
            transcript: legacyTurn(), pendingApprovals: [ask],
            upTo: Seq(rawValue: 8)) == nil)
        let line = try #require(shadow.divergence(
            transcript: legacyTurn(), pendingApprovals: [], upTo: Seq(rawValue: 8)))
        #expect(line == "app projection mismatch approvals wire=[req-1] legacy=[]")
    }

    @Test("reset forgets both the projection and what has been reported")
    func resetStartsOver() {
        let shadow = ShadowProjection()
        oneTurn(shadow)
        var legacy = legacyTurn()
        legacy[1].text = "different"
        #expect(shadow.divergence(
            transcript: legacy, pendingApprovals: [], upTo: Seq(rawValue: 7)) != nil)
        shadow.reset()
        #expect(shadow.envelopeCount == 0)
        #expect(shadow.transcript.isEmpty)
        oneTurn(shadow)
        #expect(shadow.divergence(
            transcript: legacy, pendingApprovals: [], upTo: Seq(rawValue: 7)) != nil,
            "the next session's divergences are its own")
    }
}

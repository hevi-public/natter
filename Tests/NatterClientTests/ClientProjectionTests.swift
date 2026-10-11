import Foundation
import NatterClient
import NatterProtocol
import Testing

/// `ClientProjection` — what the app shows, reduced from the wire (PR 6.3, over PR
/// 6.2's `ShadowProjection`). Four properties, in the order they matter:
/// the fold produces the transcript the conversation actually had; row IDENTITY is
/// stable across frames and across the snapshot a restore replays; the revision
/// counters move exactly when `TranscriptLog`'s would (H7); and the consistency check
/// against the server's own copy says something specific, once.
struct ClientProjectionTests {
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
    private func oneTurn(_ view: ClientProjection) {
        view.apply(envelope(1, .exchangeAccepted(ExchangeAccepted(
            exchangeID: Self.exchangeID, input: "what time is it",
            queuePosition: 0, acceptedAt: Self.t0, origin: .typed))))
        view.apply(envelope(2, .turnState(TurnStateChange(
            exchangeID: Self.exchangeID, state: .sent, at: Self.t0))))
        view.apply(envelope(3, .turnState(TurnStateChange(
            exchangeID: Self.exchangeID, state: .streaming, at: Self.t0))))
        view.apply(envelope(4, .replyDelta(ReplyDelta(
            exchangeID: Self.exchangeID, blockIndex: 0, text: "It is "))))
        view.apply(envelope(5, .replyDelta(ReplyDelta(
            exchangeID: Self.exchangeID, blockIndex: 0, text: "half past four."))))
        view.apply(envelope(6, .toolActivity(ToolActivity(
            exchangeID: Self.exchangeID, toolName: "Bash", friendlyName: "a shell command",
            summary: "run ls Sources", phase: .started))))
        view.apply(envelope(7, .turnState(TurnStateChange(
            exchangeID: Self.exchangeID, state: .done(.ok), at: Self.t0))))
    }

    /// The server's rows for `oneTurn`: every envelope there is stamped `t0`, and the
    /// user row was accepted as typed.
    private func legacyTurn() -> [ChatTurn] {
        [
            ChatTurn(id: UUID(), role: .user, text: "what time is it", isComplete: true,
                     origin: .typed, createdAt: Self.t0),
            ChatTurn(id: UUID(), role: .assistant, text: "It is half past four.", isComplete: true,
                     createdAt: Self.t0),
            ChatTurn(id: UUID(), role: .notice, text: "[run ls Sources…]", isComplete: true,
                     createdAt: Self.t0),
        ]
    }

    // MARK: the fold

    @Test("a wire-described turn is the transcript the conversation had")
    func oneTurnFolds() {
        let view = ClientProjection()
        oneTurn(view)
        #expect(view.turns.map(\.role) == [.user, .assistant, .notice])
        #expect(view.turns[1].text == "It is half past four.")
        #expect(view.turns.allSatisfy { $0.isComplete })
        #expect(view.divergence(transcript: legacyTurn(), pendingApprovals: []) == nil)
    }

    @Test("a parked ask becomes the PermissionAsk the card and the CLI read")
    func approvalMapping() throws {
        let view = ClientProjection()
        view.apply(envelope(1, .approvalRequested(ApprovalRequest(
            id: ApprovalID(rawValue: "req-1"), conversationID: Self.conversationID,
            exchangeID: Self.exchangeID, toolName: "mcp__github__get_me",
            friendlyName: "GitHub get me", summary: "who am I",
            rawArgument: "{}", rawArgumentIsStructured: true,
            spokenAnnouncement: "Allow it?", askedAt: Self.t0))))
        let ask = try #require(view.pendingApprovals.first)
        #expect(ask.requestID == "req-1")
        #expect(ask.toolName == "mcp__github__get_me")
        #expect(ask.inputSummary == "who am I")
        #expect(ask.rawArgument == "{}")
        #expect(ask.rawArgumentIsStructured)
        #expect(ask.askedAt == Self.t0)
        // The label the wire carries is what the card shows, and the mapping is
        // idempotent: an MCP tool's friendly name derives from the tool name, so
        // filling `displayName` with it cannot change what is displayed.
        #expect(ask.displayName == "GitHub get me")
        view.apply(envelope(2, .approvalResolved(NatterProtocol.ApprovalResolved(
            id: ApprovalID(rawValue: "req-1"), decision: .allowOnce, via: .voice,
            byClient: nil, at: Self.t0))))
        #expect(view.pendingApprovals.isEmpty)
    }

    @Test("the harness facts come off stateCore")
    func harnessFacts() {
        let view = ClientProjection()
        #expect(view.claudeSessionID == nil)
        #expect(view.conversationPhase == nil)
        view.apply(envelope(1, .stateCore(StateCore(
            phase: .working, queueDepth: 1, pendingApprovals: 0,
            harness: HarnessInfo(sessionID: "abc", resolvedModel: "claude-x")))))
        #expect(view.claudeSessionID == "abc")
        #expect(view.activeModel == "claude-x")
        #expect(view.conversationPhase == .working)
    }

    // MARK: identity

    @Test("a row keeps its id across frames, and a new row gets its own")
    func idsAreStable() {
        let view = ClientProjection()
        oneTurn(view)
        let before = view.turns.map(\.id)
        view.apply(envelope(8, .notice(Notice(
            exchangeID: Self.exchangeID, kind: .info, text: "[interrupted]"))))
        let after = view.turns.map(\.id)
        #expect(Array(after.prefix(3)) == before, "existing rows are not re-identified")
        #expect(after.count == 4)
        #expect(Set(after).count == 4)
    }

    @Test("a restored conversation keeps its stored row ids when the snapshot replays them")
    func restoreKeepsIDs() {
        // The case that made this necessary: the app hands the same rows to both
        // halves, and the snapshot the client is sent at subscribe time IS those rows.
        // Re-identifying them would make `AppModel`'s transcript sink rewrite the
        // stored conversation — and `EngineFinalState` compare unequal to it — on
        // every single start.
        let restored = legacyTurn()
        let view = ClientProjection(restored: restored)
        #expect(view.turns == restored)
        let snapshot = ConversationSnapshot(
            conversationID: Self.conversationID, seq: Seq(rawValue: 0),
            transcript: restored.map(TranscriptEntry.init), pendingApprovals: [],
            stateCore: StateCore(
                phase: .idle, queueDepth: 0, pendingApprovals: 0, harness: nil),
            at: Self.t0)
        view.apply(ServerEnvelope(
            conversationID: Self.conversationID, at: Self.t0, body: .snapshot(snapshot)))
        #expect(view.turns == restored, "same rows, same ids")
    }

    @Test("a withdrawn exchange takes its user row and every reply bubble out, and leaves the notice between them")
    func withdrawalRemovesThePair() {
        let view = ClientProjection()
        view.apply(envelope(1, .exchangeAccepted(ExchangeAccepted(
            exchangeID: Self.exchangeID, input: "what time", queuePosition: 0,
            acceptedAt: Self.t0))))
        view.apply(envelope(2, .replyDelta(ReplyDelta(
            exchangeID: Self.exchangeID, blockIndex: 0, text: "Let me check."))))
        view.apply(envelope(3, .replyBlockDone(Self.exchangeID, blockIndex: 0)))
        view.apply(envelope(4, .toolActivity(ToolActivity(
            exchangeID: Self.exchangeID, toolName: "Bash", friendlyName: "Bash",
            summary: "run ls Sources", phase: .started))))
        view.apply(envelope(5, .replyDelta(ReplyDelta(
            exchangeID: Self.exchangeID, blockIndex: 2, text: "Found it."))))
        // user, assistant, notice, assistant (natter#103: one bubble per content
        // block) — and the notice sits BETWEEN the bubbles, which is why the removal
        // is by index with its id rather than by truncation.
        #expect(view.turns.map(\.role) == [.user, .assistant, .notice, .assistant])
        let noticeID = view.turns[2].id
        view.apply(envelope(6, .exchangeWithdrawn(Self.exchangeID, reason: .continuation)))
        #expect(view.turns.map(\.role) == [.notice])
        #expect(view.turns[0].id == noticeID, "the row that stayed kept its identity")
    }

    // MARK: revisions (H7)

    @Test("the revision counters move exactly when the transcript does")
    func revisions() {
        let view = ClientProjection()
        #expect(view.transcriptRevision == 0)
        #expect(view.structureRevision == 0)
        view.apply(envelope(1, .exchangeAccepted(ExchangeAccepted(
            exchangeID: Self.exchangeID, input: "hi", queuePosition: 0, acceptedAt: Self.t0))))
        #expect(view.transcriptRevision == 1)
        #expect(view.structureRevision == 1)
        // A turn state that adds no row moves neither.
        view.apply(envelope(2, .turnState(TurnStateChange(
            exchangeID: Self.exchangeID, state: .sent, at: Self.t0))))
        #expect(view.transcriptRevision == 1)
        #expect(view.structureRevision == 1)
        // `.streaming` opens nothing (natter#103): a phase, not a row.
        view.apply(envelope(3, .turnState(TurnStateChange(
            exchangeID: Self.exchangeID, state: .streaming, at: Self.t0))))
        #expect(view.transcriptRevision == 1)
        #expect(view.structureRevision == 1)
        // The first non-empty delta opens the assistant row: structure and text.
        view.apply(envelope(4, .replyDelta(ReplyDelta(
            exchangeID: Self.exchangeID, blockIndex: 0, text: "a"))))
        #expect(view.transcriptRevision == 2)
        #expect(view.structureRevision == 2)
        view.apply(envelope(5, .replyDelta(ReplyDelta(
            exchangeID: Self.exchangeID, blockIndex: 0, text: "b"))))
        #expect(view.transcriptRevision == 3)
        #expect(view.structureRevision == 2, "text growth is not structure")
        // The seal is a text-side change (`isComplete`), once, idempotently — a
        // second `replyBlockDone` must not bump, or the host would publish a frame
        // for nothing (`TranscriptLog.markComplete`'s rule).
        view.apply(envelope(6, .replyBlockDone(Self.exchangeID, blockIndex: 0)))
        #expect(view.transcriptRevision == 4)
        #expect(view.structureRevision == 2)
        view.apply(envelope(7, .replyBlockDone(Self.exchangeID, blockIndex: 0)))
        #expect(view.transcriptRevision == 4)
        // And `.done` finds the row already sealed.
        view.apply(envelope(8, .turnState(TurnStateChange(
            exchangeID: Self.exchangeID, state: .done(.ok), at: Self.t0))))
        #expect(view.transcriptRevision == 4)
        #expect(view.structureRevision == 2)
    }

    @Test("an envelope at or before the cursor is dropped, so a replay cannot duplicate a row")
    func cursorGuard() {
        let view = ClientProjection()
        oneTurn(view)
        let rows = view.turns.count
        view.apply(envelope(5, .replyDelta(ReplyDelta(
            exchangeID: Self.exchangeID, blockIndex: 0, text: " again"))))
        #expect(view.turns.count == rows)
        #expect(view.turns[1].text == "It is half past four.")
    }

    // MARK: the consistency check

    @Test("nothing is reported before the first envelope arrives")
    func emptyProjectionIsSilent() {
        let view = ClientProjection()
        #expect(view.envelopeCount == 0)
        #expect(view.divergence(transcript: legacyTurn(), pendingApprovals: []) == nil)
    }

    /// PR 6.2's version of this check was GATED on the projection having caught up
    /// with the server, because it never had: the fan-out arrived through two detached
    /// pumps. The link hands envelopes over synchronously now, so the two are always
    /// compared at the same `Seq` and the check is strict — which is the regression
    /// this whole PR is about, asserted from the client's side.
    @Test("a row the wire never described is named, with its position and both sides")
    func missingRowIsNamed() throws {
        let view = ClientProjection()
        oneTurn(view)
        var legacy = legacyTurn()
        legacy.insert(
            ChatTurn(id: UUID(), role: .notice, text: "[a tool — denied (interrupted)]",
                     isComplete: true),
            at: 3)
        let line = try #require(view.divergence(transcript: legacy, pendingApprovals: []))
        #expect(line.hasPrefix("app projection mismatch transcript[3] missing"))
        // Texts are cut at 30 characters: a trace line is for reading, and the
        // position plus the head of both sides is what identifies the row.
        #expect(line.contains("legacy=notice/done/\"[a tool — denied (interrupted)\""))
        #expect(line.contains("(n wire=3 legacy=4)"))
    }

    @Test("one line per divergence, not one per frame")
    func reportedOnce() {
        let view = ClientProjection()
        oneTurn(view)
        var legacy = legacyTurn()
        legacy[1].text = "It is half past five."
        #expect(view.divergence(transcript: legacy, pendingApprovals: []) != nil)
        #expect(view.divergence(transcript: legacy, pendingApprovals: []) == nil,
                "the same divergence a second time is noise")
        // A DIFFERENT divergence at the same index still gets its line: the
        // signature is the position and the kind, so a text difference does not
        // silence a later role difference.
        legacy[1] = ChatTurn(id: UUID(), role: .notice, text: "x", isComplete: true)
        #expect(view.divergence(transcript: legacy, pendingApprovals: []) != nil)
    }

    /// Growing assistant text must not defeat the dedup: a reply streams ~100
    /// deltas, and a signature that included the text would write ~100 lines.
    @Test("text that keeps growing produces one line, not one per delta")
    func growingTextIsOneLine() {
        let view = ClientProjection()
        oneTurn(view)
        var lines = 0
        for extra in ["x", "xy", "xyz", "xyzw"] {
            var legacy = legacyTurn()
            legacy[1].text += extra
            if view.divergence(transcript: legacy, pendingApprovals: []) != nil { lines += 1 }
        }
        #expect(lines == 1)
    }

    @Test("the parked asks are compared by id, oldest first")
    func approvalsAreCompared() throws {
        let view = ClientProjection()
        oneTurn(view)
        view.apply(envelope(8, .approvalRequested(ApprovalRequest(
            id: ApprovalID(rawValue: "req-1"), conversationID: Self.conversationID,
            exchangeID: Self.exchangeID, toolName: "Bash", friendlyName: "a shell command",
            summary: "ls", rawArgument: "ls", rawArgumentIsStructured: false,
            spokenAnnouncement: "Allow it?", askedAt: Self.t0))))
        let ask = PermissionAsk(
            requestID: "req-1", toolName: "Bash", displayName: "Bash", inputSummary: "ls",
            askedAt: Self.t0)
        #expect(view.divergence(transcript: legacyTurn(), pendingApprovals: [ask]) == nil)
        let line = try #require(view.divergence(transcript: legacyTurn(), pendingApprovals: []))
        #expect(line == "app projection mismatch approvals wire=[req-1] legacy=[]")
    }

    @Test("forgetting the conversation starts the view over")
    func resetStartsOver() {
        let view = ClientProjection()
        oneTurn(view)
        var legacy = legacyTurn()
        legacy[1].text = "different"
        #expect(view.divergence(transcript: legacy, pendingApprovals: []) != nil)
        view.reset()
        #expect(view.envelopeCount == 0)
        #expect(view.turns.isEmpty)
        oneTurn(view)
        #expect(view.divergence(transcript: legacy, pendingApprovals: []) != nil,
                "the next conversation's divergences are its own")
    }
}

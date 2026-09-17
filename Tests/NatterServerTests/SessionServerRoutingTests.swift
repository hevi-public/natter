import Foundation
import NatterAgent
import NatterApprovals
import NatterConversation
import NatterProtocol
import NatterServer
import Testing

/// `receive(_:)`: what a client is allowed to claim it decided.
///
/// The idempotency-cache rows this suite used to carry (`idempotency`,
/// `differentMessageIDIsNotADuplicate`, `cacheEvicts`, `refusalIsReplayed`)
/// were dropped 2026-09-17 (owner review of PR #130, natter#TBD) along with
/// `IdempotencyCache` and `Ack.Result.duplicate` — nothing in this package
/// ever re-sent an envelope, so the cache was unreachable outside these tests
/// of itself. `MessageID` stays on `ClientEnvelope` as identity.
struct SessionServerRoutingTests {
    @Test("an utterance reaches the agent once, and is acknowledged")
    func utteranceRoutes() {
        let fixture = ServerFixture()
        let reception = fixture.server.receive(
            fixture.envelope(fixture.utterance("what time is it")),
            speech: fixture.quiet, now: ServerFixture.t0)
        #expect(reception.ack.isAccepted)
        // The harness write is an EFFECT: the host applies the list in order,
        // because the order is the behaviour (PR 5.3). So the send has not
        // happened yet.
        #expect(fixture.harness.sent.isEmpty)
        #expect(reception.effects.contains(.harnessSend("what time is it")))
        #expect(reception.effects.contains(.log("SEND what time is it")))
        #expect(fixture.server.inTurn)
    }
}

/// The spoken-answer rule, ADR 0010 §3. natter#81 is an approval that was granted
/// with nobody answering it; the multi-device version of that is every microphone
/// in the flat being able to say "yes", and this is what stops it.
@Suite(.tags(.security))
struct SpokenDecisionTests {
    private func ask(_ requestID: String = "req-1") -> PermissionAsk {
        PermissionAsk(
            requestID: requestID, toolName: "Bash", displayName: "Bash",
            inputSummary: "ls", rawArgument: "ls", askedAt: ServerFixture.t0)
    }

    /// Parks one ask on the user, so there is something a spoken "yes" could wrongly
    /// settle.
    private func park(_ fixture: ServerFixture) {
        _ = fixture.server.receive(
            fixture.envelope(fixture.utterance("list the folder")),
            speech: fixture.quiet, now: ServerFixture.t0)
        _ = fixture.server.handle(
            .harness(.permissionAsk(ask()), speech: fixture.quiet), now: ServerFixture.t0)
    }

    private func spokenYes(
        _ fixture: ServerFixture, from client: ClientID, capturedWhileSpeaking: Bool = false
    ) -> SessionServer.Reception {
        fixture.server.receive(
            fixture.envelope(.approvalDecision(ApprovalDecision(
                conversationID: ServerFixture.conversationID,
                approvalID: ApprovalID(rawValue: "req-1"), decision: .allowOnce,
                via: .voice, heardAt: ServerFixture.t0,
                capturedWhileSpeaking: capturedWhileSpeaking)), from: client),
            speech: fixture.quiet, now: ServerFixture.t0)
    }

    @Test("a spoken yes from the audio holder settles the ask")
    func holderMayAnswerOutLoud() {
        let fixture = ServerFixture()
        fixture.claimAudio(ServerFixture.mac)
        park(fixture)
        #expect(fixture.server.pendingApprovals.count == 1)
        let reception = spokenYes(fixture, from: ServerFixture.mac)
        #expect(reception.ack.isAccepted)
        #expect(fixture.server.pendingApprovals.isEmpty)
    }

    @Test("a spoken yes from a client that does not hold audio is refused and logged")
    func nonHolderMayNotAnswerOutLoud() {
        let fixture = ServerFixture()
        fixture.claimAudio(ServerFixture.mac)
        park(fixture)
        let reception = spokenYes(fixture, from: ServerFixture.phone)
        guard case .rejected(let notice) = reception.ack.result else {
            Issue.record("a non-holder's spoken answer must be refused: \(reception.ack.result)")
            return
        }
        #expect(notice.text.contains("microphone"))
        #expect(reception.effects == [
            .log("perm voice rejected [req-1] not the audio holder"),
        ])
        #expect(fixture.server.pendingApprovals.count == 1,
                "the ask is still the user's to answer")
    }

    @Test("a spoken yes captured while our own voice was playing is refused")
    func echoIsNotAnAnswer() {
        let fixture = ServerFixture()
        fixture.claimAudio(ServerFixture.mac)
        park(fixture)
        let reception = spokenYes(
            fixture, from: ServerFixture.mac, capturedWhileSpeaking: true)
        guard case .rejected = reception.ack.result else {
            Issue.record("an answer heard under the announcement must be refused")
            return
        }
        #expect(reception.effects == [
            .log("perm voice rejected [req-1] captured while speaking"),
        ])
        #expect(fixture.server.pendingApprovals.count == 1)
    }

    @Test("with nobody holding audio, no spoken answer is accepted at all")
    func freeRoleAcceptsNoSpokenAnswer() {
        let fixture = ServerFixture()
        park(fixture)
        #expect(!fixture.server.holdsAudio(ServerFixture.mac))
        let reception = spokenYes(fixture, from: ServerFixture.mac)
        guard case .rejected = reception.ack.result else {
            Issue.record("a free role has no holder, so nobody may answer out loud")
            return
        }
        #expect(fixture.server.pendingApprovals.count == 1)
    }

    @Test("a touched or typed answer needs no lease")
    func touchNeedsNoLease() {
        for via in [DecisionVia.touch, .typed] {
            let fixture = ServerFixture()
            park(fixture)
            let reception = fixture.server.receive(
                fixture.envelope(.approvalDecision(ApprovalDecision(
                    conversationID: ServerFixture.conversationID,
                    approvalID: ApprovalID(rawValue: "req-1"), decision: .allowOnce,
                    via: via, heardAt: nil, capturedWhileSpeaking: false)),
                    from: ServerFixture.phone),
                speech: fixture.quiet, now: ServerFixture.t0)
            #expect(reception.ack.isAccepted, "approvals are answerable by touch anywhere (\(via))")
            #expect(fixture.server.pendingApprovals.isEmpty)
        }
    }

    /// `DecisionVia` is wider than `DecisionSource` because the wire has to
    /// describe resolutions nobody gave (a standing rule, an interrupt, teardown,
    /// a timeout). A CLIENT claiming one of those would be constructing a decision
    /// with no human behind it, which is the shape natter#81 was.
    @Test("a client cannot claim a resolution nobody gave", arguments: [
        DecisionVia.policy, .interrupt, .teardown, .timeout,
    ])
    func nonHumanChannelsAreRefused(via: DecisionVia) {
        let fixture = ServerFixture()
        fixture.claimAudio(ServerFixture.mac)
        park(fixture)
        let reception = fixture.server.receive(
            fixture.envelope(.approvalDecision(ApprovalDecision(
                conversationID: ServerFixture.conversationID,
                approvalID: ApprovalID(rawValue: "req-1"), decision: .allowAlways,
                via: via, heardAt: nil, capturedWhileSpeaking: false))),
            speech: fixture.quiet, now: ServerFixture.t0)
        guard case .rejected = reception.ack.result else {
            Issue.record("via=\(via) is not a person and must be refused")
            return
        }
        #expect(fixture.server.pendingApprovals.count == 1)
        // Nothing to carry out but the trace line: the decision never reached
        // `ApprovalQueue.decide`, so there is no `.respond` to the agent either.
        #expect(reception.effects.count == 1)
    }
}

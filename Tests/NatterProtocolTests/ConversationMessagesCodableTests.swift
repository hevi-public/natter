import Foundation
import NatterProtocol
import Testing

/// Codable fixtures for the conversation messages added in PR 5.4 — one per
/// case, pinned as the JSON a peer will have to parse.
///
/// The fixtures are inline rather than in a file on purpose: the shape is the
/// claim, and it belongs next to the case it pins, where a change to it is
/// unmissable in the diff. Exhaustiveness is not left to vigilance either — the
/// `kind` switches below have no `default`, so a case added to `ServerMessage` or
/// `ClientMessage` fails to compile until it has a sample, and a row asserts that
/// every kind has one.
///
/// Encoded with sorted keys and `secondsSince1970`, which is what
/// `InProcessLink`'s codec will use (§B.6: "JSON lines, synthesized Codable
/// enums"). Synthesized Codable for enums with associated values nests the
/// payload under the case name and labels unlabelled values `_0`; that is the
/// wire format, so it is what the fixtures show.
struct ConversationMessagesCodableTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let conversationID = ConversationID(
        rawValue: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!)
    static let exchangeID = ExchangeID(
        rawValue: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!)
    static let clientID = ClientID(
        rawValue: UUID(uuidString: "33333333-3333-4333-8333-333333333333")!)
    static let approvalID = ApprovalID(rawValue: "req-1")
    static let messageID = MessageID(
        rawValue: UUID(uuidString: "44444444-4444-4444-8444-444444444444")!)
    static let leaseToken = LeaseToken(
        rawValue: UUID(uuidString: "55555555-5555-4555-8555-555555555555")!)
    static let leaseHolder = LeaseHolder(
        clientID: clientID, displayName: "iPhone", since: t0)

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    // MARK: server → client

    enum ServerKind: String, CaseIterable {
        case exchangeAccepted, exchangeWithdrawn, turnState, replyDelta, replyBlockDone
        case toolActivity, approvalRequested, approvalPhrased, approvalCancelled
        case approvalResolved, notice, stateCore, conversationFailed
        case ack, snapshot, leaseGranted, leaseRevoked, leaseHolderChanged
        case display
    }

    static func kind(_ message: ServerMessage) -> ServerKind {
        switch message {
        case .exchangeAccepted: return .exchangeAccepted
        case .exchangeWithdrawn: return .exchangeWithdrawn
        case .turnState: return .turnState
        case .replyDelta: return .replyDelta
        case .replyBlockDone: return .replyBlockDone
        case .toolActivity: return .toolActivity
        case .approvalRequested: return .approvalRequested
        case .approvalPhrased: return .approvalPhrased
        case .approvalCancelled: return .approvalCancelled
        case .approvalResolved: return .approvalResolved
        case .notice: return .notice
        case .stateCore: return .stateCore
        case .conversationFailed: return .conversationFailed
        case .ack: return .ack
        case .snapshot: return .snapshot
        case .leaseGranted: return .leaseGranted
        case .leaseRevoked: return .leaseRevoked
        case .leaseHolderChanged: return .leaseHolderChanged
        case .display: return .display
        }
    }

    struct Case<Message: Codable & Equatable & Sendable>: Sendable, CustomStringConvertible {
        let message: Message
        let json: String
        var description: String { json }
    }

    static let serverCases: [Case<ServerMessage>] = [
        Case(message: .exchangeAccepted(ExchangeAccepted(
            exchangeID: exchangeID, input: "what time is it",
            queuePosition: 0, acceptedAt: t0)),
            json: #"{"exchangeAccepted":{"_0":{"acceptedAt":1000000,"exchangeID":{"rawValue":"22222222-2222-4222-8222-222222222222"},"input":"what time is it","queuePosition":0}}}"#),
        Case(message: .exchangeWithdrawn(exchangeID, reason: .continuation),
             json: #"{"exchangeWithdrawn":{"_0":{"rawValue":"22222222-2222-4222-8222-222222222222"},"reason":"continuation"}}"#),
        Case(message: .turnState(TurnStateChange(
            exchangeID: exchangeID, state: .done(.interrupted), at: t0)),
            json: #"{"turnState":{"_0":{"at":1000000,"exchangeID":{"rawValue":"22222222-2222-4222-8222-222222222222"},"state":{"done":{"_0":"interrupted"}}}}}"#),
        Case(message: .replyDelta(ReplyDelta(
            exchangeID: exchangeID, blockIndex: 0, text: "It is half past four.")),
            json: #"{"replyDelta":{"_0":{"blockIndex":0,"exchangeID":{"rawValue":"22222222-2222-4222-8222-222222222222"},"text":"It is half past four."}}}"#),
        Case(message: .replyBlockDone(exchangeID, blockIndex: 1),
             json: #"{"replyBlockDone":{"_0":{"rawValue":"22222222-2222-4222-8222-222222222222"},"blockIndex":1}}"#),
        Case(message: .toolActivity(ToolActivity(
            exchangeID: exchangeID, toolName: "Bash", friendlyName: "a shell command",
            summary: "run ls Sources", phase: .started)),
            json: #"{"toolActivity":{"_0":{"exchangeID":{"rawValue":"22222222-2222-4222-8222-222222222222"},"friendlyName":"a shell command","phase":"started","summary":"run ls Sources","toolName":"Bash"}}}"#),
        Case(message: .approvalRequested(ApprovalRequest(
            id: approvalID, conversationID: conversationID, exchangeID: exchangeID,
            toolName: "Bash", friendlyName: "a shell command", summary: "ls",
            rawArgument: "ls", rawArgumentIsStructured: false,
            spokenAnnouncement: "The agent wants to run ls. Allow it?", askedAt: t0)),
            json: #"{"approvalRequested":{"_0":{"askedAt":1000000,"conversationID":{"rawValue":"11111111-1111-4111-8111-111111111111"},"exchangeID":{"rawValue":"22222222-2222-4222-8222-222222222222"},"friendlyName":"a shell command","id":{"rawValue":"req-1"},"rawArgument":"ls","rawArgumentIsStructured":false,"spokenAnnouncement":"The agent wants to run ls. Allow it?","summary":"ls","toolName":"Bash"}}}"#),
        Case(message: .approvalPhrased(approvalID, spokenAnnouncement: "The agent wants to list the current folder. Allow it?"),
             json: #"{"approvalPhrased":{"_0":{"rawValue":"req-1"},"spokenAnnouncement":"The agent wants to list the current folder. Allow it?"}}"#),
        Case(message: .approvalCancelled(approvalID, reason: "the agent withdrew the request"),
             json: #"{"approvalCancelled":{"_0":{"rawValue":"req-1"},"reason":"the agent withdrew the request"}}"#),
        Case(message: .approvalResolved(ApprovalResolved(
            id: approvalID, decision: .allowAlways, via: .voice, byClient: clientID, at: t0)),
            json: #"{"approvalResolved":{"_0":{"at":1000000,"byClient":{"rawValue":"33333333-3333-4333-8333-333333333333"},"decision":"allowAlways","id":{"rawValue":"req-1"},"via":"voice"}}}"#),
        Case(message: .notice(Notice(
            exchangeID: exchangeID, kind: .error, text: "claude error: (turn aborted)")),
            json: #"{"notice":{"_0":{"exchangeID":{"rawValue":"22222222-2222-4222-8222-222222222222"},"kind":"error","spoken":false,"text":"claude error: (turn aborted)"}}}"#),
        Case(message: .stateCore(StateCore(
            phase: .awaitingApproval, queueDepth: 1, pendingApprovals: 2,
            harness: HarnessInfo(sessionID: "s-1", resolvedModel: "claude-sonnet-4-6"))),
            json: #"{"stateCore":{"_0":{"harness":{"resolvedModel":"claude-sonnet-4-6","sessionID":"s-1"},"pendingApprovals":2,"phase":"awaitingApproval","queueDepth":1}}}"#),
        Case(message: .conversationFailed(reason: .harnessDied("exit 1")),
             json: #"{"conversationFailed":{"reason":{"harnessDied":{"_0":"exit 1"}}}}"#),
        // PR 6.1: the session-scoped half `SessionServer` itself produces.
        Case(message: .ack(Ack(messageID: messageID, result: .rejected(Notice(
            exchangeID: nil, kind: .warning,
            text: "Only the device holding the microphone can answer out loud.")))),
            json: #"{"ack":{"_0":{"messageID":{"rawValue":"44444444-4444-4444-8444-444444444444"},"result":{"rejected":{"_0":{"kind":"warning","spoken":false,"text":"Only the device holding the microphone can answer out loud."}}}}}}"#),
        Case(message: .snapshot(ConversationSnapshot(
            conversationID: conversationID, seq: Seq(rawValue: 7),
            transcript: [TranscriptEntry(role: .user, text: "what time is it", isComplete: true)],
            pendingApprovals: [],
            stateCore: StateCore(
                phase: .working, queueDepth: 1, pendingApprovals: 0, harness: nil),
            at: t0)),
            json: #"{"snapshot":{"_0":{"at":1000000,"conversationID":{"rawValue":"11111111-1111-4111-8111-111111111111"},"pendingApprovals":[],"seq":{"rawValue":7},"stateCore":{"pendingApprovals":0,"phase":"working","queueDepth":1},"transcript":[{"isComplete":true,"role":"user","text":"what time is it"}]}}}"#),
        Case(message: .leaseGranted(LeaseGrant(
            role: .audio, token: leaseToken, holder: clientID,
            grantedAt: t0, expiresAt: t0.addingTimeInterval(15), renewEvery: 5)),
            json: #"{"leaseGranted":{"_0":{"expiresAt":1000015,"grantedAt":1000000,"holder":{"rawValue":"33333333-3333-4333-8333-333333333333"},"renewEvery":5,"role":"audio","token":{"rawValue":"55555555-5555-4555-8555-555555555555"}}}}"#),
        Case(message: .leaseRevoked(role: .audio, reason: .takenOver(by: leaseHolder)),
             json: #"{"leaseRevoked":{"reason":{"takenOver":{"by":{"clientID":{"rawValue":"33333333-3333-4333-8333-333333333333"},"displayName":"iPhone","since":1000000}}},"role":"audio"}}"#),
        // `holder: nil` encodes as an ABSENT key, not as null — the role being
        // free is the default state and a decoder must read it from the gap.
        Case(message: .leaseHolderChanged(role: .audio, holder: nil),
             json: #"{"leaseHolderChanged":{"role":"audio"}}"#),
        // natter#202 phase A pinned this before anything produced it; since
        // phase B `SessionServer.showDisplay` is its one producer (see
        // `ServerMessage.display`'s doc comment, checked 2026-10-06).
        // `PanelID` conforms to `RawRepresentable` with a `String` raw
        // value, so its SYNTHESIZED `Codable` encodes as the bare string,
        // not `{"rawValue":…}` — unlike every UUID-backed identity newtype
        // in this file (`ConversationID` etc.), which is a plain struct and
        // encodes its one stored property under that name. `path: nil`
        // encodes as an absent key, the same rule as `leaseHolderChanged`'s
        // `holder` above.
        Case(message: .display(PanelID(rawValue: "p1"), .showDiff(path: nil)),
             json: #"{"display":{"_0":"p1","_1":{"showDiff":{}}}}"#),
    ]

    @Test("every ServerMessage case encodes to its pinned JSON", arguments: serverCases)
    func serverEncodes(_ sample: Case<ServerMessage>) throws {
        let encoded = String(decoding: try Self.encoder.encode(sample.message), as: UTF8.self)
        #expect(encoded == sample.json)
    }

    @Test("every ServerMessage case round-trips", arguments: serverCases)
    func serverRoundTrips(_ sample: Case<ServerMessage>) throws {
        let data = Data(sample.json.utf8)
        #expect(try Self.decoder.decode(ServerMessage.self, from: data) == sample.message)
    }

    @Test("every ServerMessage case has a fixture")
    func serverCasesAreExhaustive() {
        #expect(Set(Self.serverCases.map { Self.kind($0.message) }) == Set(ServerKind.allCases))
        #expect(Self.serverCases.count == ServerKind.allCases.count, "one each, no duplicates")
    }

    // MARK: client → server

    // `subscribe`, `unsubscribe`, `leaseClaim`, `leaseRenew` and `leaseRelease`
    // were removed from `ClientMessage` 2026-09-17 (owner review of PR #130,
    // natter#TBD): production never constructed any of them. `ClientKind` and
    // `clientCases` below shrink to the three cases that are actually sent.
    enum ClientKind: String, CaseIterable {
        case utterance, interrupt, approvalDecision
    }

    static func kind(_ message: ClientMessage) -> ClientKind {
        switch message {
        case .utterance: return .utterance
        case .interrupt: return .interrupt
        case .approvalDecision: return .approvalDecision
        }
    }

    static let clientCases: [Case<ClientMessage>] = [
        Case(message: .utterance(Utterance(
            conversationID: conversationID, exchangeID: exchangeID,
            text: "what time is it", source: .voice(segments: ["what time", "is it"]),
            capturedAt: t0)),
            json: #"{"utterance":{"_0":{"capturedAt":1000000,"conversationID":{"rawValue":"11111111-1111-4111-8111-111111111111"},"exchangeID":{"rawValue":"22222222-2222-4222-8222-222222222222"},"source":{"voice":{"segments":["what time","is it"]}},"text":"what time is it"}}}"#),
        Case(message: .interrupt(Interrupt(
            conversationID: conversationID, reason: .continuation(reclaim: exchangeID))),
            json: #"{"interrupt":{"_0":{"conversationID":{"rawValue":"11111111-1111-4111-8111-111111111111"},"reason":{"continuation":{"reclaim":{"rawValue":"22222222-2222-4222-8222-222222222222"}}}}}}"#),
        Case(message: .approvalDecision(ApprovalDecision(
            conversationID: conversationID, approvalID: approvalID, decision: .deny,
            via: .voice, heardAt: t0, capturedWhileSpeaking: false)),
            json: #"{"approvalDecision":{"_0":{"approvalID":{"rawValue":"req-1"},"capturedWhileSpeaking":false,"conversationID":{"rawValue":"11111111-1111-4111-8111-111111111111"},"decision":"deny","heardAt":1000000,"via":"voice"}}}"#),
    ]

    @Test("every ClientMessage case encodes to its pinned JSON", arguments: clientCases)
    func clientEncodes(_ sample: Case<ClientMessage>) throws {
        let encoded = String(decoding: try Self.encoder.encode(sample.message), as: UTF8.self)
        #expect(encoded == sample.json)
    }

    @Test("every ClientMessage case round-trips", arguments: clientCases)
    func clientRoundTrips(_ sample: Case<ClientMessage>) throws {
        let data = Data(sample.json.utf8)
        #expect(try Self.decoder.decode(ClientMessage.self, from: data) == sample.message)
    }

    @Test("every ClientMessage case has a fixture")
    func clientCasesAreExhaustive() {
        #expect(Set(Self.clientCases.map { Self.kind($0.message) }) == Set(ClientKind.allCases))
        #expect(Self.clientCases.count == ClientKind.allCases.count, "one each, no duplicates")
    }

    // MARK: the enums that travel inside them

    @Test("every TurnState round-trips, including the outcomes")
    func turnStatesRoundTrip() throws {
        let states: [TurnState] = [.queued, .sent, .streaming, .awaitingApproval]
            + TurnOutcome.allCases.map { TurnState.done($0) }
        for state in states {
            let data = try Self.encoder.encode(state)
            #expect(try Self.decoder.decode(TurnState.self, from: data) == state)
        }
    }

    @Test("the raw values every peer will match on are pinned", arguments: [
        (ConversationPhase.launching, "launching"), (.idle, "idle"), (.working, "working"),
        (.awaitingApproval, "awaitingApproval"), (.failed, "failed"),
    ])
    func phaseRawValues(phase: ConversationPhase, expected: String) {
        #expect(phase.rawValue == expected)
    }

    @Test("DecisionVia keeps every channel a resolution can arrive through", arguments: [
        (DecisionVia.voice, "voice"), (.touch, "touch"), (.typed, "typed"),
        (.policy, "policy"), (.interrupt, "interrupt"), (.teardown, "teardown"),
        (.timeout, "timeout"),
    ])
    func decisionViaRawValues(via: DecisionVia, expected: String) {
        #expect(via.rawValue == expected)
    }

    @Test("DecisionVia is wider than the channels a PERSON can answer through")
    func decisionViaIsWiderThanDecisionSource() {
        // The three a person can use are also the three `DecisionSource` has; the
        // rest describe resolutions nobody gave. Asserted here rather than in
        // NatterApprovals because this is the type that may be wider, and the
        // asymmetry is the point of natter#81 (a `DecisionInput` must not be
        // constructible for a decision nobody made).
        let human: Set<DecisionVia> = [.voice, .touch, .typed]
        let machine = Set(DecisionVia.allCases).subtracting(human)
        #expect(machine == [.policy, .interrupt, .teardown, .timeout])
    }
    // MARK: the envelopes they travel in (PR 6.1, §B.2)

    @Test("a ClientEnvelope encodes to its pinned JSON and round-trips")
    func clientEnvelope() throws {
        let envelope = ClientEnvelope(
            messageID: Self.messageID, clientID: Self.clientID, sentAt: Self.t0,
            body: .interrupt(Interrupt(
                conversationID: Self.conversationID, reason: .continuation(reclaim: Self.exchangeID))))
        let json = #"{"body":{"interrupt":{"_0":{"conversationID":{"rawValue":"11111111-1111-4111-8111-111111111111"},"reason":{"continuation":{"reclaim":{"rawValue":"22222222-2222-4222-8222-222222222222"}}}}}},"clientID":{"rawValue":"33333333-3333-4333-8333-333333333333"},"messageID":{"rawValue":"44444444-4444-4444-8444-444444444444"},"sentAt":1000000}"#
        #expect(String(decoding: try Self.encoder.encode(envelope), as: UTF8.self) == json)
        #expect(try Self.decoder.decode(ClientEnvelope.self, from: Data(json.utf8)) == envelope)
    }

    /// The two sequence spaces are separate keys, and an unset one is an absent
    /// key: a conversation event carries `seq` and no `sessionSeq`, and the
    /// reverse for a lease change. A decoder telling the two apart by which key
    /// is present is the point.
    @Test("a ServerEnvelope encodes to its pinned JSON and round-trips")
    func serverEnvelope() throws {
        let envelope = ServerEnvelope(
            seq: Seq(rawValue: 9), conversationID: Self.conversationID, at: Self.t0,
            body: .replyBlockDone(Self.exchangeID, blockIndex: 0))
        let json = #"{"at":1000000,"body":{"replyBlockDone":{"_0":{"rawValue":"22222222-2222-4222-8222-222222222222"},"blockIndex":0}},"conversationID":{"rawValue":"11111111-1111-4111-8111-111111111111"},"seq":{"rawValue":9}}"#
        #expect(String(decoding: try Self.encoder.encode(envelope), as: UTF8.self) == json)
        let decoded = try Self.decoder.decode(ServerEnvelope.self, from: Data(json.utf8))
        #expect(decoded == envelope)
        #expect(decoded.sessionSeq == nil)
    }

}

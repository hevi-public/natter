import Foundation
import NatterAgent
import NatterApprovals
import NatterConversation
import NatterProtocol

// SessionServer — the server side of the split (plan §1.1, §3 Phase 6.1;
// ADR 0003, ADR 0009).
//
// It owns what §1.1 lists: the conversations and the reducer that moves them, the
// agent harness, the subscriber table with per-subscriber cursors, a bounded
// replay ring, snapshot generation, the audio `LeaseTable`, the idempotency cache,
// and the routing of `ClientMessage`s — including the rule that a SPOKEN decision
// is only accepted from the client holding the audio lease (ADR 0010 §3).
//
// THREE things about its shape, all deliberate:
//
// 1. A `final class`, not yet an `actor`. ADR 0003 puts both halves on the
//    façade's executor at the pivot (6.3) — direct calls, no awaits — so that
//    G2 ("`handle` must never gain an `await`") and G3 ("`stop()` stays
//    await-free") hold through the PR that is hardest to verify. An actor today
//    would put an `await` on every line of `ChatEngine.handle`, which is the one
//    thing the pivot may not do. Nothing here is written in a way that an `actor`
//    would reject: no `nonisolated` state, no locks, no escaping closure that
//    captures `self`, and every method is synchronous. Flipping the keyword is
//    the whole change.
//
// 2. Every method takes `now` rather than holding a clock. Same rule as
//    `ConversationReducer` and `LeaseTable`: a server that cannot read the time is
//    a server a test can drive to a deadline instead of waiting for one.
//
// 3. `stateVersion` rather than a change callback. `ChatEngine` used to mark the
//    UI dirty from `didSet` on the conversation value it held; with the value in
//    here, a callback would have to be a closure mutating actor state from outside
//    the actor. A monotone counter the engine compares in
//    `flushSnapshotIfDirty` — exactly as it already compares
//    `TranscriptLog.revision` — is the same signal with none of that.
//
// What is NOT here yet, and why: persistence (7.4 owns the stores), more than one
// conversation (the dictionary is keyed and holds one; plurality is natter#16,
// and a second key with nothing to put in it would be a claim), and the
// `ServerListener` half of the transport (6.2/6.4).

/// One server process's worth of state. In-process today, a `natterd` with a
/// listener later; nothing here knows which.
public final class SessionServer {
    // MARK: configuration

    public struct Options: Sendable {
        /// Events kept per conversation for replay-from-cursor.
        public var replayCapacity: Int
        /// Envelopes remembered for idempotency.
        public var idempotencyCapacity: Int
        /// The in-process client claims the audio lease at start with a TTL longer
        /// than any session, and nothing renews it: there is one microphone, one
        /// process, and a lease that could expire mid-conversation would be a new
        /// way for the mic to go dead. A real TTL arrives with the second device,
        /// together with the renewal timer that makes it safe.
        public var audioLeaseTTL: TimeInterval

        public init(
            replayCapacity: Int = ReplayBuffer.defaultCapacity,
            idempotencyCapacity: Int = 512,
            audioLeaseTTL: TimeInterval = 60 * 60 * 24 * 365
        ) {
            self.replayCapacity = replayCapacity
            self.idempotencyCapacity = idempotencyCapacity
            self.audioLeaseTTL = audioLeaseTTL
        }
    }

    /// One conversation's server-side state: the reducer's value, its sequence
    /// counter, its ring, and the live agent session.
    private struct Hosted {
        var state: ConversationState
        var nextSeq: UInt64 = 1
        var ring: ReplayBuffer
        var harness: (any AgentHarness)?
    }

    /// A client attached to a conversation's event stream, with its own cursor.
    private final class Subscriber {
        /// Where this subscriber's envelopes go.
        ///
        /// `.stream` is §B.6's shape, which is what a socket connection will be fed
        /// from. `.direct` is the in-process one ADR 0003 confines to a single
        /// executor: the envelope is handed over inside this call, so the peer's
        /// view of the conversation is current before the event that changed it has
        /// finished being handled. PR 6.2 delivered through a stream and a task and
        /// the client's view lagged the server by one event on every turn; with the
        /// client's projection now the source of truth for the frame, that lag
        /// would be a frame published before its own cause.
        enum Sink {
            case stream(AsyncStream<ServerEnvelope>.Continuation)
            case direct(@Sendable (ServerEnvelope) -> Void)
        }

        let id: SubscriberID
        let clientID: ClientID
        let conversationID: ConversationID
        var cursor: Seq?
        let sink: Sink

        init(
            id: SubscriberID, clientID: ClientID, conversationID: ConversationID,
            cursor: Seq?, sink: Sink
        ) {
            self.id = id
            self.clientID = clientID
            self.conversationID = conversationID
            self.cursor = cursor
            self.sink = sink
        }

        func yield(_ envelope: ServerEnvelope) {
            switch sink {
            case .stream(let continuation): continuation.yield(envelope)
            case .direct(let deliver): deliver(envelope)
            }
        }

        /// Streams are finished explicitly on unsubscribe (the server owns their
        /// lifetime); a direct sink has nothing to end.
        func finish() {
            if case .stream(let continuation) = sink { continuation.finish() }
        }
    }

    public struct SubscriberID: Hashable, Sendable {
        public let rawValue: UUID
        public init(rawValue: UUID = UUID()) { self.rawValue = rawValue }
    }

    /// What `subscribe` hands back: the cursor to resume from and the stream.
    public struct Subscription: Sendable {
        public let id: SubscriberID
        public let envelopes: AsyncStream<ServerEnvelope>
    }

    /// What one client envelope produced: the answer, and whatever the host must
    /// carry out (the legacy effect list, same as `handle(_:)` returns).
    public struct Reception: Sendable {
        public let ack: Ack
        public let effects: [ConversationEffect]
    }

    private let options: Options
    private let harnessFactory: @Sendable () throws -> any AgentHarness
    private var conversations: [ConversationID: Hosted] = [:]
    private var subscribers: [SubscriberID: Subscriber] = [:]
    private var leases = LeaseTable()
    private var idempotency: IdempotencyCache
    private var nextSessionSeq: UInt64 = 1

    /// Bumped by every mutation of conversation state. The host compares it to
    /// decide whether a UI frame is owed — see the note at the top of this file.
    public private(set) var stateVersion: UInt64 = 0

    /// The only conversation there is. A convenience for the in-process host,
    /// which has one; every method below takes a `ConversationID` anyway.
    public let primaryConversationID: ConversationID

    public init(
        conversation: ConversationState,
        harnessFactory: @escaping @Sendable () throws -> any AgentHarness,
        options: Options = Options()
    ) {
        self.options = options
        self.harnessFactory = harnessFactory
        idempotency = IdempotencyCache(capacity: options.idempotencyCapacity)
        primaryConversationID = conversation.id
        conversations[conversation.id] = Hosted(
            state: conversation, ring: ReplayBuffer(capacity: options.replayCapacity))
    }

    // MARK: - the conversation, as the host still reads it
    //
    // Read-through accessors for what `ChatEngine` builds its snapshot, its
    // status and its cue inputs from. Each one is a field the engine used to own;
    // the ones marked CLIENT go away in 6.2/6.3 when the client stops needing the
    // server's copy, and the rest become `snapshot`/`stateCore` on the wire.

    public var transcript: TranscriptLog { state.transcript }
    public var claudeSessionID: String? { state.claudeSessionID }
    public var activeModel: String? { state.activeModel }
    public var pendingApprovals: [PermissionAsk] { state.approvals.pending }
    public var inTurn: Bool { state.inTurn }
    /// CLIENT (6.2): the TTS epoch a reply's sentences are queued under.
    public var turnEpoch: Int { state.turnEpoch }
    /// CLIENT (6.2): read by the continuation window.
    public var turnStartedAt: Date { state.turnStartedAt }
    /// CLIENT (6.2): the end-of-speech cue's accounting.
    public var turnSentenceCount: Int { state.turnSentenceCount }
    public var turnAudioFinishedCount: Int { state.turnAudioFinishedCount }
    public var endOfSpeechCuePending: Bool { state.endOfSpeechCuePending }

    private var state: ConversationState {
        get { conversations[primaryConversationID]!.state }
        set {
            conversations[primaryConversationID]!.state = newValue
            stateVersion &+= 1
        }
    }

    /// The highest `Seq` stamped so far; `Seq(0)` before the first event. A client
    /// whose cursor has reached it has been told everything.
    public var latestSeq: Seq { Seq(rawValue: conversations[primaryConversationID]!.nextSeq - 1) }

    /// The whole conversation at the current `Seq` (§B.5).
    public func snapshot(at now: Date) -> ConversationSnapshot {
        let hosted = conversations[primaryConversationID]!
        return ConversationSnapshot(
            conversationID: primaryConversationID,
            seq: Seq(rawValue: hosted.nextSeq - 1),
            transcript: hosted.state.transcript.turns.map(TranscriptEntry.init),
            pendingApprovals: hosted.state.approvals.pending.map {
                request(for: $0, in: hosted.state)
            },
            stateCore: hosted.state.stateCore(),
            at: now)
    }

    // MARK: - running the reducer

    /// One conversation event: runs `ConversationReducer`, stamps every
    /// `.emit(ServerMessage)` with the next `Seq`, appends it to the ring, fans it
    /// out to the subscribers — and returns the rest for the host to carry out, in
    /// order.
    ///
    /// The split of effects is the whole of 6.1's behaviour change: the wire
    /// messages stop being dropped on the floor (PR 5.4 emitted them and
    /// `ChatEngine.apply` ignored them) and the rest is handed back byte-for-byte
    /// as before, so the trace and every golden are unchanged.
    public func handle(_ event: ConversationEvent, now: Date) -> [ConversationEffect] {
        var hosted = conversations[primaryConversationID]!
        let effects = ConversationReducer.reduce(&hosted.state, event, now: now)
        conversations[primaryConversationID] = hosted
        stateVersion &+= 1
        return publish(effects, now: now)
    }

    /// Stamps, rings and fans out the `.emit`s, drops the `.status`es, and returns
    /// everything else untouched and in the same order.
    ///
    /// `.status` is absorbed here since PR 6.3, for the same reason `.emit` is: it
    /// is no longer something the host does. §B.7 has the CLIENT composing its
    /// `ChatStatus` from `stateCore.phase` plus its own audio facts, and a status
    /// the server pushed at the host as well would be a second producer of the one
    /// value the app displays. The effect stays in the reducer's vocabulary because
    /// the transition table and its golden describe the conversation's own view of
    /// its phase — `stateCore` is the wire form of exactly that, and the two are
    /// emitted together on every row.
    private func publish(_ effects: [ConversationEffect], now: Date) -> [ConversationEffect] {
        var rest: [ConversationEffect] = []
        rest.reserveCapacity(effects.count)
        for effect in effects {
            switch effect {
            case .emit(let message): broadcast(message, now: now)
            case .status: break
            default: rest.append(effect)
            }
        }
        return rest
    }

    /// Stamps one conversation-scoped message and sends it to every subscriber of
    /// that conversation.
    private func broadcast(_ message: ServerMessage, now: Date) {
        var hosted = conversations[primaryConversationID]!
        let envelope = ServerEnvelope(
            seq: Seq(rawValue: hosted.nextSeq),
            conversationID: primaryConversationID,
            at: now,
            body: message)
        hosted.nextSeq += 1
        hosted.ring.append(envelope)
        conversations[primaryConversationID] = hosted
        deliver(envelope, toSubscribersOf: primaryConversationID)
    }

    /// Sends one session-scoped message (an ack, a lease change) to one client's
    /// subscriptions. Unsequenced in the conversation's space — replaying
    /// somebody else's lease change to a late subscriber would be telling it about
    /// another device's session (§B.5).
    private func send(_ message: ServerMessage, to client: ClientID, now: Date) {
        let envelope = ServerEnvelope(
            sessionSeq: SessionSeq(rawValue: nextSessionSeq), at: now, body: message)
        nextSessionSeq += 1
        for subscriber in subscribers.values where subscriber.clientID == client {
            subscriber.yield(envelope)
        }
    }

    private func broadcastToAll(_ message: ServerMessage, now: Date) {
        let envelope = ServerEnvelope(
            sessionSeq: SessionSeq(rawValue: nextSessionSeq), at: now, body: message)
        nextSessionSeq += 1
        for subscriber in subscribers.values { subscriber.yield(envelope) }
    }

    private func deliver(_ envelope: ServerEnvelope, toSubscribersOf id: ConversationID) {
        for subscriber in subscribers.values where subscriber.conversationID == id {
            subscriber.yield(envelope)
            if let seq = envelope.seq { subscriber.cursor = seq }
        }
    }

    // MARK: - subscribers and replay

    /// Attaches a client to a conversation's event stream (§B.5).
    ///
    /// A cursor inside the ring is caught up event by event; anything else — nil,
    /// or older than the ring's head — gets a `snapshot` first and the live stream
    /// after it. The catch-up envelopes are yielded into the stream BEFORE this
    /// returns, so a consumer that starts iterating afterwards sees them in order
    /// with whatever arrives next.
    public func subscribe(
        _ request: Subscribe, from client: ClientID, now: Date
    ) -> Subscription {
        let (stream, continuation) = AsyncStream<ServerEnvelope>.makeStream()
        let id = attach(request, from: client, now: now, sink: .stream(continuation))
        return Subscription(id: id, envelopes: stream)
    }

    /// The same subscription, delivered by a synchronous hand-off instead of
    /// through a stream — the in-process client (PR 6.3; see `Subscriber.Sink`).
    /// The catch-up envelopes are delivered BEFORE this returns, so the caller is
    /// up to date the moment it has a subscriber id.
    @discardableResult
    public func subscribe(
        _ request: Subscribe, from client: ClientID, now: Date,
        deliver: @escaping @Sendable (ServerEnvelope) -> Void
    ) -> SubscriberID {
        attach(request, from: client, now: now, sink: .direct(deliver))
    }

    private func attach(
        _ request: Subscribe, from client: ClientID, now: Date, sink: Subscriber.Sink
    ) -> SubscriberID {
        let id = SubscriberID()
        let hosted = conversations[request.conversationID]
        let subscriber = Subscriber(
            id: id, clientID: client, conversationID: request.conversationID,
            cursor: request.cursor, sink: sink)
        subscribers[id] = subscriber
        guard let hosted else {
            subscriber.finish()
            return id
        }
        if let caughtUp = hosted.ring.events(after: request.cursor) {
            for envelope in caughtUp {
                subscriber.yield(envelope)
                subscriber.cursor = envelope.seq
            }
        } else {
            let snapshot = self.snapshot(at: now)
            subscriber.yield(ServerEnvelope(
                conversationID: request.conversationID, at: now, body: .snapshot(snapshot)))
            subscriber.cursor = snapshot.seq
        }
        return id
    }

    /// Detaches a subscriber and finishes its stream. Explicit, unlike the
    /// client's own view-state stream (H2): the server owns these streams'
    /// lifetimes, so ending one is a decision rather than a deinit.
    public func unsubscribe(_ id: SubscriberID) {
        subscribers.removeValue(forKey: id)?.finish()
    }

    public var subscriberCount: Int { subscribers.count }

    // MARK: - the audio lease (ADR 0010 §3, §D.3)

    /// Claims a role. A granted claim is told to the new holder, a displaced
    /// holder is told it lost the role, and the change is broadcast to everyone —
    /// §D.3's "the new holder speaks a notice so the silent device does not read
    /// as broken" is the client's half of this.
    @discardableResult
    public func claim(
        _ claim: LeaseClaim, from client: ClientID, name: String, now: Date
    ) -> LeaseTable.ClaimResult {
        let result = leases.claim(claim, from: client, name: name, now: now)
        switch result {
        case .granted(let grant, let displaced):
            if let displaced {
                send(.leaseRevoked(
                    role: claim.role,
                    reason: .takenOver(by: leases.holder(of: claim.role)!)),
                     to: displaced.clientID, now: now)
            }
            send(.leaseGranted(grant), to: client, now: now)
            broadcastToAll(
                .leaseHolderChanged(role: claim.role, holder: leases.holder(of: claim.role)),
                now: now)
        case .held:
            break
        }
        return result
    }

    public func renewLease(_ token: LeaseToken, now: Date) -> LeaseGrant? {
        guard let grant = leases.renew(token, now: now) else { return nil }
        send(.leaseGranted(grant), to: grant.holder, now: now)
        return grant
    }

    @discardableResult
    public func releaseLease(_ token: LeaseToken, now: Date) -> ClientID? {
        guard let role = leases.role(of: token), let client = leases.release(token) else {
            return nil
        }
        send(.leaseRevoked(role: role, reason: .released), to: client, now: now)
        broadcastToAll(.leaseHolderChanged(role: role, holder: nil), now: now)
        return client
    }

    /// The server's coarse tick (§D.3). Frees what has run out and says so; it
    /// never reassigns the role, because "the server never auto-assigns a
    /// microphone".
    @discardableResult
    public func expireLeases(now: Date) -> [ClientRole] {
        let lost = leases.expire(now: now)
        for (role, holder) in lost {
            send(.leaseRevoked(role: role, reason: .expired), to: holder.clientID, now: now)
            broadcastToAll(.leaseHolderChanged(role: role, holder: nil), now: now)
        }
        return lost.map(\.role)
    }

    public func holdsAudio(_ client: ClientID) -> Bool { leases.holds(client, .audio) }

    public var audioHolder: LeaseHolder? { leases.holder(of: .audio) }

    // MARK: - routing client messages (§B.3)

    /// One client envelope. Idempotent by `MessageID`, and the only place the
    /// spoken-answer rule is enforced.
    ///
    /// `speech` is the transitional parameter ADR 0009 already carries on
    /// `ConversationEvent`: the reducer needs the client's TTS epoch and whether
    /// audio is playing, and §1.3 keeps both off the wire. It goes when the client
    /// owns its own epoch comparison (6.3).
    public func receive(
        _ envelope: ClientEnvelope, speech: SpeechFacts, now: Date
    ) -> Reception {
        if let cached = idempotency.cached(envelope.messageID) {
            // A repeat of something that was REFUSED replays the refusal, because
            // the client needs the reason a second time; a repeat of something
            // that landed is told so and nothing is run again.
            if case .rejected = cached.result {
                return Reception(ack: cached, effects: [])
            }
            let ack = Ack(messageID: envelope.messageID, result: .duplicate)
            send(.ack(ack), to: envelope.clientID, now: now)
            return Reception(ack: ack, effects: [])
        }
        let reception = execute(envelope, speech: speech, now: now)
        idempotency.record(reception.ack)
        send(.ack(reception.ack), to: envelope.clientID, now: now)
        return reception
    }

    private func execute(
        _ envelope: ClientEnvelope, speech: SpeechFacts, now: Date
    ) -> Reception {
        let accepted = Ack(messageID: envelope.messageID, result: .accepted)
        switch envelope.body {
        case .utterance(let utterance):
            return Reception(
                ack: accepted,
                effects: handle(.send(
                    utterance: utterance.text, exchangeID: utterance.exchangeID,
                    speech: speech), now: now))

        case .interrupt(let interrupt):
            switch interrupt.reason {
            case .bargeIn(let cause):
                return Reception(
                    ack: accepted,
                    effects: handle(.bargeIn(cause: cause, speech: speech), now: now))
            case .continuation:
                // `restoringSegments` is the client's count of finalized segments
                // and exists only for the trace line, so it does not travel on the
                // wire; the engine still calls `handle(.continuation(…))` directly
                // until 6.3 gives the client the line.
                return Reception(
                    ack: Ack(messageID: envelope.messageID, result: .rejected(Notice(
                        exchangeID: nil, kind: .warning,
                        text: "Continuation repair is not routed over the wire yet."))),
                    effects: [])
            }

        case .approvalDecision(let decision):
            return approvalDecision(decision, envelope: envelope, now: now)

        case .subscribe, .unsubscribe, .leaseClaim, .leaseRenew, .leaseRelease:
            // Session-level messages have their own typed entry points above,
            // because each hands something back that an `Ack` cannot carry: a
            // stream, a grant, a refusal naming the holder. Routing them through
            // here as well would be a second way to do the same thing.
            return Reception(
                ack: Ack(messageID: envelope.messageID, result: .rejected(Notice(
                    exchangeID: nil, kind: .warning,
                    text: "Session messages are not routed through receive()."))),
                effects: [])
        }
    }

    /// A human's answer to one ask, with the rule ADR 0010 §3 exists for.
    ///
    /// A SPOKEN decision is accepted only from the client that holds the audio
    /// lease, and never from one whose words were captured while our own voice was
    /// playing. Both are refused with an `Ack`, so the decision never reaches
    /// `ApprovalQueue.decide` at all: natter#81 is that an ask was approved with
    /// nobody answering it, and the cheapest guarantee against the multi-device
    /// version of that is that a non-holder's "yes" is not a decision anywhere in
    /// the system. The client's own announcement-echo window stays as defence in
    /// depth, in front of this.
    private func approvalDecision(
        _ decision: ApprovalDecision, envelope: ClientEnvelope, now: Date
    ) -> Reception {
        if decision.via == .voice {
            if !holdsAudio(envelope.clientID) {
                return refuseVoice(
                    decision, envelope: envelope, now: now,
                    why: "not the audio holder",
                    notice: "Only the device holding the microphone can answer out loud.")
            }
            if decision.capturedWhileSpeaking {
                return refuseVoice(
                    decision, envelope: envelope, now: now,
                    why: "captured while speaking",
                    notice: "That was heard while the question was still being read out.")
            }
        }
        guard let source = source(of: decision.via) else {
            // `policy`, `interrupt`, `teardown` and `timeout` are resolutions
            // nobody gave. A client claiming one would be constructing a decision
            // with no human behind it, which is exactly what `DecisionSource`
            // refuses to be able to express (natter#81).
            return Reception(
                ack: Ack(messageID: envelope.messageID, result: .rejected(Notice(
                    exchangeID: nil, kind: .warning,
                    text: "A client cannot answer on behalf of nobody."))),
                effects: [.log(
                    "perm voice rejected [\(decision.approvalID.rawValue.prefix(8))]"
                    + " via=\(decision.via.rawValue) (not a human channel)")])
        }
        return Reception(
            ack: Ack(messageID: envelope.messageID, result: .accepted),
            effects: handle(.decision(DecisionInput(
                requestID: decision.approvalID.rawValue,
                decision: decision.decision,
                source: source)), now: now))
    }

    private func refuseVoice(
        _ decision: ApprovalDecision, envelope: ClientEnvelope, now: Date,
        why: String, notice: String
    ) -> Reception {
        Reception(
            ack: Ack(messageID: envelope.messageID, result: .rejected(Notice(
                exchangeID: nil, kind: .warning, text: notice))),
            effects: [.log(
                "perm voice rejected [\(decision.approvalID.rawValue.prefix(8))] \(why)")])
    }

    /// The wire's `DecisionVia` → the narrow set of channels a PERSON answers
    /// through. nil for every case that is not a person, which is the asymmetry
    /// `DecisionVia`'s doc describes and a test asserts.
    private func source(of via: DecisionVia) -> DecisionSource? {
        switch via {
        case .voice: return .voice
        case .typed: return .typed
        case .touch: return .ui
        case .policy, .interrupt, .teardown, .timeout: return nil
        }
    }

    /// The wire form of a parked ask, for `snapshot`. The same composition the
    /// reducer uses for `approvalRequested` — `spokenAnnouncement` comes from
    /// `ApprovalPhrasing`, the one producer (ADR 0010 §1).
    private func request(
        for ask: PermissionAsk, in state: ConversationState
    ) -> ApprovalRequest {
        ApprovalRequest(
            id: ApprovalID(rawValue: ask.requestID),
            conversationID: state.id,
            exchangeID: state.currentExchangeID,
            toolName: ask.toolName,
            friendlyName: ask.friendlyName,
            summary: ask.inputSummary,
            rawArgument: ask.rawArgument,
            rawArgumentIsStructured: ask.rawArgumentIsStructured,
            spokenAnnouncement: ask.spokenAnnouncement,
            askedAt: ask.askedAt)
    }

    // MARK: - the agent harness

    /// Builds and launches the agent session, returning its event stream for the
    /// host's pump. The harness is the SERVER's now (§1.4: "`claude: ClaudeStream?`
    /// → `HarnessSession` owned per conversation — the thing that becomes
    /// plural"); the pump stays where it was, so the events still reach one serial
    /// loop in the order they arrived.
    public func launchHarness() throws -> AsyncStream<HarnessEvent> {
        let harness = try harnessFactory()
        conversations[primaryConversationID]!.harness = harness
        return harness.events
    }

    public func harnessSend(_ utterance: String) {
        conversations[primaryConversationID]?.harness?.send(utterance)
    }

    public func harnessRespond(permission requestID: String, allow: Bool, message: String?) {
        conversations[primaryConversationID]?.harness?
            .respond(permission: requestID, allow: allow, message: message)
    }

    public func harnessInterrupt() {
        conversations[primaryConversationID]?.harness?.interrupt()
    }

    public func shutdownHarness() {
        conversations[primaryConversationID]?.harness?.shutdown()
        conversations[primaryConversationID]?.harness = nil
    }

    // MARK: - what the host still reaches in directly
    //
    // Each of these is one statement `ChatEngine` used to write against the value
    // it owned, in a position the trace depends on. They are methods rather than a
    // settable `state` so the list of them IS the list of what 6.2 and 6.3 have
    // left to move — an engine that can write any field would leave nothing to
    // count.

    /// CLIENT (6.2): the single place `turnSentenceCount` is incremented, so the
    /// end-of-speech cue's accounting cannot drift from what was queued.
    public func noteSentenceQueued() { state.turnSentenceCount += 1 }

    /// CLIENT (6.2): one reply sentence finished playing.
    public func noteReplyAudioFinished() { state.turnAudioFinishedCount += 1 }

    /// CLIENT (6.2): the "your turn" cue has fired (or a barge-in disarmed it).
    public func clearEndOfSpeechCue() { state.endOfSpeechCuePending = false }

    /// The `ApprovalEffect.openTurn` the host applies: opens the exchange's turn
    /// pair if the reply has produced anything.
    ///
    /// Tells the subscribers too, since PR 6.3 — the same `turnState(.streaming)`
    /// the reducer's own `openTurns` helper emits, for the same reason (§D.2: "the
    /// turn has produced something"). Before the cutover this accessor appended a
    /// row to the server's transcript that no client was ever told about, which a
    /// client deriving its view from the wire would simply not have.
    public func openTurns(now: Date) {
        guard !state.turnsAppended else { return }
        state.openTurns()
        guard let exchangeID = state.currentExchangeID else { return }
        broadcast(.turnState(TurnStateChange(
            exchangeID: exchangeID, state: .streaming, at: now)), now: now)
    }

    // INV-TRANSCRIPT-one-producer-per-row: see docs/invariants/INV-TRANSCRIPT-one-producer-per-row.md
    /// One transcript line the host appends, told to every subscriber in the same
    /// breath (PR 6.3).
    ///
    /// The rule this enforces is "one producer per transcript row, emitting where it
    /// appends": the reducer emits the rows it appends itself (a tool activity, a
    /// `[interrupted]`, an agent error), and everything the HOST appends — the
    /// approval queue's `.notice` effects and the local-voice install progress — goes
    /// through here. Before it, the reducer emitted the approval notices while
    /// `handle` was still running and the host appended the row afterwards, so the
    /// two copies of the transcript disagreed about the ORDER of a notice and the
    /// assistant row above it (found by the strict comparison the cutover enabled,
    /// not by reasoning).
    public func postNotice(_ text: String, now: Date) {
        state.appendNotice(text)
        broadcast(.notice(Notice(exchangeID: state.currentExchangeID, kind: .info, text: text)),
                  now: now)
    }

    /// Teardown's deny-all. It keeps its own entry point rather than going through
    /// the reducer because `ChatEngine.stopInternal` is a field-by-field teardown
    /// the pivot deletes, and the one thing about its order that must not move —
    /// answer the agent, THEN kill the process — is stated there.
    ///
    /// One `approvalResolved(via: .teardown)` per refused ask since PR 6.3: a
    /// resolution nobody gave, exactly like the reducer's `.interrupt` batch, and
    /// the only way a client that derives `pendingApprovals` from the wire learns
    /// that the questions on its screen are gone. `DecisionVia.teardown` exists for
    /// precisely this and had no producer until now.
    public func denyAllApprovals(
        reason: String, message: String, note: String?, now: Date
    ) -> [ApprovalEffect] {
        var copy = state
        let refused = copy.approvals.pending
        let effects = copy.approvals.denyAll(reason: reason, message: message, note: note)
        state = copy
        guard !refused.isEmpty else { return effects }
        for ask in refused {
            broadcast(.approvalResolved(NatterProtocol.ApprovalResolved(
                id: ApprovalID(rawValue: ask.requestID), decision: .deny,
                via: .teardown, byClient: nil, at: now)), now: now)
        }
        broadcast(.stateCore(state.stateCore()), now: now)
        return effects
    }

    /// Teardown's last transcript mutation: close the open assistant row and end
    /// the turn.
    ///
    /// `markAssistantTurnComplete()` + `inTurn = false` as two statements before PR
    /// 6.3, and silent. It has to be told now, because the row it completes is one
    /// the app keeps: `stop()` returns the CLIENT's transcript (it is the copy the
    /// app's mirror and its store record are built from), and a completion that
    /// never reached the wire would have the app persist its last assistant turn as
    /// unfinished — the drift `ChatEngine.stop()`'s field-capture comment is about.
    /// An open assistant row implies a live exchange (every other path completes it
    /// first), so `.done(.interrupted)` is the honest rendering: the user ended the
    /// session mid-turn.
    public func closeTurnAtStop(now: Date) {
        let exchangeID = state.currentExchangeID
        let hadOpenRow = state.currentAssistantTurnID != nil
        state.markAssistantTurnComplete()
        state.inTurn = false
        state.currentExchangeID = nil
        guard hadOpenRow, let exchangeID else { return }
        broadcast(.turnState(TurnStateChange(
            exchangeID: exchangeID, state: .done(.interrupted), at: now)), now: now)
    }

    public func resetApprovals() { state.approvals.reset() }

    public func clearInterruptAcks() { state.pendingInterruptAcks = 0 }
}

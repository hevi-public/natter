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
// replay ring, snapshot generation, the audio `LeaseTable`, and the routing of
// `ClientMessage`s — including the rule that a SPOKEN decision is only accepted
// from the client holding the audio lease (ADR 0010 §3). The idempotency cache
// §B.1 asked for (`MessageID` → cached `Ack`) was removed 2026-09-17 (owner
// review of PR #130, natter#TBD) as unreachable — nothing in this package ever
// re-sends an envelope, so `Ack.Result.duplicate` never fired outside its own
// tests (the case itself lingered in `Envelopes.swift` until 2026-09-24).
// `MessageID` stays on `ClientEnvelope` as identity, and `.rejected` stays as
// the vehicle for ADR 0010 §3's refusal.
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
//    the actor. A monotone counter — bumped on every mutation below — was meant to
//    be the replacement, compared by the host the way `TranscriptLog.revision` was.
//    It has no production reader, and (as of 2026-09-17, when the idempotency
//    cache that was its last test reader came out — natter#TBD) no test reader
//    either: `VoiceSession.swift:128` says so directly ("The server's
//    `stateVersion` is no longer one of them: nothing server-side feeds a frame
//    directly any more, it arrives as envelopes") — the host derives dirtiness
//    from `ClientProjection.version`/`VoiceClient.viewVersion` instead, both fed
//    by the wire. Kept rather than deleted despite that: it is still the
//    accurate "did this mutate the conversation" signal the doc above describes,
//    and nothing in this file's removal list named it.
//
// What is NOT here yet, and why: persistence (7.4 owns the stores), more than one
// conversation (the dictionary is keyed and holds one; plurality is natter#16,
// and a second key with nothing to put in it would be a claim), and a listener
// half of the transport — the `ServerListener` protocol 6.2 added for it was
// removed 2026-09-17 as unreachable (natter#TBD) alongside the rest of the async
// transport family; a socket transport re-adds the shape it names.

/// One server process's worth of state. In-process today, a `natterd` with a
/// listener later; nothing here knows which.
public final class SessionServer {
    // MARK: configuration

    public struct Options: Sendable {
        /// Events kept per conversation for replay-from-cursor.
        public var replayCapacity: Int
        /// The in-process client claims the audio lease at start with a TTL longer
        /// than any session, and nothing renews it: there is one microphone, one
        /// process, and a lease that could expire mid-conversation would be a new
        /// way for the mic to go dead. A real TTL arrives with the second device,
        /// together with the renewal timer that makes it safe.
        public var audioLeaseTTL: TimeInterval

        public init(
            replayCapacity: Int = ReplayBuffer.defaultCapacity,
            audioLeaseTTL: TimeInterval = 60 * 60 * 24 * 365
        ) {
            self.replayCapacity = replayCapacity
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
        /// The agent session this conversation had before this server existed (a
        /// restored conversation's stored id), resumed by a launch only until the
        /// harness reports one of its own — see `launchHarness`.
        var seedSessionID: String?
    }

    /// A client attached to a conversation's event stream, with its own cursor.
    ///
    /// `deliver` hands the envelope over inside the same call that produced it —
    /// the in-process client (ADR 0003 confines both halves to one executor): the
    /// peer's view of the conversation is current before the event that changed
    /// it has finished being handled. PR 6.2 delivered through an `AsyncStream`
    /// and a task and the client's view lagged the server by one event on every
    /// turn; with the client's projection now the source of truth for the frame,
    /// that lag would be a frame published before its own cause. The
    /// `AsyncStream`-backed sink a socket connection would need (§B.6) was
    /// removed 2026-09-17 as unreachable — natter#TBD tracks bringing it back
    /// alongside the rest of the async transport family.
    private final class Subscriber {
        let id: SubscriberID
        let clientID: ClientID
        let conversationID: ConversationID
        var cursor: Seq?
        let deliver: @Sendable (ServerEnvelope) -> Void

        init(
            id: SubscriberID, clientID: ClientID, conversationID: ConversationID,
            cursor: Seq?, deliver: @escaping @Sendable (ServerEnvelope) -> Void
        ) {
            self.id = id
            self.clientID = clientID
            self.conversationID = conversationID
            self.cursor = cursor
            self.deliver = deliver
        }

        func yield(_ envelope: ServerEnvelope) { deliver(envelope) }
    }

    public struct SubscriberID: Hashable, Sendable {
        public let rawValue: UUID
        public init(rawValue: UUID = UUID()) { self.rawValue = rawValue }
    }

    /// What one client envelope produced: the answer, and whatever the host must
    /// carry out (the legacy effect list, same as `handle(_:)` returns).
    public struct Reception: Sendable {
        public let ack: Ack
        public let effects: [ConversationEffect]
    }

    private let options: Options
    private let harnessFactory: @Sendable (_ resumeSessionID: String?) throws -> any AgentHarness
    private var conversations: [ConversationID: Hosted] = [:]
    private var subscribers: [SubscriberID: Subscriber] = [:]
    private var leases = LeaseTable()
    private var nextSessionSeq: UInt64 = 1

    /// Bumped by every mutation of conversation state — see the note at the top
    /// of this file for what reads it today (nothing in production).
    public private(set) var stateVersion: UInt64 = 0

    /// The only conversation there is. A convenience for the in-process host,
    /// which has one; every method below takes a `ConversationID` anyway.
    public let primaryConversationID: ConversationID

    /// `resumeSessionID` is the agent session a restored conversation already has
    /// (nil for a new one). `harnessFactory` is handed, at every launch, the id that
    /// launch must resume — see `launchHarness` for which one that is.
    public init(
        conversation: ConversationState,
        resumeSessionID: String? = nil,
        harnessFactory: @escaping @Sendable (_ resumeSessionID: String?) throws -> any AgentHarness,
        options: Options = Options()
    ) {
        self.options = options
        self.harnessFactory = harnessFactory
        primaryConversationID = conversation.id
        conversations[conversation.id] = Hosted(
            state: conversation, ring: ReplayBuffer(capacity: options.replayCapacity),
            seedSessionID: resumeSessionID)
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

    /// What the host may hand `handle` directly: every `ConversationEvent` except
    /// `.decision` (natter#140).
    ///
    /// A person's answer reaches the reducer only through `receive`, on the far
    /// side of ADR 0010 §3's rule: a spoken answer only from the audio-lease holder
    /// and never one captured while our own voice was playing, and no `DecisionVia`
    /// that no person gives. While `handle` took a `ConversationEvent`, any caller
    /// could build a `DecisionInput` and skip all three. With this type, that
    /// shortcut does not compile.
    ///
    /// The cases mirror `ConversationEvent`'s one for one, so a call site reads the
    /// same as before (`handle(.harness(…))`). A case added to `ConversationEvent`
    /// cannot reach the reducer from the host until it is added here too, so a new
    /// case is blocked until someone adds it.
    public enum HostEvent: Sendable {
        case harness(HarnessEvent, speech: SpeechFacts)
        /// `origin` has no default here, nor has `ConversationEvent.send`'s: a
        /// caller that forgot to say where the utterance came from would mark the
        /// turn as unknown without anything noticing (natter#243), and this is the
        /// one way a send reaches the reducer in production. It is optional only
        /// so a caller that genuinely does not know can say `nil`.
        case send(utterance: String, exchangeID: ExchangeID, speech: SpeechFacts,
                  origin: TurnOrigin?)
        case bargeIn(cause: String, speech: SpeechFacts)
        case continuation(cause: String, restoringSegments: Int)
        case narrated(requestID: String, phrase: String?)

        var conversationEvent: ConversationEvent {
            switch self {
            case .harness(let event, let speech):
                return .harness(event, speech: speech)
            case .send(let utterance, let exchangeID, let speech, let origin):
                return .send(
                    utterance: utterance, exchangeID: exchangeID, speech: speech, origin: origin)
            case .bargeIn(let cause, let speech):
                return .bargeIn(cause: cause, speech: speech)
            case .continuation(let cause, let restoringSegments):
                return .continuation(cause: cause, restoringSegments: restoringSegments)
            case .narrated(let requestID, let phrase):
                return .narrated(requestID: requestID, phrase: phrase)
            }
        }
    }

    /// One conversation event from the host: runs `ConversationReducer`, stamps
    /// every `.emit(ServerMessage)` with the next `Seq`, appends it to the ring,
    /// fans it out to the subscribers — and returns the rest for the host to carry
    /// out, in order.
    ///
    /// The split of effects is the whole of 6.1's behaviour change: the wire
    /// messages stop being dropped on the floor (PR 5.4 emitted them and
    /// `ChatEngine.apply` ignored them) and the rest is handed back byte-for-byte
    /// as before, so the trace and every golden are unchanged.
    public func handle(_ event: HostEvent, now: Date) -> [ConversationEffect] {
        reduce(event.conversationEvent, now: now)
    }

    /// The one place the conversation moves. `handle` reaches it with a host
    /// event; `approvalDecision` reaches it with the `.decision` that only it may
    /// build.
    private func reduce(_ event: ConversationEvent, now: Date) -> [ConversationEffect] {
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

    /// Attaches a client to a conversation's event stream (§B.5), delivered by a
    /// synchronous hand-off — the in-process client (PR 6.3; see `Subscriber`'s
    /// doc). A cursor inside the ring is caught up event by event; anything
    /// else — nil, or older than the ring's head — gets a `snapshot` first and
    /// the live stream after it. The catch-up envelopes are delivered BEFORE
    /// this returns, so the caller is up to date the moment it has a subscriber
    /// id.
    ///
    /// The `AsyncStream`-returning overload PR 6.2 added — what a socket
    /// connection would be fed from — was removed 2026-09-17 as unreachable
    /// (natter#TBD, alongside the rest of the async transport family): nothing
    /// but its own tests ever called it.
    @discardableResult
    public func subscribe(
        _ request: Subscribe, from client: ClientID, now: Date,
        deliver: @escaping @Sendable (ServerEnvelope) -> Void
    ) -> SubscriberID {
        let id = SubscriberID()
        let hosted = conversations[request.conversationID]
        let subscriber = Subscriber(
            id: id, clientID: client, conversationID: request.conversationID,
            cursor: request.cursor, deliver: deliver)
        subscribers[id] = subscriber
        guard let hosted else { return id }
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

    /// Detaches a subscriber. Explicit, unlike the client's own view-state
    /// stream (H2): the server owns a subscription's lifetime, so ending one is
    /// a decision rather than a deinit.
    public func unsubscribe(_ id: SubscriberID) {
        subscribers.removeValue(forKey: id)
    }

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

    // `renewLease`, `releaseLease` and `expireLeases` (the server's coarse tick,
    // §D.3) were removed 2026-09-17 (owner review of PR #130, natter#TBD) as
    // unreachable: `grep -rn "renewLease\|releaseLease\|expireLeases"
    // Sources Tests` found zero callers. Today's single in-process client claims
    // once, at start, with a TTL longer than any session
    // (`Options.audioLeaseTTL`'s doc), so nothing ever renews, releases or lets
    // one expire. They return with the second device, alongside `LeaseTable`'s
    // own `renew`/`release`/`expire`.

    public func holdsAudio(_ client: ClientID) -> Bool { leases.holds(client, .audio) }

    // MARK: - routing client messages (§B.3)

    /// One client envelope, and the only place the spoken-answer rule is
    /// enforced.
    ///
    /// No longer idempotent by `MessageID`: the idempotency cache (`MessageID` →
    /// cached `Ack`) was removed 2026-09-17 (owner review of PR #130, natter#TBD)
    /// as unreachable — nothing in this package ever re-sends an envelope, so a
    /// repeat was never observed outside the cache's own tests. `MessageID`
    /// stays on `ClientEnvelope` as identity, for when a reconnecting client
    /// needs it again.
    ///
    /// `speech` is the transitional parameter ADR 0009 already carries on
    /// `ConversationEvent`: the reducer needs the client's TTS epoch and whether
    /// audio is playing, and §1.3 keeps both off the wire. It goes when the client
    /// owns its own epoch comparison (6.3).
    public func receive(
        _ envelope: ClientEnvelope, speech: SpeechFacts, now: Date
    ) -> Reception {
        let reception = execute(envelope, speech: speech, now: now)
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
                    speech: speech, origin: utterance.source.origin), now: now))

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
        }
    }

    // The `.subscribe`/`.unsubscribe`/`.leaseClaim`/`.leaseRenew`/`.leaseRelease`
    // `ClientMessage` cases, and the rejection branch above that handled them,
    // were removed 2026-09-17 (owner review of PR #130, natter#TBD): production
    // never constructed any of them — session-level operations go through
    // `subscribe(...)`/`claim(...)` directly, never through `receive`/`execute`,
    // so the branch was dead on every path that could reach it. They return with
    // the second device, alongside a real reason for a client to send them over
    // the wire.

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
            effects: reduce(.decision(DecisionInput(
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
    ///
    /// Every launch resumes the conversation's agent session: the id the harness
    /// last reported (`claudeSessionID`, set by its `ready` event) if there is one,
    /// otherwise the id this server was seeded with. The id is read HERE, at launch,
    /// rather than fixed when the factory was built, because the host relaunches on
    /// the same server — Stop then Start, or Start after the agent died — and a
    /// conversation begun this run only learns its id from its first launch. Fixing
    /// it at construction handed every relaunch of such a conversation `nil`, i.e. a
    /// fresh session (natter#165).
    public func launchHarness() throws -> AsyncStream<HarnessEvent> {
        let hosted = conversations[primaryConversationID]!
        let harness = try harnessFactory(hosted.state.claudeSessionID ?? hosted.seedSessionID)
        conversations[primaryConversationID]!.harness = harness
        return harness.events
    }

    /// One user turn to the agent. `notes` are natter's own words ahead of the
    /// user's (natter#211), passed through to the harness and nowhere else: the
    /// transcript row, `exchangeAccepted` and the `SEND` line were all made from
    /// `utterance` alone by the reducer before this runs.
    public func harnessSend(_ utterance: String, notes: [String] = []) {
        conversations[primaryConversationID]?.harness?.send(utterance, notes: notes)
    }

    /// Answers the agent's parked ask with the queue's own response. It takes the
    /// `ApprovalResponse` rather than a bare `allow` (natter#140): only
    /// `ApprovalQueue` can make one, and each names the authority behind it
    /// (INV-S81), so no caller can hand the agent a `true` that nobody gave. This
    /// is the one production call to `AgentHarness.respond`
    /// (`scripts/check-architecture.py` rule 8).
    public func harnessRespond(_ response: ApprovalResponse) {
        conversations[primaryConversationID]?.harness?.respond(
            permission: response.requestID, allow: response.allow, message: response.message)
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

    /// The `ApprovalEffect.openTurn` the host applies: says `sent → streaming` if
    /// this exchange has not produced anything yet, so an approval notice never
    /// lands under a turn the wire still calls `sent`. Appends NO row since #103:
    /// assistant rows open on text only, and the reducer's delta case is their one
    /// producer (INV-TRANSCRIPT). Before #103 this appended an empty assistant row,
    /// which is the empty bubble above an auto-allow line that PR #112 removed.
    public func markReplyStarted(now: Date) {
        guard state.markReplyStarted(), let exchangeID = state.currentExchangeID else { return }
        broadcast(.turnState(TurnStateChange(exchangeID: exchangeID, state: .streaming, at: now)),
                  now: now)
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
    /// not by reasoning). Since #103 the append seals the open assistant row first
    /// (`ConversationState.appendNotice`), and the `notice` broadcast is that seal's
    /// wire form too. `now` is both the row's `createdAt` and the envelope's `at`
    /// (natter#245): the client's fold stamps the row it appends from the envelope,
    /// so one reading here is what keeps the two copies' times equal.
    public func postNotice(_ text: String, now: Date) {
        state.appendNotice(text, now: now)
        broadcast(.notice(Notice(exchangeID: state.currentExchangeID, kind: .info, text: text)),
                  now: now)
    }

    /// The agent-driven display channel's one entry point (ADR 0018,
    /// natter#202 phase B). Called only from `VoiceSession`'s own
    /// actor-isolated code, synchronously, after `NatterDisplay`'s socket
    /// server has already verified the request's token — this class never
    /// sees the socket, the token, or anything `NatterDisplay` owns, only
    /// the already-authorized `DisplayCommand` value (`NatterProtocol`,
    /// which this class already depends on). `NatterServer` gains no new
    /// edge for this: `PanelID`/`DisplayCommand`/`ServerMessage.display` all
    /// live in `NatterProtocol`.
    ///
    /// Assigns the command's panel and broadcasts it. `showDiff` always
    /// resolves to `PanelID.changes`, the one display surface this phase
    /// renders (ADR 0018 decision 4: "the Changes window becomes one
    /// renderer of these messages, not their owner") — a second panel
    /// (`show_file`) is a later issue's problem, and this `switch` is
    /// exhaustive so adding one is a compile error here until it is taught
    /// what panel it belongs to.
    ///
    /// Since natter#204 (2026-09-28) a presentation step reaches the display
    /// through here too, at that step's own playback start, as one `showDiff`
    /// carrying its `lines` — the same Changes panel, so `present` needed no
    /// second panel after all.
    ///
    /// natter#206 phase B (2026-10-03): a canvas `show` draws into `requested`,
    /// the panel the socket server resolved (the agent's own, already
    /// validated, or one it minted), or a fresh one when none is given.
    /// `requested` is ignored for `showDiff`, which is always the Workspace tab.
    ///
    /// natter#205 (2026-10-03): `showFile` draws into a canvas panel the same
    /// way; a presentation's panel `step` goes to the panel it names.
    public func showDisplay(_ command: DisplayCommand, on requested: PanelID? = nil, now: Date) -> PanelID {
        let panel: PanelID
        switch command {
        case .showDiff:
            panel = .changes
        case .show, .showElided, .showFile:
            panel = requested ?? .mintCanvas()
        case .step(let stepPanel, _):
            panel = stepPanel
        }
        broadcast(.display(panel, command), now: now)
        return panel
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
    /// A live exchange (`currentExchangeID != nil`) is the honest condition: since
    /// #103 the open assistant row is nil between blocks and during a tool call, so
    /// it no longer implies anything about the exchange. The seal is a no-op when
    /// nothing is open, and the client's seal on `.done` is too. So
    /// `.done(.interrupted)` is the honest rendering: the user ended the session
    /// mid-turn.
    public func closeTurnAtStop(now: Date) {
        let exchangeID = state.currentExchangeID
        state.markAssistantTurnComplete()
        state.inTurn = false
        state.currentExchangeID = nil
        state.replyTurnIDs.removeAll()
        guard let exchangeID else { return }
        broadcast(.turnState(TurnStateChange(
            exchangeID: exchangeID, state: .done(.interrupted), at: now)), now: now)
    }

    public func resetApprovals() { state.approvals.reset() }

    public func clearInterruptAcks() { state.pendingInterruptAcks = 0 }
}

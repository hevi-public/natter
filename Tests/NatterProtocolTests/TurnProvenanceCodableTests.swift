import Foundation
import NatterProtocol
import Testing

/// What a turn carries beyond its words (natter#243, natter#245): `origin` for a
/// user turn, `createdAt` for every turn. Both are optional and absent from the
/// encoding when nil, so everything saved or sent before they existed still
/// decodes (to nil) and everything without them still encodes byte for byte as
/// it did — the working rule for a wire change here, since
/// `NatterProtocolModule.version` has no reader and there is nothing to negotiate.
///
/// The JSON is inline, next to the type it pins, like `ConversationMessagesCodableTests`.
struct TurnOriginCodableTests {
    @Test("the raw values are what is written to disk and sent", arguments: [
        (TurnOrigin.typed, "typed"), (.spoken, "spoken"),
    ])
    func rawValuesPinned(origin: TurnOrigin, expected: String) {
        #expect(origin.rawValue == expected)
    }

    @Test("every origin round-trips through JSON", arguments: TurnOrigin.allCases)
    func roundTrips(origin: TurnOrigin) throws {
        let data = try JSONEncoder().encode([origin])
        #expect(try JSONDecoder().decode([TurnOrigin].self, from: data) == [origin])
    }

    @Test("an utterance's source decides the origin of the turn it makes", arguments: [
        (Utterance.Source.typed, TurnOrigin.typed),
        (.voice(segments: []), .spoken),
        (.voice(segments: ["open the", "file"]), .spoken),
    ])
    func sourceMapsToOrigin(source: Utterance.Source, expected: TurnOrigin) {
        #expect(source.origin == expected)
    }
}

struct ChatTurnProvenanceCodableTests {
    static let id = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"
    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    /// A user turn exactly as `conversations.json` held it before either field
    /// existed: four keys, nothing else.
    static let beforeProvenance =
        #"{"id":"\#(id)","isComplete":true,"role":"user","text":"what time is it"}"#

    static func encoder(_ dates: JSONEncoder.DateEncodingStrategy = .secondsSince1970) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = dates
        return encoder
    }

    static func decoder(_ dates: JSONDecoder.DateDecodingStrategy = .secondsSince1970) -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = dates
        return decoder
    }

    @Test("a turn saved before origin and createdAt existed decodes with both nil")
    func oldRecordDecodesToNil() throws {
        let turn = try Self.decoder().decode(ChatTurn.self, from: Data(Self.beforeProvenance.utf8))
        #expect(turn.id == UUID(uuidString: Self.id))
        #expect(turn.role == .user)
        #expect(turn.text == "what time is it")
        #expect(turn.isComplete)
        #expect(turn.origin == nil)
        #expect(turn.createdAt == nil)
    }

    @Test("a turn without them encodes to exactly the old four keys")
    func absentWhenNil() throws {
        let turn = ChatTurn(
            id: UUID(uuidString: Self.id)!, role: .user, text: "what time is it", isComplete: true)
        #expect(String(decoding: try Self.encoder().encode(turn), as: UTF8.self)
            == Self.beforeProvenance)
    }

    @Test("a turn with both writes them under origin and createdAt")
    func pinnedForm() throws {
        let turn = ChatTurn(
            id: UUID(uuidString: Self.id)!, role: .user, text: "what time is it", isComplete: true,
            origin: .spoken, createdAt: Self.t0)
        let json = String(decoding: try Self.encoder().encode(turn), as: UTF8.self)
        #expect(json == #"{"createdAt":1000000,"id":"\#(Self.id)","isComplete":true,"origin":"spoken","role":"user","text":"what time is it"}"#)
        #expect(try Self.decoder().decode(ChatTurn.self, from: Data(json.utf8)) == turn)
    }

    @Test("every role round-trips with its provenance", arguments: [
        (ChatTurn.Role.user, TurnOrigin?.some(.typed)),
        (.user, .some(.spoken)),
        (.user, nil),
        (.assistant, nil),
        (.notice, nil),
    ])
    func roundTrips(role: ChatTurn.Role, origin: TurnOrigin?) throws {
        let turn = ChatTurn(
            id: UUID(), role: role, text: "hello there", isComplete: role != .assistant,
            origin: origin, createdAt: Self.t0)
        let decoded = try Self.decoder().decode(
            ChatTurn.self, from: try Self.encoder().encode(turn))
        #expect(decoded == turn)
    }

    /// The failure this guards is not a lost label. `ChatStore.load()` answers a
    /// file that does not decode with an empty list, and the next save writes that
    /// list over the file — so one origin from a newer build must cost the origin,
    /// never the conversations (`ConversationConfig.init(from:)` is the same rule
    /// for `capability`).
    @Test("an origin this build does not know decodes as nil and costs nothing else")
    func unknownOriginIsNil() throws {
        let json = #"{"createdAt":1000000,"id":"\#(Self.id)","isComplete":true,"origin":"carrier-pigeon","role":"user","text":"hi"}"#
        let turn = try Self.decoder().decode(ChatTurn.self, from: Data(json.utf8))
        #expect(turn.origin == nil)
        #expect(turn.createdAt == Self.t0)
        #expect(turn.text == "hi")
    }

    @Test("an origin of the wrong type is a corrupt record, not a newer one")
    func wrongTypeStillThrows() {
        let json = #"{"id":"\#(Self.id)","isComplete":true,"origin":7,"role":"user","text":"hi"}"#
        #expect(throws: DecodingError.self) {
            try Self.decoder().decode(ChatTurn.self, from: Data(json.utf8))
        }
    }
}

struct TranscriptEntryProvenanceCodableTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func encode(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    @Test("an entry from a server that records neither decodes with both nil, and encodes as it did")
    func oldEntry() throws {
        let json = #"{"isComplete":true,"role":"user","text":"what time is it"}"#
        let entry = try decoder().decode(TranscriptEntry.self, from: Data(json.utf8))
        #expect(entry == TranscriptEntry(role: .user, text: "what time is it", isComplete: true))
        #expect(entry.origin == nil && entry.createdAt == nil)
        #expect(try encode(entry) == json)
    }

    @Test("an entry with both writes them under origin and createdAt")
    func pinnedForm() throws {
        let entry = TranscriptEntry(
            role: .user, text: "what time is it", isComplete: true,
            origin: .typed, createdAt: Self.t0)
        let json = #"{"createdAt":1000000,"isComplete":true,"origin":"typed","role":"user","text":"what time is it"}"#
        #expect(try encode(entry) == json)
        #expect(try decoder().decode(TranscriptEntry.self, from: Data(json.utf8)) == entry)
    }

    @Test("an origin this build does not know decodes as nil")
    func unknownOriginIsNil() throws {
        let json = #"{"isComplete":true,"origin":"carrier-pigeon","role":"user","text":"hi"}"#
        let entry = try decoder().decode(TranscriptEntry.self, from: Data(json.utf8))
        #expect(entry.origin == nil)
        #expect(entry.text == "hi")
    }

    @Test("a snapshot carries each row's provenance across the wire")
    func snapshotRoundTrips() throws {
        let snapshot = ConversationSnapshot(
            conversationID: ConversationID(), seq: Seq(rawValue: 3),
            transcript: [
                TranscriptEntry(
                    role: .user, text: "hi", isComplete: true, origin: .spoken, createdAt: Self.t0),
                TranscriptEntry(
                    role: .assistant, text: "hello", isComplete: true,
                    createdAt: Self.t0.addingTimeInterval(2)),
            ],
            pendingApprovals: [],
            stateCore: StateCore(phase: .idle, queueDepth: 0, pendingApprovals: 0, harness: nil),
            at: Self.t0)
        #expect(try decoder().decode(
            ConversationSnapshot.self, from: Data(try encode(snapshot).utf8)) == snapshot)
    }

    @Test("the entry the app builds from a server turn keeps both fields")
    func entryFromTurn() {
        let turn = ChatTurn(
            id: UUID(), role: .user, text: "hi", isComplete: true,
            origin: .typed, createdAt: Self.t0)
        let entry = TranscriptEntry(turn)
        #expect(entry.origin == .typed)
        #expect(entry.createdAt == Self.t0)
    }
}

struct ExchangeAcceptedOriginCodableTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let exchangeID = ExchangeID(
        rawValue: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!)

    private func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    private func encode(_ message: ServerMessage) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        return String(decoding: try encoder.encode(message), as: UTF8.self)
    }

    @Test("the origin an exchange was accepted with is written under origin", arguments: [
        (TurnOrigin.typed, "typed"), (.spoken, "spoken"),
    ])
    func pinnedForm(origin: TurnOrigin, written: String) throws {
        let message = ServerMessage.exchangeAccepted(ExchangeAccepted(
            exchangeID: Self.exchangeID, input: "what time is it", queuePosition: 0,
            acceptedAt: Self.t0, origin: origin))
        let json = #"{"exchangeAccepted":{"_0":{"acceptedAt":1000000,"exchangeID":{"rawValue":"22222222-2222-4222-8222-222222222222"},"input":"what time is it","origin":"\#(written)","queuePosition":0}}}"#
        #expect(try encode(message) == json)
        #expect(try decoder().decode(ServerMessage.self, from: Data(json.utf8)) == message)
    }

    /// The fixture in `ConversationMessagesCodableTests` pins this message without
    /// an origin byte for byte; this is the other direction — what an older
    /// server's message decodes to.
    @Test("a message from a server that does not say decodes with no origin")
    func oldMessage() throws {
        let json = #"{"exchangeAccepted":{"_0":{"acceptedAt":1000000,"exchangeID":{"rawValue":"22222222-2222-4222-8222-222222222222"},"input":"what time is it","queuePosition":0}}}"#
        guard case .exchangeAccepted(let accepted) = try decoder().decode(
            ServerMessage.self, from: Data(json.utf8)) else {
            Issue.record("not an exchangeAccepted")
            return
        }
        #expect(accepted.origin == nil)
        #expect(try encode(.exchangeAccepted(accepted)) == json)
    }

    @Test("an origin this build does not know decodes as nil, so the message still arrives")
    func unknownOriginIsNil() throws {
        let json = #"{"exchangeAccepted":{"_0":{"acceptedAt":1000000,"exchangeID":{"rawValue":"22222222-2222-4222-8222-222222222222"},"input":"hi","origin":"carrier-pigeon","queuePosition":0}}}"#
        guard case .exchangeAccepted(let accepted) = try decoder().decode(
            ServerMessage.self, from: Data(json.utf8)) else {
            Issue.record("not an exchangeAccepted")
            return
        }
        #expect(accepted.origin == nil)
        #expect(accepted.input == "hi")
    }
}

/// `createdAt` is kept to the whole second, and the reason is measurable, so the
/// tests measure it. A `Date` from the real clock is not returned exactly by the
/// wire's `secondsSince1970` (about half of them come back 1.2e-7 s away) and the
/// store's `.iso8601` drops the fraction altogether; a whole second survives both.
/// Everything that compares a row with another copy of itself — the fold against
/// the server's transcript, a restored conversation against the snapshot that
/// replays it — would otherwise differ for no reason anyone could see.
struct TurnTimestampTests {
    /// Readings with fractions, none of them on a binary-friendly boundary: the
    /// shape of `Date()` and of a `ManualClock` advanced by a tenth.
    static let readings: [Date] = (0..<400).map { index in
        Date(timeIntervalSinceReferenceDate: 780_000_000.3 + Double(index) * 0.137_001)
    }

    @Test("a turn's createdAt is the injected reading cut to the whole second")
    func cutToTheSecond() {
        let whole = Date(timeIntervalSince1970: 1_000_000)
        for (reading, expected) in [
            (whole, whole),
            (whole.addingTimeInterval(0.75), whole),
            (whole.addingTimeInterval(0.999), whole),
            (whole.addingTimeInterval(1), whole.addingTimeInterval(1)),
        ] {
            let turn = ChatTurn(
                id: UUID(), role: .notice, text: "x", isComplete: true, createdAt: reading)
            #expect(turn.createdAt == expected)
            #expect(TranscriptEntry(role: .notice, text: "x", isComplete: true, createdAt: reading)
                .createdAt == expected)
        }
    }

    @Test("a turn made without a time has none")
    func noTimeIsNil() {
        #expect(ChatTurn(id: UUID(), role: .notice, text: "x", isComplete: true).createdAt == nil)
        #expect(TranscriptEntry(role: .notice, text: "x", isComplete: true).createdAt == nil)
    }

    @Test("a stamped time comes back equal from the wire's codec and from the store's")
    func survivesBothCodecs() throws {
        var wireMisses = 0
        for reading in Self.readings {
            let turn = ChatTurn(
                id: UUID(), role: .user, text: "x", isComplete: true, createdAt: reading)

            let wireEncoder = JSONEncoder()
            wireEncoder.dateEncodingStrategy = .secondsSince1970
            let wireDecoder = JSONDecoder()
            wireDecoder.dateDecodingStrategy = .secondsSince1970
            let overTheWire = try wireDecoder.decode(
                ChatTurn.self, from: try wireEncoder.encode(turn))
            if overTheWire != turn { wireMisses += 1 }

            let storeEncoder = JSONEncoder()
            storeEncoder.dateEncodingStrategy = .iso8601
            let storeDecoder = JSONDecoder()
            storeDecoder.dateDecodingStrategy = .iso8601
            #expect(try storeDecoder.decode(
                ChatTurn.self, from: try storeEncoder.encode(turn)) == turn,
                "stored: \(reading.timeIntervalSince1970)")
        }
        #expect(wireMisses == 0, "\(wireMisses) of \(Self.readings.count) readings changed on the wire")
    }

    /// The control: it shows the readings above are the kind that go wrong, so the
    /// test above is not passing because they were never unstable.
    @Test("the raw readings are NOT stable on the wire, which is why they are cut")
    func rawReadingsAreUnstable() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        struct Box: Codable { let at: Date }
        var changed = 0
        for reading in Self.readings {
            let back = try decoder.decode(Box.self, from: try encoder.encode(Box(at: reading)))
            if back.at != reading { changed += 1 }
        }
        #expect(changed > Self.readings.count / 4, "only \(changed) of \(Self.readings.count) changed")
    }
}

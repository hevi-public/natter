import Foundation
import NatterHostProtocol
import NatterProtocol
import NatterTestSupport
import Testing

/// One JSON file per host message and command case, in `Fixtures/host-protocol/`
/// (ADR 0015). The files are the contract with the other side of the pipe:
/// `gpui/natter-host-proto`'s cargo tests decode every one of them, so a Swift
/// change that alters a shape shows up here as a fixture diff, and the Rust
/// mirror is checked against the same bytes.
///
/// Written through `#filePath` like the replay goldens, and regenerated the same
/// way (`NATTER_UPDATE_GOLDENS=1 swift test`). A regenerated fixture is a
/// protocol change: say so in the PR, and bump `HostProtocolVersion` when an
/// existing frontend could no longer read it.
///
/// Exhaustiveness is enforced, not remembered: the `kind` switches have no
/// `default`, so a new case does not compile until it has a sample, and a test
/// asserts every kind (and every `ChatStatus`) has one.
struct HostProtocolFixtureTests {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/host-protocol", isDirectory: true)

    /// The same escape hatch as `Tests/NatterReplayTests/Goldens.swift`, read here
    /// rather than in NatterTestSupport for the reason given there.
    static var updating: Bool {
        let raw = ProcessInfo.processInfo.environment["NATTER_UPDATE_GOLDENS"]
        return raw != nil && raw != "0" && raw != ""
    }

    /// Sorted and indented: a file a person reads in a diff. Otherwise exactly
    /// `HostCodec`'s settings (`secondsSince1970`, slashes unescaped).
    static let fixtureEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    // MARK: samples

    /// Fractional, and exactly representable, so the Rust side has to keep it.
    static let t0 = Date(timeIntervalSince1970: 1_000_000.25)
    /// Letters in the UUIDs on purpose: Foundation writes them uppercase, and a
    /// mirror that lowercases them would not round-trip.
    static let userTurn = ChatTurn(
        id: UUID(uuidString: "0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D")!,
        role: .user, text: "what's in /tmp?", isComplete: true)
    static let noticeTurn = ChatTurn(
        id: UUID(uuidString: "BBBBBBBB-1111-4222-8333-444444444444")!,
        role: .notice, text: "[Bash…]", isComplete: true)
    static let assistantTurn = ChatTurn(
        id: UUID(uuidString: "CCCCCCCC-5555-4666-8777-888888888888")!,
        role: .assistant, text: "Three files.", isComplete: false)
    static let card = ApprovalCard(requestID: "req-1", title: "Bash", summary: "ls -la /tmp")
    static let conversationA = UUID(uuidString: "D1D1D1D1-2222-4333-8444-555555555555")!
    static let conversationB = UUID(uuidString: "E2E2E2E2-6666-4777-8888-999999999999")!

    static func frame(
        _ status: ChatStatus,
        seq: UInt64,
        transcript: TranscriptPatch? = nil,
        partialText: String = "",
        approvals: [ApprovalCard] = [],
        activeModel: String? = nil,
        claudeSessionID: String? = nil,
        conversationID: UUID? = nil
    ) -> HostMessage {
        .view(ViewFrame(
            engineGen: 1, seq: seq, emittedAt: t0, status: status,
            partialText: partialText, micOpen: true, micMode: .pushToTalk, bargeIn: .full,
            activeModel: activeModel, claudeSessionID: claudeSessionID,
            approvals: approvals, transcript: transcript, conversationID: conversationID))
    }

    static let messages: [(name: String, value: HostMessage)] = [
        ("hello", .hello(HostHello(hostPID: 4242))),
        ("view-listening", frame(
            .listening, seq: 7,
            transcript: TranscriptPatch(from: 0, rows: [userTurn, noticeTurn, assistantTurn]),
            partialText: "and also the logs",
            approvals: [card],
            activeModel: "claude-sonnet-5",
            claudeSessionID: "5f2c1e7a-session",
            conversationID: conversationA)),
        ("view-thinking-unchanged", frame(.thinking, seq: 8)),
        ("view-tail-patch", frame(
            .speaking, seq: 9, transcript: TranscriptPatch(from: 2, rows: [assistantTurn]))),
        ("view-truncated", frame(.idle, seq: 10, transcript: TranscriptPatch(from: 1, rows: []))),
        ("view-starting", frame(.starting, seq: 1)),
        ("view-installing", frame(
            .installing(InstallProgress(stage: .step, message: "Installing mlx-audio")), seq: 2)),
        ("view-failed", frame(
            .failed(EngineFailure(kind: .harnessDied, message: "claude exited with status 1")), seq: 11)),
        ("sidebar", .sidebar(Sidebar(
            conversations: [
                ConversationSummary(id: conversationA, title: "What's in /tmp?", updatedAt: t0, titling: false),
                ConversationSummary(id: conversationB, title: "New Chat", updatedAt: t0 - 60, titling: true),
            ],
            selectedID: conversationA))),
        ("sidebar-nothing-selected", .sidebar(Sidebar(conversations: [], selectedID: nil))),
    ] + HostExit.Reason.allCases.map { ("exited-\($0.rawValue)", .exited(HostExit(reason: $0))) }

    static let commands: [(name: String, value: HostCommand)] = [
        ("start", .start),
        ("stop", .stop),
        ("send-text", .sendText(text: "what's in /tmp?")),
        ("send-now", .sendNow),
        ("mic-press", .micPress),
        ("mic-release", .micRelease),
        ("mic-toggle", .micToggle),
        ("interrupt", .interrupt),
        ("set-barge-in", .setBargeIn(mode: .speechOnly)),
        ("decide", .decide(requestID: "req-1", decision: .allowAlways)),
        ("resync", .resync),
        ("new-conversation", .newConversation),
        ("select", .select(id: conversationB)),
        ("shutdown", .shutdown),
    ]

    // MARK: exhaustiveness

    enum MessageKind: CaseIterable { case hello, view, sidebar, exited }
    static func kind(_ message: HostMessage) -> MessageKind {
        switch message {
        case .hello: return .hello
        case .view: return .view
        case .sidebar: return .sidebar
        case .exited: return .exited
        }
    }

    enum CommandKind: CaseIterable {
        case start, stop, sendText, sendNow, micPress, micRelease, micToggle
        case interrupt, setBargeIn, decide, resync, newConversation, select, shutdown
    }
    static func kind(_ command: HostCommand) -> CommandKind {
        switch command {
        case .start: return .start
        case .stop: return .stop
        case .sendText: return .sendText
        case .sendNow: return .sendNow
        case .micPress: return .micPress
        case .micRelease: return .micRelease
        case .micToggle: return .micToggle
        case .interrupt: return .interrupt
        case .setBargeIn: return .setBargeIn
        case .decide: return .decide
        case .resync: return .resync
        case .newConversation: return .newConversation
        case .select: return .select
        case .shutdown: return .shutdown
        }
    }

    enum StatusKind: CaseIterable { case idle, starting, installing, listening, thinking, speaking, failed }
    static func kind(_ status: ChatStatus) -> StatusKind {
        switch status {
        case .idle: return .idle
        case .starting: return .starting
        case .installing: return .installing
        case .listening: return .listening
        case .thinking: return .thinking
        case .speaking: return .speaking
        case .failed: return .failed
        }
    }

    static func fileName(message name: String) -> String { "message-\(name).json" }
    static func fileName(command name: String) -> String { "command-\(name).json" }

    static func fixtureText<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try fixtureEncoder.encode(value), as: UTF8.self) + "\n"
    }

    // MARK: tests

    @Test("every host message and command case has a fixture")
    func everyCaseHasAFixture() {
        #expect(Set(Self.messages.map { Self.kind($0.value) }) == Set(MessageKind.allCases))
        #expect(Set(Self.commands.map { Self.kind($0.value) }) == Set(CommandKind.allCases))
    }

    @Test("every chat status a frame can carry appears in some view fixture")
    func everyStatusHasAFixture() {
        let statuses: [ChatStatus] = Self.messages.compactMap {
            if case .view(let frame) = $0.value { return frame.status }
            return nil
        }
        #expect(Set(statuses.map(Self.kind)) == Set(StatusKind.allCases))
    }

    @Test("each fixture file is exactly what the Swift value encodes to")
    func fixturesMatchTheirValues() throws {
        for (name, value) in Self.messages {
            let url = Self.directory.appendingPathComponent(Self.fileName(message: name))
            let result = try GoldenFile.check(try Self.fixtureText(value), at: url, update: Self.updating)
            #expect(result.ok, Comment(rawValue: result.message))
        }
        for (name, value) in Self.commands {
            let url = Self.directory.appendingPathComponent(Self.fileName(command: name))
            let result = try GoldenFile.check(try Self.fixtureText(value), at: url, update: Self.updating)
            #expect(result.ok, Comment(rawValue: result.message))
        }
    }

    @Test("each fixture decodes through the host codec back to its Swift value")
    func fixturesDecodeThroughTheCodec() throws {
        for (name, value) in Self.messages {
            let data = try Data(contentsOf: Self.directory.appendingPathComponent(Self.fileName(message: name)))
            #expect(try HostCodec.json.decodeMessage(data) == value, "message-\(name)")
        }
        for (name, value) in Self.commands {
            let data = try Data(contentsOf: Self.directory.appendingPathComponent(Self.fileName(command: name)))
            #expect(try HostCodec.json.decodeCommand(data) == value, "command-\(name)")
        }
    }

    @Test("the codec's one-line form carries the same JSON as the fixture")
    func codecLinesMatchTheFixtures() throws {
        func same(_ line: Data, _ fixture: URL) throws -> Bool {
            let lhs = try JSONSerialization.jsonObject(with: line) as? NSDictionary
            let rhs = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? NSDictionary
            return lhs != nil && lhs == rhs
        }
        for (name, value) in Self.messages {
            let line = try HostCodec.json.line(value)
            #expect(line.last == 0x0A && !line.dropLast().contains(0x0A), "message-\(name) is one line")
            #expect(try same(line, Self.directory.appendingPathComponent(Self.fileName(message: name))),
                    "message-\(name)")
        }
        for (name, value) in Self.commands {
            let line = try HostCodec.json.line(value)
            #expect(line.last == 0x0A && !line.dropLast().contains(0x0A), "command-\(name) is one line")
            #expect(try same(line, Self.directory.appendingPathComponent(Self.fileName(command: name))),
                    "command-\(name)")
        }
    }

    @Test("no fixture file is left over from a case that no longer exists")
    func noStrayFixtures() throws {
        let expected = Set(Self.messages.map { Self.fileName(message: $0.name) }
            + Self.commands.map { Self.fileName(command: $0.name) })
        let present = Set(try FileManager.default.contentsOfDirectory(atPath: Self.directory.path))
        #expect(present.subtracting(expected).isEmpty, "stray: \(present.subtracting(expected).sorted())")
    }
}

import Foundation
import NatterProtocol
import Testing

/// Codable round trips for the wire-level chat types moved from
/// SpeechChatCore/ChatEngine.swift in PR 2.1: `MicMode`, `BargeInMode`,
/// `CapabilityLevel`, `ChatStatus`, `ChatTurn`. `ChatStore` (NatterApp)
/// persists `ChatTurn` inside `Conversation`, so its round trip doubles as a
/// drift guard against silently breaking that store.
struct MicModeCodableTests {
    @Test("every case round-trips through JSON", arguments: MicMode.allCases)
    func roundTrips(mode: MicMode) throws {
        let data = try JSONEncoder().encode(mode)
        #expect(try JSONDecoder().decode(MicMode.self, from: data) == mode)
    }

    @Test("raw values are unchanged", arguments: [
        (MicMode.open, "open"), (.pushToTalk, "ptt"), (.toggle, "toggle"),
    ])
    func rawValuesPinned(mode: MicMode, expected: String) {
        #expect(mode.rawValue == expected)
    }
}

struct BargeInModeCodableTests {
    @Test("every case round-trips through JSON", arguments: BargeInMode.allCases)
    func roundTrips(mode: BargeInMode) throws {
        let data = try JSONEncoder().encode(mode)
        #expect(try JSONDecoder().decode(BargeInMode.self, from: data) == mode)
    }

    @Test("raw values are unchanged", arguments: [
        (BargeInMode.full, "full"), (.speechOnly, "speech"), (.off, "off"),
    ])
    func rawValuesPinned(mode: BargeInMode, expected: String) {
        #expect(mode.rawValue == expected)
    }
}

struct CapabilityLevelCodableTests {
    @Test("every case round-trips through JSON", arguments: CapabilityLevel.allCases)
    func roundTrips(level: CapabilityLevel) throws {
        let data = try JSONEncoder().encode(level)
        #expect(try JSONDecoder().decode(CapabilityLevel.self, from: data) == level)
    }

    @Test("raw values are unchanged", arguments: [
        (CapabilityLevel.readOnly, "read-only"), (.editWorkspace, "edit"), (.fullAgent, "full"),
    ])
    func rawValuesPinned(level: CapabilityLevel, expected: String) {
        #expect(level.rawValue == expected)
    }

    /// natter#166: the level was renamed "Ask for everything" in `displayName`
    /// (the UI-facing name), but the wire/persisted spelling must not move —
    /// saved conversations hold `"capability":"read-only"` and scripts pass
    /// `--capability read-only`.
    @Test("the literal wire string \"read-only\" still decodes to this level")
    func readOnlyLiteralStillDecodes() throws {
        let level = try JSONDecoder().decode(CapabilityLevel.self, from: Data(#""read-only""#.utf8))
        #expect(level == .readOnly)
        #expect(level.displayName == "Ask for everything")
    }
}

/// `InstallProgress` and `EngineFailure` (PR 7.5): the typed payloads that
/// replaced `ChatStatus.installing(String)` / `.failed(String)`.
struct InstallProgressCodableTests {
    @Test("every stage round-trips through JSON", arguments: InstallProgress.Stage.allCases)
    func roundTrips(stage: InstallProgress.Stage) throws {
        let progress = InstallProgress(stage: stage, message: "setting up local voices…")
        let data = try JSONEncoder().encode(progress)
        #expect(try JSONDecoder().decode(InstallProgress.self, from: data) == progress)
    }
}

struct EngineFailureCodableTests {
    @Test("every kind round-trips through JSON", arguments: EngineFailure.Kind.allCases)
    func roundTrips(kind: EngineFailure.Kind) throws {
        let failure = EngineFailure(kind: kind, message: "something went wrong")
        let data = try JSONEncoder().encode(failure)
        #expect(try JSONDecoder().decode(EngineFailure.self, from: data) == failure)
    }

    @Test("raw values are unchanged", arguments: [
        (EngineFailure.Kind.audio, "audio"), (.stt, "stt"), (.harnessDied, "harness_died"),
        (.tts, "tts"), (.venv, "venv"), (.workspaceUnreadable, "workspace_unreadable"), (.other, "other"),
    ])
    func rawValuesPinned(kind: EngineFailure.Kind, expected: String) {
        #expect(kind.rawValue == expected)
    }
}

struct ChatStatusCodableTests {
    static let allCases: [ChatStatus] = [
        .idle, .starting,
        .installing(InstallProgress(stage: .step, message: "42%")),
        .listening, .thinking, .speaking,
        .failed(EngineFailure(kind: .other, message: "boom")),
    ]

    @Test("every case round-trips through JSON", arguments: allCases)
    func roundTrips(status: ChatStatus) throws {
        let data = try JSONEncoder().encode(status)
        #expect(try JSONDecoder().decode(ChatStatus.self, from: data) == status)
    }
}

struct ChatTurnCodableTests {
    @Test("every role round-trips through JSON, fields intact")
    func roundTrips() throws {
        for role: ChatTurn.Role in [.user, .assistant, .notice] {
            let turn = ChatTurn(id: UUID(), role: role, text: "hello there", isComplete: role != .assistant)
            let data = try JSONEncoder().encode(turn)
            let decoded = try JSONDecoder().decode(ChatTurn.self, from: data)
            #expect(decoded == turn)
        }
    }

    @Test("a Conversation's turns array round-trips unchanged")
    func conversationShapedArrayRoundTrips() throws {
        // Mirrors what NatterApp's `Conversation.turns` actually persists:
        // a plain array, not a keyed container.
        let turns = [
            ChatTurn(id: UUID(), role: .user, text: "hi", isComplete: true),
            ChatTurn(id: UUID(), role: .assistant, text: "hello", isComplete: false),
            ChatTurn(id: UUID(), role: .notice, text: "the conversation ended", isComplete: true),
        ]
        let data = try JSONEncoder().encode(turns)
        let decoded = try JSONDecoder().decode([ChatTurn].self, from: data)
        #expect(decoded == turns)
    }
}

import Foundation
import NatterPersistence
import NatterProtocol
import Testing

/// natter#243 and natter#245 against the file the owner already has.
///
/// A turn now carries `origin` (a user turn) and `createdAt` (every turn), and the
/// rule for putting them in `conversations.json` is the one this store has always
/// had: an old file loads with the new fields nil, and nothing that has no value
/// for them writes a key. `LegacyConversationsFileTests` already shows the pre-7.4b
/// file decoding and re-encoding byte for byte — through these same turns, which
/// have neither field — and still passes unchanged; the tests here add the other
/// directions: the new fields persisted, mixed with old rows in one conversation,
/// and a value from a newer build that this one cannot read.
@MainActor
struct ConversationProvenanceCompatTests {
    /// A conversation as this build writes it: a spoken question, a reply, and a
    /// notice from before these fields existed — one conversation, old rows and new
    /// together, which is every conversation the owner has after the update.
    /// Bytes, as `ChatStore.saveNow`'s own encoder writes them (pretty-printed,
    /// sorted keys, `.iso8601` dates).
    static let mixed = """
        [
          {
            "createdAt" : "2023-11-14T22:13:20Z",
            "id" : "00000000-0000-0000-0000-000000000001",
            "title" : "Fix the flaky test",
            "turns" : [
              {
                "id" : "00000000-0000-0000-0000-000000000002",
                "isComplete" : true,
                "role" : "notice",
                "text" : "saved before provenance existed"
              },
              {
                "createdAt" : "2023-11-14T22:13:30Z",
                "id" : "00000000-0000-0000-0000-000000000003",
                "isComplete" : true,
                "origin" : "spoken",
                "role" : "user",
                "text" : "why is this test flaky"
              },
              {
                "createdAt" : "2023-11-14T22:13:35Z",
                "id" : "00000000-0000-0000-0000-000000000004",
                "isComplete" : true,
                "role" : "assistant",
                "text" : "it depends on wall-clock timing"
              },
              {
                "createdAt" : "2023-11-14T22:14:10Z",
                "id" : "00000000-0000-0000-0000-000000000005",
                "isComplete" : true,
                "origin" : "typed",
                "role" : "user",
                "text" : "thanks"
              }
            ],
            "updatedAt" : "2023-11-14T22:15:00Z"
          }
        ]
        """

    private func decode(_ json: String) throws -> [Conversation] {
        try JSONFileStore<[Conversation]>.makeDecoder()
            .decode([Conversation].self, from: Data(json.utf8))
    }

    @Test("the file the owner has today loads with no origin and no time on any turn")
    func todaysFileLoadsWithBothNil() throws {
        let conversations = try decode(LegacyConversationsJSON.full)
        let turns = try #require(conversations.first).turns
        #expect(turns.count == 3)
        #expect(turns.map(\.origin) == [nil, nil, nil])
        #expect(turns.map(\.createdAt) == [nil, nil, nil])
        #expect(turns.map(\.text) == [
            "why is this test flaky", "it depends on wall-clock timing",
            "the conversation ended before a reply",
        ])
    }

    @Test("a conversation mixing old rows and new loads each as it was written")
    func mixedConversationLoads() throws {
        let turns = try #require(try decode(Self.mixed).first).turns
        #expect(turns.map(\.role) == [.notice, .user, .assistant, .user])
        #expect(turns.map(\.origin) == [nil, .spoken, nil, .typed])
        #expect(turns.map(\.createdAt) == [
            nil,
            Date(timeIntervalSince1970: 1_700_000_010),
            Date(timeIntervalSince1970: 1_700_000_015),
            Date(timeIntervalSince1970: 1_700_000_050),
        ])
    }

    @Test("and writes back exactly the bytes it read, so loading rewrites nothing")
    func mixedConversationReencodesIdentically() throws {
        let reencoded = try JSONFileStore<[Conversation]>.makeEncoder().encode(decode(Self.mixed))
        #expect(String(decoding: reencoded, as: UTF8.self) == Self.mixed)
    }

    @Test("a turn made now survives a save and a load with its second, whatever the clock read")
    func fractionalReadingSurvivesTheStore() throws {
        let reading = Date(timeIntervalSince1970: 1_700_000_000.8)
        // The conversation's own dates are whole seconds too: `Conversation.init`
        // defaults them to `Date()`, which the store's `.iso8601` would cut and
        // this test is about the turn.
        let conversation = Conversation(
            id: UUID(), title: "t",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            turns: [ChatTurn(
                id: UUID(), role: .user, text: "hi", isComplete: true,
                origin: .spoken, createdAt: reading)])
        let data = try JSONFileStore<[Conversation]>.makeEncoder().encode([conversation])
        let back = try JSONFileStore<[Conversation]>.makeDecoder()
            .decode([Conversation].self, from: data)
        #expect(back == [conversation], "the turn held the whole second all along, so nothing is lost")
        #expect(back.first?.turns.first?.createdAt == Date(timeIntervalSince1970: 1_700_000_000))
    }

    /// A newer build that adds a third origin and a user who goes back to this one:
    /// the file must still load. `ChatStore.load()` answers one that does not with
    /// an empty list, and the next save writes that list over the file.
    @Test("an origin from a newer build costs that label, not the conversation list")
    func unknownOriginDoesNotLoseTheFile() throws {
        let newer = Self.mixed.replacingOccurrences(
            of: "\"origin\" : \"spoken\"", with: "\"origin\" : \"dictated\"")
        #expect(newer != Self.mixed, "the substitution found its target")
        let conversations = try decode(newer)
        #expect(conversations.count == 1)
        let turns = try #require(conversations.first).turns
        #expect(turns.count == 4)
        #expect(turns.map(\.origin) == [nil, nil, nil, .typed])
        #expect(turns[1].text == "why is this test flaky")
        #expect(turns[1].createdAt == Date(timeIntervalSince1970: 1_700_000_010))
    }

    @Test("through ChatStore: a file with new and old rows loads, and a save writes the same bytes")
    func throughChatStore() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ChatStoreProvenanceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("conversations.json")
        try Data(Self.mixed.utf8).write(to: url)
        let store = ChatStore(fileURL: url)
        let loaded = store.load()
        #expect(loaded.first?.turns.map(\.origin) == [nil, .spoken, nil, .typed])
        store.saveNow(loaded)
        #expect(try Data(contentsOf: url) == Data(Self.mixed.utf8))
    }
}

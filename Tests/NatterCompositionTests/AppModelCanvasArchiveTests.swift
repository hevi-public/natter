import Foundation
import NatterCanvas
import NatterClient
import NatterComposition
import NatterPersistence
import NatterProtocol
import Testing
@testable import NatterApp

/// `AppModel`'s half of archived panels outliving the app (natter#233, ADR
/// 0019 item 5, "As decided 2026-10-06"): a conversation's engine being bound
/// brings its archive back, deleting the conversation removes it, and a
/// `show_file` panel is brought back only under the rules of the day. A
/// "relaunch" is a second `AppModel` over the same temp folder, which loads
/// the same `conversations.json` and so the same conversation.
@MainActor
struct AppModelCanvasArchiveTests {
    private func frame(seq: UInt64, request: DisplayRequest?) -> ClientViewState {
        ClientViewState(
            status: .listening, transcript: [], transcriptRevision: 0, structureRevision: 0,
            partialText: "", micOpen: true, bargeIn: .full, claudeSessionID: nil,
            activeModel: nil, pendingApprovals: [], pendingSpeechText: nil,
            displayRequest: request, displayRequestRevision: seq,
            seq: seq, emittedAt: Date())
    }

    private func send(_ model: AppModel, _ request: DisplayRequest, seq: UInt64) async {
        model.viewModel?.apply(frame(seq: seq, request: request), via: .pump)
        await model.canvasPanels.settled()
    }

    private func showMarkdown(_ panel: String, _ markdown: String, title: String? = nil) -> DisplayRequest {
        DisplayRequest(panel: PanelID(rawValue: panel), command: .show(
            template: .markdown, data: .object(["markdown": .string(markdown)]), title: title))
    }

    /// Waits for the engine swap `select` queued to land: a new engine bound
    /// to `conversation`, which is when `bindEngine` attaches its archive.
    private func untilBound(_ model: AppModel, to conversation: UUID, replacing old: AnyObject?) async {
        let deadline = Date().addingTimeInterval(10)
        while model.engine == nil || model.engine === old || model.selectedConversationID != conversation,
              Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func relaunch(
        _ support: TempAppSupport, config: ChatConfig = ChatConfig(), recording made: StubCanvasHosts = StubCanvasHosts()
    ) -> AppModel {
        support.makeModel(
            config: config,
            canvasPanels: StubCanvasHost.store(recording: made, archiveStore: support.archiveStore)).0
    }

    @Test("an archived panel is still in the Archived section after the same conversation is opened again, and unarchives to the same content")
    func survivesARelaunch() async throws {
        let support = TempAppSupport()
        defer { try? FileManager.default.removeItem(at: support.base) }
        let first = relaunch(support)
        await send(first, showMarkdown("notes", "# Kept", title: "Meeting notes"), seq: 1)
        first.canvasPanels.archive(PanelID(rawValue: "notes"))
        first.flushStoreNow()
        first.stopAncillary()   // quit closes every panel in memory

        let made = StubCanvasHosts()
        let second = relaunch(support, recording: made)

        #expect(second.selectedConversationID == first.selectedConversationID, "the same conversation")
        #expect(second.canvasPanels.panels.isEmpty)
        #expect(second.canvasPanels.archived.map(\.title) == ["Meeting notes"])
        second.canvasPanels.unarchive(PanelID(rawValue: "notes"))
        await second.canvasPanels.settled()
        #expect(made.hosts.first?.rendered == [.object(["markdown": .string("# Kept")])])
        second.flushStoreNow()
    }

    @Test("switching to another conversation shows its archive, switching back brings the first one's again, and a relaunch keeps both")
    func switchingConversations() async throws {
        let support = TempAppSupport()
        defer { try? FileManager.default.removeItem(at: support.base) }
        let model = relaunch(support)
        let first = try #require(model.selectedConversationID)
        await send(model, showMarkdown("a", "in A"), seq: 1)
        model.canvasPanels.archive(PanelID(rawValue: "a"))

        let firstEngine = model.engine
        model.newConversation()
        let second = try #require(model.selectedConversationID)
        await untilBound(model, to: second, replacing: firstEngine)
        #expect(model.canvasPanels.archived.isEmpty, "A's panels are not B's")
        await send(model, showMarkdown("b", "in B"), seq: 2)
        model.canvasPanels.archive(PanelID(rawValue: "b"))

        let secondEngine = model.engine
        model.select(first)
        await untilBound(model, to: first, replacing: secondEngine)
        #expect(model.canvasPanels.archived.map(\.id.rawValue) == ["a"])
        model.flushStoreNow()

        #expect(support.archiveStore.load(
            for: second, scope: CanvasArchiveScope(workspaceDirectory: nil, privateFolders: [])).panels.map(\.id) == ["b"])
    }

    @Test("deleting a conversation deletes its archive, whether or not it is the selected one, and leaves the others'")
    func deletingAConversationDeletesItsArchive() async throws {
        let support = TempAppSupport()
        defer { try? FileManager.default.removeItem(at: support.base) }
        let model = relaunch(support)
        let first = try #require(model.selectedConversationID)
        await send(model, showMarkdown("a", "in A"), seq: 1)
        model.canvasPanels.archive(PanelID(rawValue: "a"))

        let firstEngine = model.engine
        model.newConversation()
        let second = try #require(model.selectedConversationID)
        await untilBound(model, to: second, replacing: firstEngine)
        await send(model, showMarkdown("b", "in B"), seq: 2)
        model.canvasPanels.archive(PanelID(rawValue: "b"))
        #expect(FileManager.default.fileExists(atPath: support.archiveStore.file(for: first).path))

        model.delete(first)   // not the selected one
        #expect(!FileManager.default.fileExists(atPath: support.archiveStore.file(for: first).path))
        #expect(FileManager.default.fileExists(atPath: support.archiveStore.file(for: second).path))

        let secondEngine = model.engine
        model.delete(second)   // the selected one, and the last: a new conversation takes over
        let replacement = try #require(model.conversations.first?.id)
        await untilBound(model, to: replacement, replacing: secondEngine)
        model.flushStoreNow()

        #expect(support.filesWritten().filter { $0.contains("display-archive") }.isEmpty,
                "no archive file is left, and none is written back for a deleted conversation")
        #expect(model.canvasPanels.archived.isEmpty)
    }

    @Test("deleting a conversation while an archived panel's data is still being fetched leaves no file behind when the data lands")
    func deleteWhileFetching() async throws {
        let support = TempAppSupport()
        defer { try? FileManager.default.removeItem(at: support.base) }
        let panels = StubCanvasHost.store(archiveStore: support.archiveStore)
        let conversation = UUID()
        panels.attach(conversation: conversation, scope: CanvasArchiveScope(workspaceDirectory: nil, privateFolders: []))
        let held = HeldData(.object(["markdown": .string("# Late")]))
        panels.show(PanelID(rawValue: "slow"), template: .markdown, title: "Slow") { await held.fetch() }
        await held.untilFetching()
        panels.archive(PanelID(rawValue: "slow"))

        panels.discardArchive(of: conversation)
        held.release()
        await panels.settled()

        #expect(!FileManager.default.fileExists(atPath: support.archiveStore.file(for: conversation).path))
    }
}

/// `show_file` through `AppModel`: natter's own read of a workspace file is
/// what is kept, and it is brought back only while the file is still
/// readable (INV-DISPLAY-read-never-wider-than-agent, ADR 0019 item 5,
/// 2026-10-06).
@MainActor
@Suite(.tags(.security))
struct AppModelCanvasArchiveFileReadTests {
    private func config(_ root: String, privateFolders: [String]) -> ChatConfig {
        var config = ChatConfig()
        config.workspaceDirectory = root + "/ws"
        config.privateFolders = privateFolders
        return config
    }

    @Test("a show_file panel archived under one set of private folders is not brought back under a stricter one, and its text is gone from disk")
    func stricterFoldersScrubTheCopy() async throws {
        let root = FileManager.default.temporaryDirectory.path + "/natter-archive-sf-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: root + "/ws/sub", withIntermediateDirectories: true)
        try Data("let kept = \"UNIQUE-FILE-TEXT\"\n".utf8).write(to: URL(fileURLWithPath: root + "/ws/sub/b.swift"))
        let support = TempAppSupport()
        defer {
            try? FileManager.default.removeItem(atPath: root)
            try? FileManager.default.removeItem(at: support.base)
        }

        // Day one: nothing private. The agent shows the file, the user archives it.
        let first = support.makeModel(
            config: config(root, privateFolders: []),
            canvasPanels: StubCanvasHost.store(archiveStore: support.archiveStore)).0
        let frame = ClientViewState(
            status: .listening, transcript: [], transcriptRevision: 0, structureRevision: 0,
            partialText: "", micOpen: true, bargeIn: .full, claudeSessionID: nil,
            activeModel: nil, pendingApprovals: [], pendingSpeechText: nil,
            displayRequest: DisplayRequest(
                panel: PanelID(rawValue: "src"), command: .showFile(path: "sub/b.swift")),
            displayRequestRevision: 1, seq: 1, emittedAt: Date())
        first.viewModel?.apply(frame, via: .pump)
        await first.canvasPanels.settled()
        first.canvasPanels.archive(PanelID(rawValue: "src"))
        first.flushStoreNow()
        first.stopAncillary()
        let archiveFiles = support.filesWritten().filter { $0.contains("display-archive") }
        #expect(archiveFiles.count == 1)
        let onDisk = try String(contentsOf: support.base.appendingPathComponent(try #require(archiveFiles.first)), encoding: .utf8)
        #expect(onDisk.contains("UNIQUE-FILE-TEXT"), "the premise: the file's text was written")

        // Day two, same rules: it is back.
        let made = StubCanvasHosts()
        let same = support.makeModel(
            config: config(root, privateFolders: []),
            canvasPanels: StubCanvasHost.store(recording: made, archiveStore: support.archiveStore)).0
        #expect(same.canvasPanels.archived.map(\.id.rawValue) == ["src"])
        same.canvasPanels.unarchive(PanelID(rawValue: "src"))
        await same.canvasPanels.settled()
        #expect("\(made.hosts.first?.rendered ?? [])".contains("UNIQUE-FILE-TEXT"))
        same.flushStoreNow()
        same.stopAncillary()

        // Day three: the user has made the folder private. Not shown, not on disk.
        let stricter = support.makeModel(
            config: config(root, privateFolders: [root + "/ws/sub"]),
            canvasPanels: StubCanvasHost.store(archiveStore: support.archiveStore)).0

        #expect(stricter.canvasPanels.archived.isEmpty)
        #expect(support.filesWritten().filter { $0.contains("display-archive") }.isEmpty)
        stricter.flushStoreNow()
    }
}

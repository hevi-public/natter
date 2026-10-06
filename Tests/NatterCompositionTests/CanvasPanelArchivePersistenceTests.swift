import Foundation
import NatterCanvas
import NatterClient
import NatterComposition
import NatterPersistence
import NatterProtocol
import Testing
@testable import NatterApp

// natter#233 (ADR 0019 item 5, "As decided 2026-10-06"): archived Display
// panels survive a relaunch of the conversation they came from, and only
// those. Every test here drives `CanvasPanels` over `StubCanvasHost`s and a
// real `CanvasArchiveStore` in a temp folder; "a relaunch" is a second
// `CanvasPanels` attached to the same conversation over the same folder, which
// is exactly what `AppModel.bindEngine` does at launch.

private func panel(_ id: String) -> PanelID { PanelID(rawValue: id) }

private let workspace = "/tmp/natter-archive-ws"

/// One conversation's worth of "app launches" over one temp folder.
@MainActor
private final class Launches {
    let support = TempAppSupport()
    let conversation = UUID()
    var scope = CanvasArchiveScope(
        workspaceDirectory: workspace, privateFolders: [workspace + "/secrets"], home: "/tmp/natter-archive-home")
    private(set) var hosts = StubCanvasHosts()

    deinit { try? FileManager.default.removeItem(at: support.base) }

    /// A fresh `CanvasPanels`, attached to `conversation` (or another one):
    /// the state of the app just after it bound that conversation's engine.
    func launch(
        conversation other: UUID? = nil, scope otherScope: CanvasArchiveScope? = nil,
        recording made: StubCanvasHosts? = nil
    ) -> CanvasPanels {
        let panels = StubCanvasHost.store(recording: made ?? hosts, archiveStore: support.archiveStore)
        panels.attach(conversation: other ?? conversation, scope: otherScope ?? scope)
        return panels
    }

    var file: URL { support.archiveStore.file(for: conversation) }
    var fileExists: Bool { FileManager.default.fileExists(atPath: file.path) }
    var fileText: String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
}

@MainActor
private func showMarkdown(_ panels: CanvasPanels, _ id: String, _ text: String, title: String? = nil) async {
    panels.show(panel(id), template: .markdown, data: .object(["markdown": .string(text)]), title: title)
    await panels.settled()
}

@MainActor
private func showCode(_ panels: CanvasPanels, _ id: String, path: String, text: String) async {
    panels.show(
        panel(id), template: .code, data: .object(["path": .string(path), "text": .string(text)]),
        title: (path as NSString).lastPathComponent)
    await panels.settled()
}

@MainActor
struct CanvasPanelArchivePersistenceTests {
    @Test("an archived panel is in the Archived list after a relaunch, and unarchiving renders the same data and re-applies its step")
    func survivesARelaunch() async throws {
        let launches = Launches()
        let first = launches.launch()
        await showMarkdown(first, "notes", "# Kept", title: "My notes")
        first.step(panel("notes"), focus: .object(["node": .string("a")]))
        await first.settled()
        first.archive(panel("notes"))

        let made = StubCanvasHosts()
        let second = launches.launch(recording: made)

        #expect(second.panels.isEmpty)
        #expect(second.archived == [CanvasPanelState(
            id: panel("notes"), template: .markdown, title: "My notes", phase: .loading,
            isElided: false, hasView: false, shownAt: StubCanvasHost.shownAt)])
        #expect(made.hosts.isEmpty, "an archived panel costs no web view")

        second.unarchive(panel("notes"))
        await second.settled()
        let live = try #require(second.panels.first)
        #expect(live.phase == .rendered)
        #expect(live.shownAt == StubCanvasHost.shownAt, "unarchiving is not a show")
        let host = try #require(made.hosts.first)
        #expect(host.rendered == [.object(["markdown": .string("# Kept")])])
        #expect(host.steps == [.object(["node": .string("a")])])
    }

    @Test("a live panel is not kept: only what the user put away outlives the app")
    func livePanelsAreNotKept() async {
        let launches = Launches()
        let first = launches.launch()
        await showMarkdown(first, "live", "x")
        await showMarkdown(first, "put-away", "y")
        first.archive(panel("put-away"))

        let second = launches.launch()

        #expect(second.panels.isEmpty)
        #expect(second.archived.map(\.id) == [panel("put-away")])
    }

    @Test("quitting closes the panels in memory and leaves the archive on disk")
    func quitLeavesTheArchive() async {
        let launches = Launches()
        let first = launches.launch()
        await showMarkdown(first, "notes", "x")
        first.archive(panel("notes"))

        first.closeAll()   // what stopAncillary does at quit

        #expect(launches.fileExists)
        #expect(launches.launch().archived.map(\.id) == [panel("notes")])
    }

    @Test("binding another conversation's engine shows its own archive, and the first conversation's is intact when it is bound again")
    func switchingConversations() async {
        let launches = Launches()
        let other = UUID()
        let panels = launches.launch()
        await showMarkdown(panels, "a", "in A")
        panels.archive(panel("a"))

        panels.attach(conversation: other, scope: launches.scope)
        #expect(panels.archived.isEmpty, "A's panels are not B's")
        await showMarkdown(panels, "b", "in B")
        panels.archive(panel("b"))
        #expect(panels.archived.map(\.id) == [panel("b")])

        panels.attach(conversation: launches.conversation, scope: launches.scope)
        #expect(panels.archived.map(\.id) == [panel("a")])
        panels.attach(conversation: other, scope: launches.scope)
        #expect(panels.archived.map(\.id) == [panel("b")])
    }

    @Test("an unarchived panel is live again and is not in the file, so a relaunch does not bring it back archived")
    func unarchivedIsNotKept() async {
        let launches = Launches()
        let first = launches.launch()
        await showMarkdown(first, "notes", "x")
        first.archive(panel("notes"))
        first.unarchive(panel("notes"))
        await first.settled()

        #expect(!launches.fileExists, "nothing archived, so nothing on disk")
        let second = launches.launch()
        #expect(second.archived.isEmpty)
        #expect(second.panels.isEmpty)
    }

    @Test("closing an archived panel removes it from the file, and closing a live panel leaves the archive alone")
    func closeRemovesFromTheArchive() async {
        let launches = Launches()
        let first = launches.launch()
        await showMarkdown(first, "keep", "x")
        await showMarkdown(first, "drop", "y")
        await showMarkdown(first, "live", "z")
        first.archive(panel("keep"))
        first.archive(panel("drop"))

        first.close(panel("live"))
        #expect(launches.launch().archived.map(\.id) == [panel("drop"), panel("keep")])

        first.close(panel("drop"))
        #expect(launches.launch().archived.map(\.id) == [panel("keep")])
    }

    @Test("a show to an archived panel brings it live, and a relaunch does not resurrect the old archived content")
    func showToArchivedReplacesIt() async {
        let launches = Launches()
        let first = launches.launch()
        await showMarkdown(first, "notes", "old")
        first.archive(panel("notes"))
        await showMarkdown(first, "notes", "new")

        #expect(launches.launch().archived.isEmpty)
    }

    @Test("an elided panel has no data and is not kept")
    func elidedIsNotKept() {
        let launches = Launches()
        let first = launches.launch()
        first.showElided(panel("gone"), template: .markdown, title: "Gone")
        first.archive(panel("gone"))

        #expect(!launches.fileExists)
        #expect(launches.launch().archived.isEmpty)
    }

    @Test("a panel archived while its data was still being fetched is kept once the data lands, not before")
    func archivedWhileLoading() async throws {
        let launches = Launches()
        let first = launches.launch()
        let held = HeldData(.object(["markdown": .string("# Slow")]))
        first.show(panel("slow"), template: .markdown, title: "Slow") { await held.fetch() }
        await held.untilFetching()
        first.archive(panel("slow"))
        #expect(launches.launch().archived.isEmpty, "no data yet, so nothing to keep")

        held.release()
        await first.settled()

        let second = launches.launch()
        #expect(second.archived.map(\.id) == [panel("slow")])
        second.unarchive(panel("slow"))
        await second.settled()
        #expect(launches.hosts.hosts.last?.rendered == [held.value])
    }

    @Test("archiving past the cap drops the panel archived longest ago, in memory and on disk alike")
    func countCap() async {
        let launches = Launches()
        let first = launches.launch()
        let total = CanvasArchiveLimits.maxPanels + 2
        for index in 0..<total {
            await showMarkdown(first, "p\(index)", "x")
            first.archive(panel("p\(index)"))
        }

        let expected = (2..<total).reversed().map { panel("p\($0)") }
        #expect(first.archived.map(\.id) == expected, "p0 and p1 were archived longest ago")
        #expect(launches.launch().archived.map(\.id) == expected)
    }

    @Test("archiving past the byte budget drops the oldest archived until the rest fit")
    func byteCap() async {
        let launches = Launches()
        let first = launches.launch()
        let text = String(repeating: "x", count: 1_900_000)
        for index in 0..<5 {
            await showCode(first, "c\(index)", path: "f\(index).swift", text: text)
            first.archive(panel("c\(index)"))
        }

        let expected = (1..<5).reversed().map { panel("c\($0)") }
        #expect(first.archived.map(\.id) == expected, "four of these fit in 8 MiB; the first archived goes")
        #expect(launches.launch().archived.map(\.id) == expected)
    }
}

/// A `show_file` panel keeps natter's own read of the file. What it must not
/// do is outlive the file being readable (INV-DISPLAY-read-never-wider-than-agent,
/// ADR 0019 item 5, 2026-10-06).
@MainActor
@Suite(.tags(.security))
struct CanvasPanelArchiveFileReadTests {
    private func archivedFile(_ launches: Launches, text: String = "let secret = 42\n") async -> CanvasPanels {
        let first = launches.launch()
        await showCode(first, "src", path: "sub/b.swift", text: text)
        first.archive(panel("src"))
        return first
    }

    @Test("a kept show_file panel comes back with its text while its folder is still readable")
    func readableStaysKept() async throws {
        let launches = Launches()
        _ = await archivedFile(launches)
        let second = launches.launch()
        #expect(second.archived.map(\.id) == [panel("src")])
        second.unarchive(panel("src"))
        await second.settled()
        #expect(launches.hosts.hosts.last?.rendered == [.object([
            "path": .string("sub/b.swift"), "text": .string("let secret = 42\n")])])
    }

    @Test("a folder made private after the panel was archived is not brought back, and its text leaves the disk")
    func nowPrivateIsNotBroughtBackAndIsScrubbed() async {
        let launches = Launches()
        _ = await archivedFile(launches)
        #expect(launches.fileText.contains("let secret = 42"), "the premise: the text was on disk")
        var stricter = launches.scope
        stricter.privateFolders.append(workspace + "/sub")

        let second = launches.launch(scope: stricter)

        #expect(second.archived.isEmpty)
        #expect(!launches.fileText.contains("let secret = 42"), "rewritten without it, not merely hidden")
        #expect(!launches.fileExists, "and with nothing left, the file goes")
        #expect(launches.launch().archived.isEmpty, "gone for good, not only for the stricter launch")
    }

    @Test("a different workspace gets no show_file panel from this conversation's earlier one")
    func otherWorkspaceDoesNot() async {
        let launches = Launches()
        _ = await archivedFile(launches)
        var elsewhere = launches.scope
        elsewhere.workspaceDirectory = "/tmp/some-other-workspace"

        #expect(launches.launch(scope: elsewhere).archived.isEmpty)
    }

    @Test("a read that was refused is a notice naming a path, and archiving it keeps nothing")
    func refusedReadIsNotKept() async {
        let launches = Launches()
        let first = launches.launch()
        first.show(panel("k"), template: .code, data: .object([
            "path": .string("secrets/key"), "notice": .string(WorkspaceFile.refusedNotice),
        ]), title: "key")
        await first.settled()
        first.archive(panel("k"))

        #expect(!launches.fileExists)
        #expect(!launches.fileText.contains("secrets/key"))
        #expect(launches.launch().archived.isEmpty)
    }

    @Test("a file written by hand with a diff-template panel brings back only the panels a show could have made")
    func forgedRecordsAreRefused() throws {
        let launches = Launches()
        let store = launches.support.archiveStore
        var forgedDiff = ArchivedCanvasPanel(
            id: panel("d"), template: .markdown, title: "Diff", shownAt: StubCanvasHost.shownAt,
            data: .object(["json": .string("{}")]))
        forgedDiff.template = "diff"
        let plain = ArchivedCanvasPanel(
            id: panel("m"), template: .markdown, title: "Fine", shownAt: StubCanvasHost.shownAt,
            data: .object(["markdown": .string("x")]))
        store.save(CanvasArchiveRecord(workspaceDirectory: workspace, panels: [forgedDiff, plain]), for: launches.conversation)

        #expect(launches.launch().archived.map(\.id) == [panel("m")])
    }
}

/// `CanvasArchiveLimits.maxDataBytes(for:)` restates NatterCanvas's own
/// per-template limits, because NatterPersistence may not import it. This is
/// the test that fails when the two drift.
struct CanvasArchiveLimitsAgreeTests {
    @Test("every template the archive keeps has the same data limit as the template's own")
    func archiveLimitsAgreeWithTheRegistry() throws {
        for template in CanvasTemplateName.allCases where template != .diff {
            let entry = try #require(CanvasTemplateRegistry.builtIn[template])
            #expect(
                CanvasArchiveLimits.maxDataBytes(for: template) == entry.maxDataBytes,
                "\(template.rawValue): the archive and the template disagree on how big its data may be")
        }
    }
}

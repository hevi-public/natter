import Foundation
import NatterCanvas
import NatterClient
import NatterProtocol
import Testing
@testable import NatterApp

/// Drives `CanvasPanels` directly over `StubCanvasHost`s, so no WebContent
/// process starts: the store is the whole of close, archive and unarchive
/// (natter#228, ADR 0019 item 5). The rules the Display window's list is built
/// on live here rather than in the view, which is untested SwiftUI.
@MainActor
private func show(
    _ panels: CanvasPanels, _ id: String, _ markdown: String, title: String? = nil
) async {
    panels.show(
        PanelID(rawValue: id), template: .markdown,
        data: .object(["markdown": .string(markdown)]), title: title)
    await panels.settled()
}

private func panel(_ id: String) -> PanelID { PanelID(rawValue: id) }

/// Closing and archiving a panel from the Display window's list (natter#228).
///
/// The two decisions ADR 0019 item 5 records, and what each test here pins:
/// an archived panel keeps only its **data**, never a live web view — so
/// archiving kills its WebContent process and unarchiving renders that data in
/// a fresh one; and an archived panel does **not** count toward
/// `DisplayLimits.maxCanvasPanels`, because the cap is about live web views.
@MainActor
struct CanvasPanelArchiveTests {
    @Test("closing a panel takes it off the list and kills its web content process")
    func closeRemovesAndKills() async throws {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        await show(panels, "notes", "x")
        #expect(panels.panels.map(\.id) == [panel("notes")])

        panels.close(panel("notes"))

        #expect(panels.panels.isEmpty)
        #expect(panels.archived.isEmpty, "closing is not archiving")
        #expect(panels.view(for: panel("notes")) == nil)
        let host = try #require(made.hosts.first)
        #expect(host.isClosed, "CanvasPanel.close kills the WebContent process")
    }

    @Test("archiving a panel gives up its web view and process but keeps its data")
    func archiveKeepsOnlyTheData() async throws {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        await show(panels, "notes", "# Kept", title: "Meeting notes")

        panels.archive(panel("notes"))

        #expect(panels.panels.isEmpty, "an archived panel is not a live panel")
        #expect(panels.archived.map(\.id) == [panel("notes")])
        let archived = try #require(panels.archived.first)
        #expect(archived.title == "Meeting notes", "it keeps its title and template for the row")
        #expect(archived.template == .markdown)
        #expect(archived.hasView == false)
        #expect(panels.view(for: panel("notes")) == nil)
        let host = try #require(made.hosts.first)
        #expect(host.isClosed, "its WebContent process is killed")
        #expect(made.hosts.count == 1, "and no replacement is made while it is archived")
    }

    @Test("unarchiving renders the panel's last data again, in a fresh web view")
    func unarchiveRendersTheLastData() async throws {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        await show(panels, "notes", "# Kept", title: "Meeting notes")
        panels.archive(panel("notes"))

        panels.unarchive(panel("notes"))
        await panels.settled()

        #expect(panels.archived.isEmpty)
        let live = try #require(panels.panels.first)
        #expect(live.id == panel("notes"))
        #expect(live.title == "Meeting notes")
        #expect(live.phase == .rendered)
        #expect(live.hasView)
        #expect(made.hosts.count == 2, "a fresh web view, because archiving killed the first")
        let host = try #require(made.hosts.last)
        #expect(host.loaded == ["markdown"])
        #expect(host.rendered == [.object(["markdown": .string("# Kept")])], "its last data, re-rendered")
        #expect(host.themesApplied == 1, "themed on load, like any other panel")
        #expect(host.isMonitoring, "and its heartbeat runs again")
    }

    @Test("an unarchived panel gets its last present step again, after its data")
    func unarchiveReappliesTheLastStep() async throws {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        await show(panels, "notes", "# Kept")
        panels.step(panel("notes"), focus: .object(["path": .string("a.swift")]))
        await panels.settled()
        panels.archive(panel("notes"))

        panels.unarchive(panel("notes"))
        await panels.settled()

        #expect(made.hosts.count == 2)
        let host = try #require(made.hosts.last)
        #expect(host.rendered == [.object(["markdown": .string("# Kept")])])
        #expect(host.steps == [.object(["path": .string("a.swift")])],
                "the last step is applied again on top of the re-render, as a recovery does (natter#205's lastStep)")
    }

    @Test("an archived panel does not count toward the eight live panels")
    func archivedPanelsDoNotCountTowardTheCap() async {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        for index in 1...DisplayLimits.maxCanvasPanels { await show(panels, "p\(index)", "x") }
        panels.archive(panel("p1"))
        panels.archive(panel("p2"))

        await show(panels, "p9", "x")
        await show(panels, "p10", "x")

        #expect(panels.panels.count == DisplayLimits.maxCanvasPanels)
        #expect(panels.archived.map(\.id.rawValue) == ["p2", "p1"], "most recently archived first")
        #expect(Set(panels.panels.map(\.id.rawValue))
            == Set(["p3", "p4", "p5", "p6", "p7", "p8", "p9", "p10"]),
            "the two archived panels made room; nothing live was evicted")
        #expect(made.hosts.filter(\.isClosed).count == 2, "only the two archived panels' processes were closed")
    }

    @Test("with the live cap full and panels in the archive, a new panel still evicts the least recently shown live one")
    func evictionIgnoresTheArchive() async {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        for index in 1...DisplayLimits.maxCanvasPanels { await show(panels, "p\(index)", "x") }
        panels.archive(panel("p1"))
        await show(panels, "p9", "x")   // back to a full live set, one archived
        #expect(panels.panels.count == DisplayLimits.maxCanvasPanels)

        await show(panels, "p10", "x")

        #expect(panels.panels.count == DisplayLimits.maxCanvasPanels)
        #expect(!panels.panels.contains { $0.id == panel("p2") }, "p2 was the least recently shown live panel")
        #expect(panels.archived.map(\.id) == [panel("p1")], "eviction never touches the archive")
    }

    @Test("a show to an archived panel brings it back and renders the new data there")
    func showUnarchives() async throws {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        await show(panels, "notes", "one", title: "First")
        panels.archive(panel("notes"))

        await show(panels, "notes", "two")

        #expect(panels.archived.isEmpty, "the agent replacing a panel's content brings it back")
        #expect(panels.panels.map(\.id) == [panel("notes")])
        #expect(panels.panels.first?.title == "Markdown", "a show with no title falls back to the template's")
        #expect(made.hosts.count == 2)
        let host = try #require(made.hosts.last)
        #expect(host.rendered == [.object(["markdown": .string("two")])])
    }

    @Test("an archived panel whose data the replay ring dropped comes back still unavailable, with no web view")
    func archivedElidedPanelStaysElided() async {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        panels.showElided(panel("notes"), template: .markdown, title: "Notes")
        panels.archive(panel("notes"))
        #expect(panels.archived.first?.isElided == true)

        panels.unarchive(panel("notes"))
        await panels.settled()

        #expect(panels.panels.first?.isElided == true)
        #expect(panels.panels.first?.hasView == false)
        #expect(made.hosts.isEmpty, "there is no data to render, so no web view is made for it")
    }

    /// natter#228's issue left this open: "a later `show` or `present` step
    /// naming that panel id is then ignored, as today for an unknown panel;
    /// or it reopens it, which is a decision to make here." It falls out of
    /// the existing shapes, and this pins both halves so neither drifts.
    @Test("a show to a closed panel opens it afresh, with none of its old data; a present step for one is ignored")
    func showReopensAClosedPanelButAStepDoesNot() async throws {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        await show(panels, "notes", "one", title: "First")
        panels.step(panel("notes"), focus: .object(["path": .string("a.swift")]))
        await panels.settled()
        panels.close(panel("notes"))

        // A step naming a panel the app does not have does nothing at all:
        // the server cannot know which panels the app still holds.
        panels.step(panel("notes"), focus: .object(["path": .string("b.swift")]))
        await panels.settled()
        #expect(panels.panels.isEmpty, "a step never opens a panel")
        #expect(made.hosts.count == 1)

        // A show does open it, as a fresh panel: closing dropped its data.
        await show(panels, "notes", "two")
        #expect(panels.panels.map(\.id) == [panel("notes")])
        #expect(made.hosts.count == 2, "a new web view, not the closed one")
        let host = try #require(made.hosts.last)
        #expect(host.rendered == [.object(["markdown": .string("two")])])
        #expect(host.steps.isEmpty, "the closed panel's last step went with it")
    }

    @Test("closing every panel closes the archived ones too")
    func closeAllIncludesTheArchive() async {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        await show(panels, "a", "x")
        await show(panels, "b", "x")
        panels.archive(panel("a"))

        panels.closeAll()

        #expect(panels.panels.isEmpty)
        #expect(panels.archived.isEmpty, "an archived panel does not outlive the session's panels")
        #expect(made.hosts.allSatisfy { $0.isClosed })
    }

    /// `step` acts only on a live panel, for the reason it ignores a closed
    /// one: the server cannot know which panels the app still holds.
    @Test("a present step for an archived panel is ignored, so unarchiving re-applies the step it had")
    func stepToAnArchivedPanelIsIgnored() async throws {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        await show(panels, "notes", "# Kept")
        panels.step(panel("notes"), focus: .object(["path": .string("a.swift")]))
        await panels.settled()
        panels.archive(panel("notes"))

        panels.step(panel("notes"), focus: .object(["path": .string("b.swift")]))
        await panels.settled()
        #expect(panels.archived.map(\.id) == [panel("notes")], "a step does not unarchive a panel")

        panels.unarchive(panel("notes"))
        await panels.settled()
        let host = try #require(made.hosts.last)
        #expect(host.steps == [.object(["path": .string("a.swift")])])
    }

    @Test("a show straight after an unarchive renders only the new data, never the archived data first")
    func showRightAfterUnarchiveSkipsTheArchivedData() async throws {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        await show(panels, "notes", "old")
        panels.archive(panel("notes"))

        panels.unarchive(panel("notes"))
        panels.show(panel("notes"), template: .markdown, data: .object(["markdown": .string("new")]), title: nil)
        await panels.settled()

        #expect(made.hosts.count == 2)
        let host = try #require(made.hosts.last)
        #expect(host.rendered == [.object(["markdown": .string("new")])])
    }
}

/// Holds a `show`'s data back (the closure overload, natter#205's `show_file`
/// read) until the test lets it go, so a panel can be archived while its data
/// is still being fetched.
final class HeldData: Sendable {
    let value: JSONValue
    private let entered: AsyncStream<Void>
    private let enteredSignal: AsyncStream<Void>.Continuation
    private let released: AsyncStream<Void>
    private let releaseSignal: AsyncStream<Void>.Continuation

    init(_ value: JSONValue) {
        self.value = value
        let enteredStream = AsyncStream.makeStream(of: Void.self)
        entered = enteredStream.stream
        enteredSignal = enteredStream.continuation
        let releasedStream = AsyncStream.makeStream(of: Void.self)
        released = releasedStream.stream
        releaseSignal = releasedStream.continuation
    }

    /// The `data` closure: says it has started, then waits to be released.
    func fetch() async -> JSONValue {
        enteredSignal.yield()
        for await _ in released { break }
        return value
    }

    /// Returns once `fetch` is running.
    func untilFetching() async {
        for await _ in entered { break }
    }

    func release() { releaseSignal.yield() }
}

/// Archiving a panel whose `show` has not finished (natter#228). Archiving
/// leaves the panel's queue running, so the show's data still arrives and is
/// kept, and unarchiving renders it. Before that, the data was dropped and an
/// unarchived panel stayed `loading`, with no web view, for good.
@MainActor
struct CanvasPanelArchiveWhileLoadingTests {
    @Test("a panel archived before its show's data was fetched comes back with that data")
    func archiveBeforeTheShowRuns() async throws {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        let data = JSONValue.object(["markdown": .string("# Late")])
        panels.show(panel("notes"), template: .markdown, data: data, title: "Notes")
        panels.archive(panel("notes"))   // the show's job has not started yet
        await panels.settled()
        #expect(made.hosts.isEmpty, "nothing renders into an archived panel")

        panels.unarchive(panel("notes"))
        await panels.settled()

        let live = try #require(panels.panels.first)
        #expect(live.phase == .rendered, "not stuck at loading")
        #expect(live.hasView)
        #expect(made.hosts.count == 1)
        #expect(made.hosts.first?.rendered == [data])
    }

    @Test("a panel archived while its show's data is being fetched keeps the data and renders it when unarchived")
    func archiveWhileFetching() async throws {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        let held = HeldData(.object(["markdown": .string("# Slow")]))
        panels.show(panel("file"), template: .markdown, title: "File") { await held.fetch() }
        await held.untilFetching()
        panels.archive(panel("file"))

        held.release()
        await panels.settled()
        #expect(made.hosts.isEmpty, "the data arrived while archived: kept, not rendered")

        panels.unarchive(panel("file"))
        await panels.settled()

        let live = try #require(panels.panels.first)
        #expect(live.phase == .rendered, "not stuck at loading")
        #expect(live.hasView)
        #expect(made.hosts.count == 1)
        #expect(made.hosts.first?.rendered == [held.value])
    }

    @Test("a panel unarchived while its show's data is still being fetched renders that data once")
    func unarchiveWhileFetchingRendersOnce() async throws {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        let held = HeldData(.object(["markdown": .string("# Slow")]))
        panels.show(panel("file"), template: .markdown, title: "File") { await held.fetch() }
        await held.untilFetching()
        panels.archive(panel("file"))
        panels.unarchive(panel("file"))

        held.release()
        await panels.settled()

        let live = try #require(panels.panels.first)
        #expect(live.phase == .rendered)
        #expect(made.hosts.count == 1)
        #expect(made.hosts.first?.rendered == [held.value],
                "the show renders it; the unarchive, queued behind it, does not render it again")
    }

    @Test("a panel archived again before its unarchive rendered gets no web view")
    func archiveAgainBeforeTheUnarchiveRenders() async throws {
        let made = StubCanvasHosts()
        let panels = StubCanvasHost.store(recording: made)
        await show(panels, "notes", "# Kept")
        panels.archive(panel("notes"))

        panels.unarchive(panel("notes"))
        panels.archive(panel("notes"))   // the unarchive's render has not run yet
        await panels.settled()

        #expect(panels.archived.map(\.id) == [panel("notes")])
        #expect(made.hosts.count == 1, "no web view is made, even briefly, for a panel that is archived again")
    }
}

/// The order the Display window's list puts panels in (natter#228): the live
/// ones most recently shown first, so the panel just shown is at the top.
@MainActor
struct CanvasPanelListOrderTests {
    @Test("the list shows live panels most recently shown first, and a show moves its panel to the top")
    func newestFirst() async {
        let panels = StubCanvasHost.store(now: StubCanvasHost.tickingClock())
        await show(panels, "a", "x")
        await show(panels, "b", "x")
        await show(panels, "c", "x")
        #expect(panels.newestFirst.map(\.id.rawValue) == ["c", "b", "a"])

        await show(panels, "a", "again")

        #expect(panels.newestFirst.map(\.id.rawValue) == ["a", "c", "b"])
        #expect(panels.panels.map(\.id.rawValue) == ["a", "b", "c"],
                "`panels` is still the order they were first shown; the list order is `newestFirst`")
    }

    @Test("a panel's row carries when it was last shown")
    func shownAtFollowsTheLastShow() async throws {
        let panels = StubCanvasHost.store(now: StubCanvasHost.tickingClock())
        await show(panels, "a", "x")
        let first = try #require(panels.panels.first?.shownAt)
        await show(panels, "b", "x")
        await show(panels, "a", "again")

        let again = try #require(panels.panels.first { $0.id == panel("a") }?.shownAt)
        #expect(again > first, "showing a panel again moves its time forward")
        #expect(again == panels.newestFirst.first?.shownAt, "and it is the newest")
    }

    @Test("an unarchived panel keeps the time it was last shown")
    func unarchiveKeepsTheTime() async throws {
        let panels = StubCanvasHost.store(now: StubCanvasHost.tickingClock())
        await show(panels, "a", "x")
        let shown = try #require(panels.panels.first?.shownAt)
        panels.archive(panel("a"))
        #expect(panels.archived.first?.shownAt == shown, "the archived row says when it was shown, not when it was archived")

        panels.unarchive(panel("a"))
        await panels.settled()

        #expect(panels.panels.first?.shownAt == shown, "unarchiving is not the agent showing it again")
    }
}

/// The selection rule a `show` follows, with the archive in the picture
/// (natter#228). The pre-existing rules are `AppModelCanvasTests`'.
@MainActor
struct AppModelCanvasArchiveSelectionTests {
    private func frame(seq: UInt64, request: DisplayRequest?) -> ClientViewState {
        ClientViewState(
            status: .listening, transcript: [], transcriptRevision: 0, structureRevision: 0,
            partialText: "", micOpen: true, bargeIn: .full, claudeSessionID: nil,
            activeModel: nil, pendingApprovals: [], pendingSpeechText: nil,
            displayRequest: request, displayRequestRevision: seq,
            seq: seq, emittedAt: Date())
    }

    private func send(_ model: AppModel, _ id: String, _ markdown: String, seq: UInt64) async {
        let request = DisplayRequest(panel: panel(id), command: .show(
            template: .markdown, data: .object(["markdown": .string(markdown)]), title: nil))
        model.viewModel?.apply(frame(seq: seq, request: request), via: .pump)
        await model.canvasPanels.settled()
    }

    @Test("a show to an archived panel unarchives it and selects it, and still does not re-front a visible window")
    func showOnArchivedSelectsWithoutReopening() async throws {
        let made = StubCanvasHosts()
        try await TempAppSupport().withModel(canvasPanels: StubCanvasHost.store(recording: made)) { model, _ in
            await send(model, "notes", "one", seq: 1)
            model.canvasPanels.archive(panel("notes"))
            model.changesWindowVisible = true
            let opens = model.changesOpenRequest
            let firstToken = model.canvasSelectionRequest?.token

            await send(model, "notes", "two", seq: 2)

            #expect(model.canvasPanels.archived.isEmpty)
            #expect(model.canvasPanels.panels.map(\.id) == [panel("notes")])
            #expect(model.canvasSelectionRequest?.panel == panel("notes"))
            #expect(model.canvasSelectionRequest?.token != firstToken, "the show selects its panel again")
            #expect(model.changesOpenRequest == opens, "a visible window is never re-fronted")
            let host = try #require(made.hosts.last)
            #expect(host.rendered == [.object(["markdown": .string("two")])])
        }
    }

    @Test("binding a new conversation's engine closes the live panels and leaves the other conversation's archived ones out of the list")
    func newEngineClosesArchivedPanelsToo() async {
        let made = StubCanvasHosts()
        await TempAppSupport().withModel(canvasPanels: StubCanvasHost.store(recording: made)) { model, _ in
            await send(model, "a", "x", seq: 1)
            await send(model, "b", "x", seq: 2)
            model.canvasPanels.archive(panel("a"))
            let firstEngine = model.engine

            model.newConversation()
            let deadline = Date().addingTimeInterval(10)
            while model.engine == nil || model.engine === firstEngine, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }

            #expect(model.canvasPanels.panels.isEmpty)
            #expect(model.canvasPanels.archived.isEmpty, "panels belong to the conversation that showed them (natter#233: archived ones come back when it is opened again)")
            #expect(made.hosts.allSatisfy { $0.isClosed })
            #expect(model.canvasSelectionRequest == nil)
        }
    }
}

/// natter's theme tokens and the kit's are one contract (ADR 0019 item 3's
/// theming note). `CanvasTheme` sends the keys; `DisplayKit/theme.js` maps
/// them onto CSS variables and `theme.css` declares each with a light default
/// and a dark override. A token added on one side only is a page that quietly
/// keeps the kit's default colour, which is exactly what natter#228's styling
/// pass must not introduce.
@MainActor
struct CanvasThemeTokenTests {
    @Test("the tokens CanvasTheme sends are the ones the kit reads, and nothing else")
    func tokenKeysAreTheKitsContract() {
        #expect(Set(CanvasTheme.colorTokenKeys + ["appearance"]) == CanvasTheme.tokenKeys,
                "a colour added to CanvasTheme.colors() must be added to tokenKeys, theme.js and theme.css")
        // The kit's side, as `DisplayKit/theme.js`'s `properties` map spells
        // it. Changing this list means changing theme.js and theme.css in the
        // same PR (CONVENTIONS §1).
        #expect(CanvasTheme.tokenKeys == [
            "appearance", "text", "secondaryText", "background", "separator", "accent", "link", "codeBackground",
        ])
    }
}

import Foundation
import NatterCanvas
import NatterClient
import NatterComposition
import NatterProtocol
import Testing
@testable import NatterApp

/// A scratch workspace for the app's half of `show_file` (natter#205).
private struct ScratchWorkspace {
    let root: String
    var workspace: String { root + "/ws" }

    init() throws {
        root = FileManager.default.temporaryDirectory.path + "/natter-appsf-" + UUID().uuidString.prefix(8)
        let files: [(String, Data)] = [
            ("ws/Sources/a.swift", Data("let a = 1\nlet b = 2\n".utf8)),
            ("ws/secrets/key", Data("PRIVATE\n".utf8)),
            ("ws/big.txt", Data(repeating: 0x61, count: WorkspaceFile.maxBytes + 1)),
            ("ws/exactly.txt", Data(repeating: 0x61, count: WorkspaceFile.maxBytes)),
            ("ws/image.png", Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01])),
            ("ws/latin1.txt", Data([0x63, 0x61, 0x66, 0xE9])),
            ("ws/nul.txt", Data("valid\u{0}utf8".utf8)),
            ("outside/file.txt", Data("outside\n".utf8)),
        ]
        for (file, data) in files {
            let path = root + "/" + file
            try FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: path))
        }
        try FileManager.default.createSymbolicLink(atPath: workspace + "/out-link", withDestinationPath: root + "/outside/file.txt")
        try FileManager.default.createSymbolicLink(atPath: workspace + "/out-dir", withDestinationPath: root + "/outside")
        try FileManager.default.createSymbolicLink(atPath: workspace + "/secrets/back", withDestinationPath: workspace + "/Sources")
    }

    var privateFolders: [String] { [workspace + "/secrets"] }

    func read(_ path: String) -> WorkspaceFile.Contents {
        WorkspaceFile.read(path, workspaceDirectory: workspace, privateFolders: privateFolders)
    }

    func remove() { try? FileManager.default.removeItem(atPath: root) }
}

/// `WorkspaceFile.read`: the app reads a file for the display only through
/// `ReadScope` again (defence in depth behind `VoiceSession`'s check), and
/// shows a fixed sentence, never content, for a file too large or not text.
@Suite(.tags(.security))
struct WorkspaceFileReadTests {
    @Test("a workspace text file is read whole")
    func textIsRead() throws {
        let scratch = try ScratchWorkspace()
        defer { scratch.remove() }
        #expect(scratch.read("Sources/a.swift") == .text("let a = 1\nlet b = 2\n"))
        #expect(scratch.read("exactly.txt") == .text(String(repeating: "a", count: WorkspaceFile.maxBytes)))
    }

    @Test("a private, outside, linked-out or missing file is refused alike, even though the server let it through")
    func refusedAgain() throws {
        let scratch = try ScratchWorkspace()
        defer { scratch.remove() }
        for path in ["secrets/key", "../outside/file.txt", "out-link", "missing.swift", scratch.root + "/outside/file.txt"] {
            #expect(scratch.read(path) == .refused, "\(path)")
        }
    }

    @Test("a private folder's path is refused even where it leads back into the workspace")
    func privatePathBackIntoWorkspace() throws {
        let scratch = try ScratchWorkspace()
        defer { scratch.remove() }
        #expect(scratch.read("secrets/back/a.swift") == .refused)
        #expect(scratch.read("Sources/a.swift") != .refused)
    }

    /// The race the re-check is for: `ReadScope.resolve` saw a real folder,
    /// and by the open it was a link out of the workspace. Simulated by
    /// handing the open a path through such a link directly.
    @Test("a folder swapped for a link after the check is caught by the re-check on the opened file's own path")
    func recheckAfterOpen() throws {
        let scratch = try ScratchWorkspace()
        defer { scratch.remove() }
        let workspace = try #require(realpath(scratch.workspace, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        })
        let read = WorkspaceFile.read(
            resolved: workspace + "/out-dir/file.txt", workspaceDirectory: scratch.workspace,
            privateFolders: scratch.privateFolders, home: NSHomeDirectory())
        #expect(read == .refused)
        let linkAtTheEnd = WorkspaceFile.read(
            resolved: workspace + "/out-link", workspaceDirectory: scratch.workspace,
            privateFolders: scratch.privateFolders, home: NSHomeDirectory())
        #expect(linkAtTheEnd == .refused, "a last component that became a link out is refused")
        let fine = WorkspaceFile.read(
            resolved: workspace + "/Sources/a.swift", workspaceDirectory: scratch.workspace,
            privateFolders: scratch.privateFolders, home: NSHomeDirectory())
        #expect(fine == .text("let a = 1\nlet b = 2\n"))
    }

    @Test("over the cap is too large; a NUL or invalid UTF-8 is not text")
    func capAndBinary() throws {
        let scratch = try ScratchWorkspace()
        defer { scratch.remove() }
        #expect(scratch.read("big.txt") == .tooLarge)
        #expect(scratch.read("image.png") == .binary)
        #expect(scratch.read("latin1.txt") == .binary)
        #expect(scratch.read("nul.txt") == .binary, "valid UTF-8 with a NUL is not text either")
    }

    @Test("the template data carries text only for text; every other outcome is a fixed notice")
    func templateData() {
        let lines = LineRange(start: 2, end: 3)
        #expect(WorkspaceFile.templateData(path: "a.swift", lines: lines, contents: .text("x"))
            == .object(["path": .string("a.swift"), "text": .string("x"), "lines": .string("2-3")]))
        for (contents, notice) in [(WorkspaceFile.Contents.tooLarge, WorkspaceFile.tooLargeNotice),
                                   (.binary, WorkspaceFile.binaryNotice), (.refused, WorkspaceFile.refusedNotice)] {
            #expect(WorkspaceFile.templateData(path: "a.swift", lines: lines, contents: contents)
                == .object(["path": .string("a.swift"), "notice": .string(notice)]))
        }
    }
}

/// `AppModel`'s half of `show_file` and of a `present` step for a canvas
/// panel (natter#205), over `StubCanvasHost`s.
@MainActor
struct AppModelShowFileTests {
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

    private func config(_ scratch: ScratchWorkspace) -> ChatConfig {
        var config = ChatConfig()
        config.workspaceDirectory = scratch.workspace
        config.privateFolders = scratch.privateFolders
        return config
    }

    @Test("a show_file opens a code panel titled by the file's name, with natter's own read of the file")
    func showFileRendersTheRead() async throws {
        let scratch = try ScratchWorkspace()
        defer { scratch.remove() }
        let made = StubCanvasHosts()
        await TempAppSupport().withModel(config: config(scratch), canvasPanels: StubCanvasHost.store(recording: made)) { model, _ in
            let panel = PanelID(rawValue: "src")
            await send(model, DisplayRequest(
                panel: panel, command: .showFile(path: "Sources/a.swift", lines: LineRange(start: 2, end: 2))), seq: 1)

            #expect(model.changesOpenRequest == 1)
            #expect(model.canvasSelectionRequest?.panel == panel)
            #expect(model.canvasPanels.panels.map(\.title) == ["a.swift"])
            #expect(made.hosts.first?.loaded == ["code"])
            #expect(made.hosts.first?.rendered == [.object([
                "path": .string("Sources/a.swift"), "text": .string("let a = 1\nlet b = 2\n"), "lines": .string("2"),
            ])])
        }
    }

    @Test("a path the app's own check refuses shows the fixed notice and none of the file", .tags(.security))
    func appRefusesAgain() async throws {
        let scratch = try ScratchWorkspace()
        defer { scratch.remove() }
        let made = StubCanvasHosts()
        await TempAppSupport().withModel(config: config(scratch), canvasPanels: StubCanvasHost.store(recording: made)) { model, _ in
            // As if a request had reached the app without the server's check.
            await send(model, DisplayRequest(panel: PanelID(rawValue: "k"), command: .showFile(path: "secrets/key")), seq: 1)
            let rendered = made.hosts.first?.rendered ?? []
            #expect(rendered == [.object(["path": .string("secrets/key"), "notice": .string(WorkspaceFile.refusedNotice)])])
            #expect(!"\(rendered)".contains("PRIVATE"))
        }
    }

    @Test("a present step for a canvas panel reaches that panel's step, in order, and selects its tab")
    func stepReachesThePanel() async throws {
        let scratch = try ScratchWorkspace()
        defer { scratch.remove() }
        let made = StubCanvasHosts()
        await TempAppSupport().withModel(config: config(scratch), canvasPanels: StubCanvasHost.store(recording: made)) { model, _ in
            let panel = PanelID(rawValue: "src")
            await send(model, DisplayRequest(panel: panel, command: .showFile(path: "Sources/a.swift")), seq: 1)
            model.changesWindowVisible = true
            let first = model.canvasSelectionRequest?.token
            await send(model, DisplayRequest(panel: panel, command: .step(
                panel: panel, focus: .object(["lines": .string("1")]))), seq: 2)
            await send(model, DisplayRequest(panel: panel, command: .step(
                panel: panel, focus: .object(["lines": .string("2")]))), seq: 3)

            #expect(made.hosts.first?.steps == [.object(["lines": .string("1")]), .object(["lines": .string("2")])])
            #expect(made.hosts.first?.rendered.count == 1, "a step renders nothing again")
            #expect(model.canvasSelectionRequest?.panel == panel)
            #expect(model.canvasSelectionRequest?.token != first, "each step selects the tab")
            #expect(model.changesOpenRequest == 1, "a visible window is not re-opened")
            #expect(model.workspaceDiffSelectionRequest == nil, "the Workspace diff is not touched")
        }
    }

    @Test("a step for a panel the app does not have is ignored: no step, no tab, no window")
    func unknownPanelStepIsIgnored() async {
        let made = StubCanvasHosts()
        await TempAppSupport().withModel(canvasPanels: StubCanvasHost.store(recording: made)) { model, _ in
            let ghost = PanelID(rawValue: "ghost")
            await send(model, DisplayRequest(panel: ghost, command: .step(panel: ghost, focus: .object([:]))), seq: 1)
            #expect(made.hosts.isEmpty)
            #expect(model.canvasPanels.panels.isEmpty)
            #expect(model.canvasSelectionRequest == nil)
            #expect(model.changesOpenRequest == 0)
        }
    }

    @Test("after a recovery a panel renders its last data and then its last step again")
    func recoveryReappliesTheStep() async throws {
        let scratch = try ScratchWorkspace()
        defer { scratch.remove() }
        let made = StubCanvasHosts()
        await TempAppSupport().withModel(config: config(scratch), canvasPanels: StubCanvasHost.store(recording: made)) { model, _ in
            let panel = PanelID(rawValue: "src")
            await send(model, DisplayRequest(panel: panel, command: .showFile(path: "Sources/a.swift")), seq: 1)
            await send(model, DisplayRequest(panel: panel, command: .step(
                panel: panel, focus: .object(["lines": .string("2")]))), seq: 2)
            let host = try? #require(made.hosts.first)
            host?.onEvent(.recovered)
            await model.canvasPanels.settled()
            #expect(host?.rendered.count == 2)
            #expect(host?.steps == [.object(["lines": .string("2")]), .object(["lines": .string("2")])])
        }
    }
}

import Foundation
import NatterClient
import NatterProtocol
import Testing
@testable import NatterApp
@testable import NatterComposition

/// `AppModel`'s half of ADR 0018 (natter#202 phase B): a display request
/// reaching `ConversationViewModel` opens/focuses the Changes window and
/// selects the workspace tab — regardless of "Open automatically", which
/// gates a different signal (the working tree changed on its own).
/// Never starts the engine — same reasoning as
/// `AppModelApprovalRecordingTests`: constructing one over `PipelineBackends
/// .live` touches no hardware, and this suite drives
/// `ConversationViewModel.apply` directly.
struct AppModelDisplayRequestTests {
    @MainActor
    private func withModel(
        _ body: @MainActor (AppModel) async -> Void
    ) async {
        await TempAppSupport().withModel { model, _ in await body(model) }
    }

    private func frame(seq: UInt64, request: DisplayRequest?, revision: UInt64) -> ClientViewState {
        ClientViewState(
            status: .listening, transcript: [], transcriptRevision: 0, structureRevision: 0,
            partialText: "", micOpen: true, bargeIn: .full, claudeSessionID: nil,
            activeModel: nil, pendingApprovals: [], pendingSpeechText: nil,
            displayRequest: request, displayRequestRevision: revision,
            seq: seq, emittedAt: Date())
    }

    @Test("a display request bumps changesOpenRequest and sets the workspace selection")
    func opensAndSelects() async {
        await withModel { model in
            #expect(model.changesOpenRequest == 0)
            #expect(model.workspaceDiffSelectionRequest == nil)

            let request = DisplayRequest(panel: .changes, command: .showDiff(path: "a.swift"))
            model.viewModel?.apply(frame(seq: 1, request: request, revision: 1), via: .pump)

            #expect(model.changesOpenRequest == 1)
            #expect(model.workspaceDiffSelectionRequest?.path == "a.swift")
        }
    }

    @Test("openChangesAutomatically = false does not stop an explicit display request from opening")
    func ignoresTheAutoOpenPreference() async {
        await withModel { model in
            model.setOpenChangesAutomatically(false)
            #expect(!model.preferences.openChangesAutomatically)

            let request = DisplayRequest(panel: .changes, command: .showDiff(path: nil))
            model.viewModel?.apply(frame(seq: 1, request: request, revision: 1), via: .pump)

            #expect(model.changesOpenRequest == 1)
            #expect(model.workspaceDiffSelectionRequest?.path == nil)
        }
    }

    /// natter#204: a presentation step's `showDiff` carries its new-file
    /// range; the Changes window highlights what the selection request says.
    @Test("a display request with lines reaches the workspace selection with its range")
    func linesReachTheSelection() async {
        await withModel { model in
            let request = DisplayRequest(
                panel: .changes, command: .showDiff(path: "a.swift", lines: LineRange(start: 12, end: 18)))
            model.viewModel?.apply(frame(seq: 1, request: request, revision: 1), via: .pump)

            #expect(model.workspaceDiffSelectionRequest?.path == "a.swift")
            #expect(model.workspaceDiffSelectionRequest?.lines == 12...18)
            #expect(model.changesOpenRequest == 1)

            let plain = DisplayRequest(panel: .changes, command: .showDiff(path: "a.swift"))
            model.viewModel?.apply(frame(seq: 2, request: plain, revision: 2), via: .pump)
            #expect(model.workspaceDiffSelectionRequest?.lines == nil, "a later plain request clears the range")
        }
    }

    // MARK: per-step side effects (natter#204 QA, 2026-09-28)

    @Test("refresh only for a new path or a diff not yet read; open only a window not already showing")
    func effectsRule() {
        let a = DisplayCommand.showDiff(path: "a.swift", lines: LineRange(start: 1, end: 3))
        let aOther = DisplayCommand.showDiff(path: "a.swift", lines: LineRange(start: 9, end: 9))
        let b = DisplayCommand.showDiff(path: "b.swift")
        let whole = DisplayCommand.showDiff(path: nil)
        func effects(_ command: DisplayCommand, after previous: DisplayCommand?, loaded: Bool = true,
                     visible: Bool = true) -> AppModel.DisplayRequestEffects {
            AppModel.displayRequestEffects(
                for: command, previous: previous, diffLoaded: loaded, windowVisible: visible)
        }
        #expect(effects(a, after: nil).refresh, "the first request of a binding")
        #expect(!effects(aOther, after: a).refresh, "same path, other lines: the diff is current")
        #expect(effects(aOther, after: a, loaded: false).refresh, "nothing read yet")
        #expect(effects(b, after: a).refresh)
        #expect(effects(whole, after: a).refresh)
        #expect(!effects(whole, after: whole).refresh)
        #expect(!effects(a, after: a).open, "already showing: not pulled forward")
        #expect(effects(a, after: a, visible: false).open)
    }

    @Test("a visible Changes window is not re-opened by a request, but every request still selects")
    func visibleWindowIsNotReopened() async {
        await withModel { model in
            model.changesWindowVisible = true
            let first = DisplayRequest(
                panel: .changes, command: .showDiff(path: "a.swift", lines: LineRange(start: 1, end: 2)))
            model.viewModel?.apply(frame(seq: 1, request: first, revision: 1), via: .pump)
            let firstToken = model.workspaceDiffSelectionRequest?.token
            let second = DisplayRequest(
                panel: .changes, command: .showDiff(path: "a.swift", lines: LineRange(start: 5, end: 6)))
            model.viewModel?.apply(frame(seq: 2, request: second, revision: 2), via: .pump)

            #expect(model.changesOpenRequest == 0)
            #expect(model.workspaceDiffSelectionRequest?.lines == 5...6)
            #expect(model.workspaceDiffSelectionRequest?.token != firstToken)

            model.changesWindowVisible = false
            model.viewModel?.apply(frame(seq: 3, request: first, revision: 3), via: .pump)
            #expect(model.changesOpenRequest == 1, "closed again: the next request opens it")
        }
    }

    static let gitAvailable = FileManager.default.isExecutableFile(atPath: "/usr/bin/git")

    /// A repository with one commit, so the workspace diff loads (empty).
    private func repository() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-display-effects-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for arguments in [["init", "-q"], ["-c", "user.name=t", "-c", "user.email=t@t",
                                            "commit", "-q", "--allow-empty", "-m", "init"]] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", directory.path] + arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
        }
        return directory
    }

    @Test("once the diff is read, requests for the same path do not re-read it; a new path does",
          .enabled(if: gitAvailable, "needs /usr/bin/git"))
    @MainActor
    func samePathDoesNotRefresh() async throws {
        let repo = try repository()
        defer { try? FileManager.default.removeItem(at: repo) }
        var config = ChatConfig()
        config.workspaceDirectory = repo.path
        await TempAppSupport().withModel(config: config) { model, _ in
            #expect(model.workspaceChanges.directory == repo.path)
            let deadline = Date().addingTimeInterval(10)
            while !model.workspaceChanges.hasLoadedDiff, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            #expect(model.workspaceChanges.hasLoadedDiff)

            @MainActor func request(_ path: String?, _ lines: ClosedRange<Int>?, seq: UInt64) -> Int {
                let before = model.workspaceChanges.refreshRequests
                let command = DisplayCommand.showDiff(
                    path: path, lines: lines.flatMap { LineRange(start: $0.lowerBound, end: $0.upperBound) })
                model.viewModel?.apply(
                    frame(seq: seq, request: DisplayRequest(panel: .changes, command: command), revision: seq),
                    via: .pump)
                return model.workspaceChanges.refreshRequests - before
            }
            #expect(request("a.swift", 1...2, seq: 1) == 1, "the binding's first request reads the diff")
            #expect(request("a.swift", 5...9, seq: 2) == 0, "a presentation's next step, same file")
            #expect(request("a.swift", nil, seq: 3) == 0)
            #expect(request("b.swift", 3...3, seq: 4) == 1, "a new file")
            #expect(request(nil, nil, seq: 5) == 1, "the whole workspace")
            #expect(model.workspaceDiffSelectionRequest?.path == nil, "every request still selected")
        }
    }

    @Test("two requests for the same path both register as distinct events")
    func repeatedSamePathStillRegisters() async {
        await withModel { model in
            let request = DisplayRequest(panel: .changes, command: .showDiff(path: "a.swift"))
            model.viewModel?.apply(frame(seq: 1, request: request, revision: 1), via: .pump)
            let firstToken = model.workspaceDiffSelectionRequest?.token
            // A second, distinct wire message carrying the identical command:
            // the revision moves again (as it would from a fresh
            // ServerMessage.display), so this is a NEW request, not a
            // no-op the guard swallows.
            model.viewModel?.apply(frame(seq: 2, request: request, revision: 2), via: .pump)
            #expect(model.changesOpenRequest == 2)
            #expect(model.workspaceDiffSelectionRequest?.token != firstToken)
        }
    }
}

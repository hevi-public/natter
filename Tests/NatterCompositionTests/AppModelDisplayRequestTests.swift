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

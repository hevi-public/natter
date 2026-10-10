import AppKit
import Foundation
import NatterApprovals
import NatterClient
import NatterComposition
import NatterPersistence
import NatterProtocol
import SwiftUI
import Testing
@testable import NatterApp

/// natter#246 / #187: the chat must lay out inside the column the window leaves
/// it, at the window's floor, in every state that widens the controls row.
///
/// What is measured is the width `ChatView` reports when a column of a given
/// width is offered to it (`sizeThatFits`, the call the layout makes). Above the
/// width offered means the content would spill out of its column, which is what
/// put the chat under the sidebar. `NSHostingView.fittingSize` cannot show this:
/// it reports the IDEAL width, which stays at the one-row width by design.
///
/// Measured on 2026-10-10 (macOS 27, by the same probe): before this change the
/// chat reported 1196 pt for any width below 1200, and up to 1379 pt in
/// push-to-talk with a long folder name and an approval pending.
@MainActor
struct ChatViewWidthTests {
    enum Scenario: String, CaseIterable, CustomTestStringConvertible {
        case openMic = "open mic"
        case holdToTalk = "hold to talk"
        case toggleToTalk = "tap to talk"
        case longFolderName = "a long folder name"
        case approvalPending = "an approval pending"
        case everythingAtOnce = "hold to talk, a long folder name and an approval pending"

        var testDescription: String { rawValue }
        var micMode: MicMode {
            switch self {
            case .holdToTalk, .everythingAtOnce: return .pushToTalk
            case .toggleToTalk: return .toggle
            default: return .open
            }
        }
        var hasLongFolderName: Bool { self == .longFolderName || self == .everythingAtOnce }
        var hasApproval: Bool { self == .approvalPending || self == .everythingAtOnce }
    }

    private static let longFolder =
        "/Users/someone/Projects/a-very-long-project-folder-name-for-the-natter-workspace"

    /// Builds the chat in `scenario` over a throwaway Application Support folder
    /// and hands `body` a function giving the size it reports for a proposal.
    private func withChat(
        _ scenario: Scenario,
        _ body: ((ProposedViewSize) -> CGSize, _ sidebarMinimum: CGFloat) throws -> Void
    ) async throws {
        _ = NSApplication.shared
        let tmp = TempAppSupport()
        // The mic mode is a per-device preference (ADR 0011), read through
        // `effectiveConfig`; seeding the file avoids an engine swap.
        PreferencesStore(fileURL: tmp.locator.preferencesFile)
            .save(AppPreferences(audio: ClientAudioConfig(micMode: scenario.micMode)))
        var config = ChatConfig()
        if scenario.hasLongFolderName { config.workspaceDirectory = Self.longFolder }
        try await tmp.withModel(config: config) { model, _ in
            let viewModel = try #require(model.viewModel)
            let engine = try #require(model.engine)
            if scenario.hasApproval {
                let ask = PermissionAsk(
                    requestID: "1", toolName: "Bash", displayName: "Bash",
                    inputSummary: "Run the test suite and show the last 40 lines of its output",
                    rawArgument: "swift test 2>&1 | tail -40")
                viewModel.apply(
                    ClientViewState(
                        status: .thinking, transcript: [], transcriptRevision: 1, structureRevision: 1,
                        partialText: "", micOpen: false, bargeIn: .full, claudeSessionID: nil,
                        activeModel: nil, pendingApprovals: [ask, ask], pendingSpeechText: nil,
                        seq: 1, emittedAt: Date()),
                    via: .pump)
            }
            let chat = ChatView(viewModel: viewModel, engine: engine).environmentObject(model)
            let sidebar = ConversationSidebarView().environmentObject(model)
            try body(
                { Self.size(of: chat, proposing: $0) },
                Self.size(of: sidebar, proposing: .zero).width)
        }
    }

    /// What `view` reports when `proposal` is offered to it.
    private static func size<V: View>(of view: V, proposing proposal: ProposedViewSize) -> CGSize {
        let box = SizeBox()
        let host = NSHostingView(rootView: ProposalProbe(box: box, proposal: proposal) { view })
        _ = host.fittingSize   // runs the layout, which fills the box
        return box.size
    }

    @Test("a view too wide for its column is reported as too wide, so the checks below cannot pass vacuously")
    func theProbeSeesOverflow() {
        let tooWide = Color.clear.frame(width: 500, height: 20)
        #expect(Self.size(of: tooWide, proposing: ProposedViewSize(width: 300, height: nil)).width == 500)
        #expect(Self.size(of: tooWide, proposing: ProposedViewSize(width: 800, height: nil)).width == 500)
    }

    @Test("the chat lays out inside what the window floor leaves it beside the sidebar, whatever widens the controls row",
          arguments: Scenario.allCases)
    func fitsBesideTheSidebarAtTheFloor(_ scenario: Scenario) async throws {
        try await withChat(scenario) { reported, sidebarMinimum in
            let offered = WindowLayout.minWidth - sidebarMinimum
            #expect(sidebarMinimum > 0, "the sidebar's own minimum was measured")
            #expect(offered >= WindowLayout.chatMinWidth,
                    "the floor leaves \(offered) pt, under the \(WindowLayout.chatMinWidth) pt the chat column declares")
            let width = reported(ProposedViewSize(width: offered, height: nil)).width
            #expect(width <= offered, "needs \(width) pt of the \(offered) pt the floor leaves it")
        }
    }

    @Test("and in the narrowest column its split view will give it, the minimum the detail column declares",
          arguments: Scenario.allCases)
    func fitsItsDeclaredMinimum(_ scenario: Scenario) async throws {
        try await withChat(scenario) { reported, _ in
            let offered = WindowLayout.chatMinWidth
            let width = reported(ProposedViewSize(width: offered, height: nil)).width
            #expect(width <= offered, "needs \(width) pt of the \(offered) pt its column declares as its minimum")
        }
    }
}

private final class SizeBox: @unchecked Sendable {
    var size = CGSize.zero
}

/// Asks its one child for its size under `proposal`, whatever the host offers.
private struct ProposalProbe: Layout {
    let box: SizeBox
    let proposal: ProposedViewSize

    func sizeThatFits(proposal _: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        box.size = child.sizeThatFits(proposal)
        return box.size
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

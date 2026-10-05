import AppKit
import NatterCanvas
import NatterClient
import NatterProtocol
import SwiftUI

/// The Display window (the Changes window until natter#206 phase B,
/// 2026-10-03; ADR 0017's amendment by ADR 0019): the selected conversation's
/// file changes as diffs — the working tree's, and each edit call's
/// (natter#190's display channel, first slice; ADR 0017) — and one tab per
/// canvas panel the agent showed (ADR 0019 item 5).
///
/// Its own window rather than a pane, as #190 decided: it can sit on another
/// monitor, it does not cramp the chat, and nothing tall and variable-height
/// goes into the transcript that `INV-LAYOUT-loop` watches. The scene id
/// stays `changes`, so every `openWindow` call site is unchanged; only the
/// title the user sees is "Display".
enum ChangesWindow {
    static let id = "changes"
    static let title = "Display"
}

/// Follows the app's selected conversation: the window shows whichever
/// conversation the main window has selected, the way the detail pane does.
///
/// Tabs (ADR 0017, amended 2026-09-28). **Workspace** is the working
/// tree's `git diff`, and the default, because it is the only view that
/// catches a change made through Bash. **Agent edits** is the per-call list of
/// Edit/MultiEdit/Write inputs, which can be looked at before an approval is
/// answered, when the working tree does not have the change yet. Since
/// natter#206 phase B, one more tab per canvas panel, titled with the
/// agent's plain-text title.
struct ChangesWindowRoot: View {
    enum Tab: Hashable {
        case workspace
        case agentEdits
        case canvas(PanelID)
    }

    @EnvironmentObject var model: AppModel
    @State private var tab: Tab = .workspace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        DisplayWindowContent(tab: $tab, canvasPanels: model.canvasPanels)
            .frame(minWidth: 640, minHeight: 360)
            .onAppear {
                model.changesWindowVisible = true
                model.workspaceChanges.refreshNow()
                // natter#206 phase B: an appearance change while the window
                // was closed reaches the canvas panels when it reopens.
                model.applyCanvasTheme()
            }
            // Here rather than on a canvas tab, so a change while another
            // tab is selected still re-themes every panel.
            .onChange(of: colorScheme) { model.applyCanvasTheme() }
            .onDisappear { model.changesWindowVisible = false }
            // An explicit agent `show_diff` always switches to Workspace — the
            // only tab that request means anything on (ADR 0018, natter#202
            // phase B).
            .onChange(of: model.workspaceDiffSelectionRequest) { _, newValue in
                guard newValue != nil else { return }
                tab = .workspace
            }
            // A `show` selects its panel's tab (natter#206 phase B).
            .onChange(of: model.canvasSelectionRequest) { _, newValue in
                guard let newValue else { return }
                tab = .canvas(newValue.panel)
            }
            .onAppear {
                if let request = model.canvasSelectionRequest { tab = .canvas(request.panel) }
            }
    }
}

/// The toolbar and the selected tab. Observes the canvas store itself, so a
/// panel opening, closing or changing title redraws the tabs.
private struct DisplayWindowContent: View {
    @Binding var tab: ChangesWindowRoot.Tab
    @ObservedObject var canvasPanels: CanvasPanels
    @EnvironmentObject var model: AppModel

    /// The selected tab, or Workspace when its canvas panel has closed.
    private var shownTab: ChangesWindowRoot.Tab {
        if case .canvas(let id) = tab, !canvasPanels.panels.contains(where: { $0.id == id }) { return .workspace }
        return tab
    }

    var body: some View {
        VStack(spacing: 0) {
            ChangesToolbar(tab: Binding(get: { shownTab }, set: { tab = $0 }),
                           canvasPanels: canvasPanels.panels, workspace: model.workspaceChanges)
            Divider()
            Group {
                switch shownTab {
                case .workspace:
                    WorkspaceCanvasView(workspace: model.workspaceChanges, panel: model.workspaceDiffPanel)
                case .agentEdits:
                    if let viewModel = model.viewModel {
                        AgentEditsCanvasView(viewModel: viewModel, panel: model.agentEditsPanel)
                    } else {
                        ContentUnavailableView(
                            "No Conversation", systemImage: "doc.text.magnifyingglass",
                            description: Text("Select a conversation to see the changes its agent made."))
                    }
                case .canvas(let id):
                    if let panel = canvasPanels.panels.first(where: { $0.id == id }) {
                        CanvasPanelView(panel: panel, canvasPanels: canvasPanels)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ChangesToolbar: View {
    @Binding var tab: ChangesWindowRoot.Tab
    let canvasPanels: [CanvasPanelState]
    @ObservedObject var workspace: WorkspaceChanges
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Picker("View", selection: $tab) {
                Text("Workspace").tag(ChangesWindowRoot.Tab.workspace)
                Text("Agent edits").tag(ChangesWindowRoot.Tab.agentEdits)
                // The agent's title, as plain text: never markdown, never attributed.
                ForEach(canvasPanels) { panel in
                    Text(verbatim: panel.title).lineLimit(1).tag(ChangesWindowRoot.Tab.canvas(panel.id))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if tab == .workspace, let directory = workspace.directory {
                Text((directory as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(directory)
            }
            Spacer()
            Toggle("Open automatically", isOn: Binding(
                get: { model.preferences.openChangesAutomatically },
                set: { model.setOpenChangesAutomatically($0) }))
                .toggleStyle(.checkbox)
                .help("Open this window by itself when the workspace changes during a conversation")
            Button {
                workspace.refreshNow()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh the workspace diff")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

/// One canvas tab: the panel's web view, with a fixed native message over it
/// when the panel failed or its content was elided. The message is never the
/// page's own (INV-CANVAS-status-never-speaks-or-approves).
private struct CanvasPanelView: View {
    let panel: CanvasPanelState
    let canvasPanels: CanvasPanels

    var body: some View {
        ZStack {
            if !panel.isElided, panel.hasView, let view = canvasPanels.view(for: panel.id) {
                CanvasWebViewHost(view: view)
            }
            if panel.isElided {
                ContentUnavailableView(
                    "Not Available", systemImage: "clock.arrow.circlepath",
                    description: Text(verbatim: CanvasPanels.unavailableText))
            } else if let text = panel.phase.nativeText {
                ContentUnavailableView(
                    "Couldn't Render", systemImage: "exclamationmark.triangle", description: Text(verbatim: text))
            } else if panel.phase == .loading {
                ProgressView()
            }
        }
    }
}

/// Hosts a panel's web view. The view is the panel's own and outlives this
/// representable: it is created and closed by `CanvasPanels`.
private struct CanvasWebViewHost: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// The canvas tab an agent `show` selects (natter#206 phase B):
/// `AppModel.canvasSelectionRequest`. `token` makes a repeat `show` of the
/// same panel a new event, the same reason as `WorkspaceDiffSelectionRequest`.
struct CanvasSelectionRequest: Equatable {
    let panel: PanelID
    let token: Int
}

/// An explicit "show this in the workspace diff" request from the agent
/// (ADR 0018, natter#202 phase B) — `AppModel.workspaceDiffSelectionRequest`.
/// `path` nil means "the whole workspace", the same as `DisplayCommand
/// .showDiff(path: nil)`. `token` is not the path: two requests for the
/// SAME path are still two distinct events (a repeated open, or the same
/// file after a refresh), and an `Equatable` value that compares equal does
/// not by itself re-fire a SwiftUI `onChange`.
///
/// `lines` (natter#204) is a presentation step's new-file range, to
/// highlight and scroll to in `path`'s diff; nil shows the file plain.
///
/// *natter#214, 2026-10-03:* the request now only switches the window to
/// the Workspace tab. Selecting, highlighting and scrolling are the `diff`
/// template's, reached through `AppModel.workspaceDiffPanel.step` with the
/// same path and range.
struct WorkspaceDiffSelectionRequest: Equatable {
    let path: String?
    var lines: ClosedRange<Int>? = nil
    let token: Int
}

/// The Workspace tab: the working tree's diff, rendered by the `diff`
/// template (natter#214, 2026-10-03; until then `WorkspaceDiffView`, over
/// DiffViewKit's SwiftUI `DiffView`). What git could not give, or an empty
/// diff, is a native message: that is window chrome, not content.
private struct WorkspaceCanvasView: View {
    @ObservedObject var workspace: WorkspaceChanges
    let panel: DiffCanvasPanel

    var body: some View {
        switch workspace.state {
        case .idle:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notARepository:
            ContentUnavailableView(
                "Not a Git Repository", systemImage: "folder.badge.questionmark",
                description: Text("The workspace diff needs git. Edits the agent makes through its edit tools still appear under Agent edits."))
        case .failed(let message):
            ContentUnavailableView(
                "Couldn't Read the Workspace", systemImage: "exclamationmark.triangle",
                description: Text(message))
        case .loaded(let files) where files.isEmpty:
            ContentUnavailableView(
                "No Uncommitted Changes", systemImage: "checkmark.circle",
                description: Text("The workspace matches its last commit."))
        case .loaded:
            DiffCanvasView(panel: panel)
        }
    }
}

/// The Agent edits tab: each Edit/MultiEdit/Write call's input as a diff,
/// newest first, through the same template since natter#214 (until then
/// `ChangesView`). It can be looked at before an approval is answered, when
/// the working tree does not have the change yet (ADR 0017).
private struct AgentEditsCanvasView: View {
    @ObservedObject var viewModel: ConversationViewModel
    let panel: DiffCanvasPanel

    var body: some View {
        if viewModel.fileEdits.isEmpty {
            ContentUnavailableView(
                "No Edit Calls Yet", systemImage: "doc.text.magnifyingglass",
                description: Text("Edits the agent makes with its Edit and Write tools appear here, before they run. Changes made through shell commands show under Workspace."))
        } else {
            DiffCanvasView(panel: panel)
        }
    }
}

/// A diff panel's web view, with a fixed native message over it while it
/// loads or when it failed. The message is never the page's own
/// (INV-CANVAS-status-never-speaks-or-approves). Appearing is what makes the
/// web view (`DiffCanvasPanel.activate`).
private struct DiffCanvasView: View {
    @ObservedObject var panel: DiffCanvasPanel

    var body: some View {
        ZStack {
            if panel.hasView, let view = panel.view {
                CanvasWebViewHost(view: view)
            }
            if let text = panel.phase.nativeText {
                ContentUnavailableView(
                    "Couldn't Render", systemImage: "exclamationmark.triangle", description: Text(verbatim: text))
            } else if panel.phase == .loading {
                ProgressView()
            }
        }
        .onAppear { panel.activate() }
    }
}

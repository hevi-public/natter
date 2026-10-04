import AppKit
import NatterCanvas
import NatterClient
import NatterProtocol
import SwiftUI

/// The Display window (the Changes window until natter#206 phase B,
/// 2026-10-03; ADR 0017's amendment by ADR 0019): the selected conversation's
/// file changes as diffs — the working tree's, and each edit call's
/// (natter#190's display channel, first slice; ADR 0017) — and one row per
/// canvas panel the agent showed (ADR 0019 item 5; a list since natter#228,
/// a segmented control before it).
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
/// Sections (ADR 0017, amended 2026-09-28; the list is natter#228).
/// **Workspace** is the working tree's `git diff`, and the default, because it
/// is the only view that catches a change made through Bash. **Agent edits**
/// is the per-call list of Edit/MultiEdit/Write inputs, which can be looked at
/// before an approval is answered, when the working tree does not have the
/// change yet. Both are pinned at the top of the sidebar. Below them, one row
/// per canvas panel the agent showed, titled with the agent's plain-text
/// title, then a collapsed **Archived** section.
///
/// *natter#228, 2026-10-03:* a sidebar list rather than the segmented control
/// natter#206 phase B shipped. A segmented control divides a fixed width
/// between its segments, so eight panels made eight unreadable slivers and a
/// ninth would have made nine; a list scales down one axis the window already
/// has, and it has somewhere to put a row's icon, its time and its per-row
/// actions.
struct ChangesWindowRoot: View {
    /// One row of the sidebar list. Named `Row` rather than natter#206 phase
    /// B's `Tab`, because natter#228 made the tabs a list.
    enum Row: Hashable {
        case workspace
        case agentEdits
        case canvas(PanelID)
    }

    @EnvironmentObject var model: AppModel
    @State private var row: Row = .workspace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        DisplayWindowContent(row: $row, canvasPanels: model.canvasPanels)
            .frame(minWidth: 640, minHeight: 360)
            .onAppear {
                model.changesWindowVisible = true
                model.workspaceChanges.refreshNow()
                // natter#206 phase B: an appearance change while the window
                // was closed reaches the canvas panels when it reopens.
                model.applyCanvasTheme()
            }
            // Here rather than on a canvas row, so a change while another
            // row is selected still re-themes every panel.
            .onChange(of: colorScheme) { model.applyCanvasTheme() }
            .onDisappear { model.changesWindowVisible = false }
            // An explicit agent `show_diff` always switches to Workspace — the
            // only row that request means anything on (ADR 0018, natter#202
            // phase B).
            .onChange(of: model.workspaceDiffSelectionRequest) { _, newValue in
                guard newValue != nil else { return }
                row = .workspace
            }
            // A `show` selects its panel's row (natter#206 phase B; a tab
            // until natter#228 made the list).
            .onChange(of: model.canvasSelectionRequest) { _, newValue in
                guard let newValue else { return }
                row = .canvas(newValue.panel)
            }
            .onAppear {
                if let request = model.canvasSelectionRequest { row = .canvas(request.panel) }
            }
    }
}

/// The sidebar and the selected view. Observes the canvas store itself, so a
/// panel opening, closing, archiving or changing title redraws the list.
///
/// `HSplitView` plus a `.sidebar` `List` rather than a `NavigationSplitView`:
/// no new window chrome (natter#228 item 4 is trying to remove some), and the
/// sidebar is draggable like the panes beside it.
private struct DisplayWindowContent: View {
    @Binding var row: ChangesWindowRoot.Row
    @ObservedObject var canvasPanels: CanvasPanels
    @EnvironmentObject var model: AppModel

    /// The selected row, or Workspace once its canvas panel is gone for good.
    /// An archived panel is still a row, so archiving the selected panel keeps
    /// the selection and shows the archived placeholder (natter#228).
    private var shownRow: ChangesWindowRoot.Row {
        if case .canvas(let id) = row,
           !canvasPanels.panels.contains(where: { $0.id == id }),
           !canvasPanels.archived.contains(where: { $0.id == id }) { return .workspace }
        return row
    }

    var body: some View {
        HSplitView {
            DisplaySidebar(row: Binding(get: { shownRow }, set: { row = $0 }), canvasPanels: canvasPanels)
                .frame(minWidth: 170, idealWidth: 210, maxWidth: 300)
            VStack(spacing: 0) {
                DisplayDetailBar(row: shownRow, canvasPanels: canvasPanels, workspace: model.workspaceChanges)
                Divider()
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch shownRow {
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
            } else if let panel = canvasPanels.archived.first(where: { $0.id == id }) {
                ArchivedPanelView(panel: panel, canvasPanels: canvasPanels)
            }
        }
    }
}

/// The list that replaced natter#206 phase B's segmented control
/// (natter#228): Workspace and Agent edits pinned at the top, then the live
/// canvas panels most recently shown first, then a collapsed Archived section.
private struct DisplaySidebar: View {
    @Binding var row: ChangesWindowRoot.Row
    @ObservedObject var canvasPanels: CanvasPanels
    /// Collapsed to start with: the archive is where panels go to be out of
    /// the way, so it does not push the live ones down.
    @State private var archivedExpanded = false

    var body: some View {
        // Optional on purpose: a `List`'s single selection is a
        // `Binding<Value?>`, and clicking away from a row must not clear what
        // the detail side is showing.
        let selection = Binding<ChangesWindowRoot.Row?>(
            get: { row }, set: { if let new = $0 { row = new } })
        List(selection: selection) {
            Section {
                Label("Workspace", systemImage: "folder")
                    .tag(ChangesWindowRoot.Row.workspace)
                Label("Agent edits", systemImage: "square.and.pencil")
                    .tag(ChangesWindowRoot.Row.agentEdits)
            }
            let live = canvasPanels.newestFirst
            if !live.isEmpty {
                Section("Panels") {
                    ForEach(live) { panel in
                        CanvasPanelRow(panel: panel)
                            .tag(ChangesWindowRoot.Row.canvas(panel.id))
                            .contextMenu {
                                Button("Archive") { canvasPanels.archive(panel.id) }
                                Button("Close") { canvasPanels.close(panel.id) }
                            }
                    }
                }
            }
            if !canvasPanels.archived.isEmpty {
                Section("Archived", isExpanded: $archivedExpanded) {
                    ForEach(canvasPanels.archived) { panel in
                        CanvasPanelRow(panel: panel)
                            .tag(ChangesWindowRoot.Row.canvas(panel.id))
                            .contextMenu {
                                Button("Unarchive") { canvasPanels.unarchive(panel.id) }
                                Button("Close") { canvasPanels.close(panel.id) }
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

/// One canvas panel's row: its template's icon, the agent's title as plain
/// text, and when it was last shown. Never the page's own words
/// (INV-CANVAS-status-never-speaks-or-approves) and never markdown.
private struct CanvasPanelRow: View {
    let panel: CanvasPanelState

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: panel.template.symbolName)
                .foregroundStyle(.secondary)
                .frame(width: 15)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: panel.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(panel.shownAt, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 1)
        .help(Text(verbatim: panel.title))
    }
}

/// The selected view's own strip: what it is on the left, what can be done to
/// it on the right. It replaces the segmented control's row (natter#228) and
/// keeps that row's two window-wide controls.
private struct DisplayDetailBar: View {
    let row: ChangesWindowRoot.Row
    @ObservedObject var canvasPanels: CanvasPanels
    @ObservedObject var workspace: WorkspaceChanges
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            label
            Spacer(minLength: 10)
            if case .canvas(let id) = row { panelActions(for: id) }
            Toggle("Open automatically", isOn: Binding(
                get: { model.preferences.openChangesAutomatically },
                set: { model.setOpenChangesAutomatically($0) }))
                .toggleStyle(.checkbox)
                .help("Open this window by itself when the workspace changes during a conversation")
            if row == .workspace {
                Button {
                    workspace.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh the workspace diff")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var label: some View {
        switch row {
        case .workspace:
            if let directory = workspace.directory {
                Text((directory as NSString).abbreviatingWithTildeInPath)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(directory)
            } else {
                Text("Workspace").font(.callout).foregroundStyle(.secondary)
            }
        case .agentEdits:
            Text("Agent edits").font(.callout).foregroundStyle(.secondary)
        case .canvas(let id):
            // The agent's title, verbatim plain text, as the row shows it.
            if let panel = canvasPanels.panels.first(where: { $0.id == id })
                ?? canvasPanels.archived.first(where: { $0.id == id }) {
                Text(verbatim: panel.title)
                    .font(.callout)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    /// Close and archive are on the row's context menu too; they are here as
    /// well because a context menu is not discoverable (natter#228).
    @ViewBuilder
    private func panelActions(for id: PanelID) -> some View {
        if canvasPanels.panels.contains(where: { $0.id == id }) {
            Button("Archive") { canvasPanels.archive(id) }
                .help("Put this panel away for the rest of the session, keeping its content")
        } else if canvasPanels.archived.contains(where: { $0.id == id }) {
            Button("Unarchive") { canvasPanels.unarchive(id) }
                .help("Show this panel's content again")
        }
        Button("Close") { canvasPanels.close(id) }
            .help("Close this panel and stop its web content process")
    }
}

/// An archived panel (natter#228): its data is kept, its web view is not, so
/// there is nothing to show until it is unarchived.
private struct ArchivedPanelView: View {
    let panel: CanvasPanelState
    let canvasPanels: CanvasPanels

    var body: some View {
        ContentUnavailableView {
            Label("Archived", systemImage: "archivebox")
        } description: {
            if panel.isElided {
                Text(verbatim: CanvasPanels.unavailableText)
            } else {
                Text("This panel's content is kept, but its web view was closed. Unarchive it to see it again.")
            }
        } actions: {
            // Offered for an elided panel too: unarchiving puts it back among
            // the live panels, where its row says the same thing.
            Button("Unarchive") { canvasPanels.unarchive(panel.id) }
        }
    }
}

/// The icon a panel's row shows for its template. A dictionary with a
/// fallback, deliberately not an exhaustive `switch`: a new template is meant
/// to be kit files plus one registry entry (ADR 0019 item 3), and a `switch`
/// here would stop this module compiling until someone came back to it.
extension CanvasTemplateName {
    var symbolName: String { Self.symbolNames[self] ?? "square.on.square" }

    private static let symbolNames: [CanvasTemplateName: String] = [
        .markdown: "doc.richtext", .diff: "plusminus", .code: "chevron.left.forwardslash.chevron.right",
        .graph: "point.3.connected.trianglepath.dotted", .chart: "chart.xyaxis.line", .timeline: "calendar.day.timeline.left",
    ]
}

/// One canvas panel: its web view, with a fixed native message over it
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

/// The canvas panel an agent `show` selects (natter#206 phase B):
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

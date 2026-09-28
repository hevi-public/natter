import AppKit
import DiffViewKit
import NatterClient
import NatterProtocol
import SwiftUI

/// The Changes window: the selected conversation's file changes as diffs —
/// the working tree's, and each edit call's (natter#190's display channel,
/// first slice; ADR 0017).
///
/// Its own window rather than a pane, as #190 decided: it can sit on another
/// monitor, it does not cramp the chat, and nothing tall and variable-height
/// goes into the transcript that `INV-LAYOUT-loop` watches.
enum ChangesWindow {
    static let id = "changes"
}

/// Follows the app's selected conversation: the window shows whichever
/// conversation the main window has selected, the way the detail pane does.
///
/// Two tabs (ADR 0017, amended 2026-09-28). **Workspace** is the working
/// tree's `git diff`, and the default, because it is the only view that
/// catches a change made through Bash. **Agent edits** is the per-call list of
/// Edit/MultiEdit/Write inputs, which can be looked at before an approval is
/// answered, when the working tree does not have the change yet.
struct ChangesWindowRoot: View {
    enum Tab: String, CaseIterable, Identifiable {
        case workspace = "Workspace"
        case agentEdits = "Agent edits"
        var id: Self { self }
    }

    @EnvironmentObject var model: AppModel
    @State private var tab: Tab = .workspace

    var body: some View {
        VStack(spacing: 0) {
            ChangesToolbar(tab: $tab, workspace: model.workspaceChanges)
            Divider()
            Group {
                switch tab {
                case .workspace:
                    WorkspaceDiffView(
                        workspace: model.workspaceChanges,
                        selectionRequest: model.workspaceDiffSelectionRequest)
                case .agentEdits:
                    if let viewModel = model.viewModel {
                        ChangesView(viewModel: viewModel)
                            .id(model.selectedConversationID)
                    } else {
                        ContentUnavailableView(
                            "No Conversation", systemImage: "doc.text.magnifyingglass",
                            description: Text("Select a conversation to see the changes its agent made."))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 640, minHeight: 360)
        .onAppear {
            model.changesWindowVisible = true
            model.workspaceChanges.refreshNow()
        }
        .onDisappear { model.changesWindowVisible = false }
        // An explicit agent `show_diff` always switches to Workspace — the
        // only tab that request means anything on (ADR 0018, natter#202
        // phase B).
        .onChange(of: model.workspaceDiffSelectionRequest) { _, newValue in
            guard newValue != nil else { return }
            tab = .workspace
        }
    }
}

private struct ChangesToolbar: View {
    @Binding var tab: ChangesWindowRoot.Tab
    @ObservedObject var workspace: WorkspaceChanges
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Picker("View", selection: $tab) {
                ForEach(ChangesWindowRoot.Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if let directory = workspace.directory {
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
struct WorkspaceDiffSelectionRequest: Equatable {
    let path: String?
    var lines: ClosedRange<Int>? = nil
    let token: Int
}

/// The working tree's diff: changed files on the left, the selected one's
/// hunks on the right, with real file line numbers.
struct WorkspaceDiffView: View {
    @ObservedObject var workspace: WorkspaceChanges
    /// An agent display request to select/scroll to, if any (ADR 0018,
    /// natter#202 phase B). nil (the default) is the pre-natter#202 shape:
    /// no external selection, just the click-driven `pinnedPath` below.
    var selectionRequest: WorkspaceDiffSelectionRequest? = nil
    /// nil follows the first file; a click pins one, until it disappears
    /// from the diff (committed or reverted).
    @State private var pinnedPath: String?
    /// The token of the last `selectionRequest` applied. A request that
    /// arrives while the diff is still loading, empty, or before this view
    /// existed at all (the window opening for it) is applied when the loaded
    /// list first appears — until natter#204 the only hook was an `onChange`
    /// inside the loaded state, and such a request was lost.
    @State private var appliedToken: Int?
    /// The range the last request asked to highlight, and in which file.
    @State private var highlight: Highlight?

    private struct Highlight: Equatable {
        let path: String
        let lines: ClosedRange<Int>
    }

    private var selected: FileDiff? {
        let files = workspace.files
        return files.first { $0.path == pinnedPath } ?? files.first
    }

    /// Selects and scrolls to what `request` names, once per request.
    private func apply(
        _ request: WorkspaceDiffSelectionRequest?, files: [FileDiff], proxy: ScrollViewProxy
    ) {
        guard let request, request.token != appliedToken else { return }
        appliedToken = request.token
        pinnedPath = request.path
        highlight = request.path.flatMap { path in request.lines.map { Highlight(path: path, lines: $0) } }
        if let path = request.path, files.contains(where: { $0.path == path }) {
            withAnimation { proxy.scrollTo(path, anchor: .center) }
        }
    }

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
        case .loaded(let files):
            ScrollViewReader { proxy in
                HSplitView {
                    List(selection: Binding(
                        get: { selected?.path },
                        set: { pinnedPath = $0 })
                    ) {
                        ForEach(files) { file in
                            WorkspaceFileRow(file: file).tag(file.path).id(file.path)
                        }
                    }
                    .frame(minWidth: 200, idealWidth: 260, maxWidth: 380)
                    Group {
                        if let file = selected {
                            VStack(alignment: .leading, spacing: 0) {
                                WorkspaceFileHeader(file: file, directory: workspace.directory)
                                Divider()
                                if file.status == .binary {
                                    ContentUnavailableView(
                                        "Binary File", systemImage: "doc",
                                        description: Text("There is no text diff to show."))
                                } else {
                                    DiffView(
                                        hunks: file.hunks,
                                        highlight: highlight?.path == file.path ? highlight?.lines : nil)
                                }
                            }
                        } else {
                            Color.clear
                        }
                    }
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                }
                // ADR 0018, natter#202 phase B: an agent `show_diff(path:)`
                // selects and scrolls to that file; `path: nil` clears the
                // pin (follow the newest, today's `selected` fallback) —
                // either way, a path this diff does not have is simply not
                // found and `selected` falls back to the first file rather
                // than crashing or showing nothing. A `present` step's
                // `lines` (natter#204) are highlighted in that file's diff.
                // `onAppear` applies a request that arrived before the list
                // was showing; `apply` skips one already applied.
                .onAppear { apply(selectionRequest, files: files, proxy: proxy) }
                .onChange(of: selectionRequest) { _, newValue in
                    apply(newValue, files: files, proxy: proxy)
                }
            }
        }
    }
}

private struct WorkspaceFileRow: View {
    let file: FileDiff

    var body: some View {
        let lines = file.lines
        VStack(alignment: .leading, spacing: 2) {
            Text(file.fileName).lineLimit(1)
            HStack(spacing: 6) {
                Text(file.status.label).foregroundStyle(.secondary)
                if !lines.isEmpty {
                    Text("+\(lines.addedCount)").foregroundStyle(.green)
                    Text("−\(lines.removedCount)").foregroundStyle(.red)
                }
                if !file.directory.isEmpty {
                    Text(file.directory)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .font(.caption.monospacedDigit())
        }
        .padding(.vertical, 2)
    }
}

private struct WorkspaceFileHeader: View {
    let file: FileDiff
    let directory: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(file.fileName).font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .textSelection(.enabled)
            }
            Spacer()
            if let url {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("Reveal in Finder")
            }
        }
        .padding(10)
    }

    private var subtitle: String {
        if case .renamed(let from) = file.status { return "\(from) → \(file.path)" }
        return file.path
    }

    private var url: URL? {
        guard let directory, file.status != .deleted else { return nil }
        return URL(fileURLWithPath: directory).appendingPathComponent(file.path)
    }
}

extension FileDiff.Status {
    var label: String {
        switch self {
        case .modified: return "Modified"
        case .added: return "Added"
        case .deleted: return "Deleted"
        case .renamed: return "Renamed"
        case .untracked: return "New"
        case .binary: return "Binary"
        }
    }
}

struct ChangesView: View {
    @ObservedObject var viewModel: ConversationViewModel
    /// nil means "follow the newest": a new edit arriving moves the view to it.
    /// Picking a row pins that row until "Latest" is pressed.
    @State private var pinnedID: FileEdit.ID?

    private var selectedID: FileEdit.ID? { pinnedID ?? viewModel.fileEdits.last?.id }
    private var selected: FileEdit? {
        guard let selectedID else { return nil }
        return viewModel.fileEdits.first { $0.id == selectedID }
    }

    var body: some View {
        if viewModel.fileEdits.isEmpty {
            ContentUnavailableView(
                "No Edit Calls Yet", systemImage: "doc.text.magnifyingglass",
                description: Text("Edits the agent makes with its Edit and Write tools appear here, before they run. Changes made through shell commands show under Workspace."))
        } else {
            HSplitView {
                list
                    .frame(minWidth: 200, idealWidth: 240, maxWidth: 360)
                detail
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var list: some View {
        List(selection: Binding(
            get: { selectedID },
            set: { pinnedID = $0 })
        ) {
            // Newest first: the one that just arrived is the one being talked about.
            ForEach(viewModel.fileEdits.reversed()) { edit in
                ChangeRow(edit: edit).tag(edit.id)
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let edit = selected {
            VStack(alignment: .leading, spacing: 0) {
                ChangeHeader(
                    edit: edit, following: pinnedID == nil,
                    onFollowLatest: { pinnedID = nil })
                Divider()
                DiffView(hunks: ChangeHunks.hunks(for: edit))
            }
        } else {
            Color.clear
        }
    }
}

private struct ChangeRow: View {
    let edit: FileEdit

    var body: some View {
        let lines = ChangeHunks.hunks(for: edit).flatMap(\.lines)
        VStack(alignment: .leading, spacing: 2) {
            Text(edit.fileName)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(edit.kind == .write ? "Write" : edit.toolName)
                    .foregroundStyle(.secondary)
                Text("+\(lines.addedCount)").foregroundStyle(.green)
                Text("−\(lines.removedCount)").foregroundStyle(.red)
            }
            .font(.caption.monospacedDigit())
        }
        .padding(.vertical, 2)
    }
}

private struct ChangeHeader: View {
    let edit: FileEdit
    let following: Bool
    let onFollowLatest: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(edit.fileName).font(.headline)
                Text(edit.filePath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .textSelection(.enabled)
            }
            Spacer()
            if !following {
                Button("Latest", action: onFollowLatest)
                    .help("Follow the newest change as it arrives")
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: edit.filePath)])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Reveal in Finder")
        }
        .padding(10)
    }
}

/// `FileEdit` → `DiffHunk`s. The app's mapping, so `DiffViewKit` never sees a
/// wire type.
enum ChangeHunks {
    static func hunks(for edit: FileEdit) -> [DiffHunk] {
        let count = edit.replacements.count
        return edit.replacements.enumerated().map { index, replacement in
            DiffHunk(
                id: index,
                title: title(edit: edit, replacement: replacement, index: index, count: count),
                lines: LineDiff.lines(old: replacement.oldText, new: replacement.newText))
        }
    }

    /// The tool input carries a snippet, not the file, so the numbers in the
    /// gutter count from the snippet's first line — said here so they are not
    /// read as file line numbers.
    private static func title(
        edit: FileEdit, replacement: FileEdit.Replacement, index: Int, count: Int
    ) -> String? {
        switch edit.kind {
        case .write:
            return "Whole file — new contents"
        case .edit:
            var parts: [String] = []
            if count > 1 { parts.append("Replacement \(index + 1) of \(count)") }
            if replacement.replaceAll { parts.append("every occurrence") }
            parts.append("lines numbered from the start of the snippet")
            return parts.joined(separator: " · ")
        }
    }
}

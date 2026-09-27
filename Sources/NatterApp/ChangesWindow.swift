import AppKit
import DiffViewKit
import NatterClient
import NatterProtocol
import SwiftUI

/// The Changes window: every file change the agent asked for in the selected
/// conversation, with the selected one rendered as a diff (natter#190's
/// display channel, first slice; ADR 0017).
///
/// Its own window rather than a pane, as #190 decided: it can sit on another
/// monitor, it does not cramp the chat, and nothing tall and variable-height
/// goes into the transcript that `INV-LAYOUT-loop` watches.
enum ChangesWindow {
    static let id = "changes"
}

/// Follows the app's selected conversation: the window shows whichever
/// conversation the main window has selected, the way the detail pane does.
struct ChangesWindowRoot: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if let viewModel = model.viewModel {
                ChangesView(viewModel: viewModel)
                    .id(model.selectedConversationID)
            } else {
                ContentUnavailableView(
                    "No Conversation", systemImage: "doc.text.magnifyingglass",
                    description: Text("Select a conversation to see the changes its agent made."))
            }
        }
        .frame(minWidth: 640, minHeight: 360)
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
                "No Changes Yet", systemImage: "doc.text.magnifyingglass",
                description: Text("File edits the agent makes in this conversation appear here."))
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

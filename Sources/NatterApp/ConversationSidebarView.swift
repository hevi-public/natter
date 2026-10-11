import SwiftUI
import NatterProtocol
import NatterStyle

// ConversationSidebarView + ConversationRow (plan §3 PR 7.3 — moved verbatim
// from ChatView.swift: both were already their own independent views).
//
// Since ADR 0022, iteration 2b (2026-10-11): the context menu's symbols are
// registry concepts, New Chat has a tooltip, and a row has no icon of its own
// (the same glyph on every row said nothing and cost the title about 40 pt of
// a 240 pt column). The list's selection pill and material are the system's.

/// The `NavigationSplitView` sidebar: list of conversations, newest-updated
/// first, with a toolbar button to start a new chat and a context menu to
/// rename or delete one. Selection drives `AppModel`, which swaps the live
/// engine.
struct ConversationSidebarView: View {
    @EnvironmentObject private var model: AppModel

    /// The row currently being renamed, if any, and the text being typed
    /// into it. One draft for the whole list — only one row edits at a time.
    @State private var renamingID: UUID?
    @State private var draftName = ""
    @FocusState private var nameFieldFocused: Bool

    /// The row a Delete gesture is waiting on confirmation for. One slot for
    /// the whole list (same reasoning as `draftName`) — and the dialog hangs
    /// off the List, not the rows, so there is one of it rather than one per
    /// conversation.
    @State private var pendingDeletion: Conversation?

    private var selection: Binding<UUID?> {
        Binding(
            get: { model.selectedConversationID },
            set: { model.select($0) }
        )
    }

    private var deletionConfirmationShown: Binding<Bool> {
        Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        )
    }

    var body: some View {
        List(selection: selection) {
            ForEach(model.sortedConversations) { conversation in
                ConversationRow(
                    conversation: conversation,
                    isRenaming: renamingID == conversation.id,
                    isTitling: model.isTitling(conversation.id),
                    draftName: $draftName,
                    focused: $nameFieldFocused,
                    onCommit: commitRename,
                    onCancel: cancelRename
                )
                    .tag(conversation.id)
                    .contextMenu {
                        Button { beginRename(conversation) } label: {
                            Label("Rename", concept: .rename)
                        }
                        // force: this is the one gesture allowed to replace a
                        // name the user typed — they just asked for it.
                        Button {
                            model.regenerateTitle(conversation.id, force: true)
                        } label: {
                            Label("Name Automatically", concept: .nameAutomatically)
                        }
                        .disabled(conversation.titlingSlice == nil)
                        Button(role: .destructive) {
                            pendingDeletion = conversation
                        } label: {
                            Label("Delete", concept: .delete)
                        }
                    }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Conversations")
        .confirmationDialog(
            deletionTitle,
            isPresented: deletionConfirmationShown,
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { conversation in
            Button("Delete", role: .destructive) { confirmDeletion(conversation) }
            Button("Cancel", role: .cancel) {}
        } message: { conversation in
            Text(deletionMessage(for: conversation))
        }
        .onChange(of: nameFieldFocused) { _, focused in
            model.isRenamingChat = focused
            if !focused { commitRename() }   // click-away commits, Finder-style
        }
        .onDisappear {
            // Never leave the flag stuck true — it gates the talk key. Guarded
            // so this can't clear the in-chat header's claim on the same flag.
            if renamingID != nil { cancelRename() }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.newConversation()
                } label: {
                    Label("New Chat", systemImage: "square.and.pencil")
                }
                .buttonStyle(.glassProminent)
                .help("New chat")
            }
        }
        .frame(minWidth: 240)
    }

    private func beginRename(_ conversation: Conversation) {
        commitRename()   // a rename in flight on another row lands first
        draftName = conversation.title
        renamingID = conversation.id
        // Focus one runloop turn later: set in the same update pass that
        // creates the field, SwiftUI drops it inside a List.
        Task { @MainActor in nameFieldFocused = true }
    }

    private func commitRename() {
        guard let id = renamingID else { return }
        renamingID = nil
        nameFieldFocused = false
        model.isRenamingChat = false
        model.rename(id, to: draftName)
    }

    private func cancelRename() {
        renamingID = nil
        nameFieldFocused = false
        model.isRenamingChat = false
    }

    // MARK: - Delete

    /// Read outside the dialog's `presenting:` closure, so it has to tolerate
    /// a nil pending row — SwiftUI evaluates the modifier on every update,
    /// dialog shown or not. `displayTitle` keeps an unnamed chat from reading
    /// as an empty pair of quotes.
    private var deletionTitle: String {
        guard let conversation = pendingDeletion else { return "" }
        return "Delete “\(conversation.displayTitle)”?"
    }

    /// The running-session sentence only appears for the live chat: there is
    /// only ever ONE engine and it belongs to the selected conversation, so
    /// any other row has nothing to stop. `AppModel.delete` stops it before
    /// removing the record.
    private func deletionMessage(for conversation: Conversation) -> String {
        let base = "Its transcript and this chat’s own settings go with it. This can’t be undone."
        return isRunning(conversation) ? "The running session will be stopped first. " + base : base
    }

    /// A row is running only if it is the selected one AND its engine has something
    /// to stop — `ChatStatus.isRunning` is where the case-by-case answer lives now
    /// (PR 7.2), so this and the two in `ChatView` cannot drift apart.
    private func isRunning(_ conversation: Conversation) -> Bool {
        guard conversation.id == model.selectedConversationID,
              let status = model.viewModel?.status
        else { return false }
        return status.isRunning
    }

    private func confirmDeletion(_ conversation: Conversation) {
        // A rename in flight on THIS row would otherwise commit as a write
        // against a UUID that no longer exists a moment later. Cancelling
        // here also releases `isRenamingChat` without relying on the focus
        // teardown that removing the row happens to trigger.
        if renamingID == conversation.id { cancelRename() }
        pendingDeletion = nil
        model.delete(conversation.id)
    }
}

private struct ConversationRow: View {
    let conversation: Conversation
    let isRenaming: Bool
    let isTitling: Bool
    @Binding var draftName: String
    @FocusState.Binding var focused: Bool
    let onCommit: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if isRenaming {
                TextField("Chat name", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .focused($focused)
                    .onSubmit(onCommit)
                    .onKeyPress(.escape) { onCancel(); return .handled }
            } else if isTitling {
                Text("Naming…")
                    .font(.body)
                    .italic()
                    .foregroundStyle(.secondary)
            } else {
                Text(conversation.displayTitle)
                    .font(.body)
                    .lineLimit(1)
            }
            Text(conversation.updatedAt, format: .relative(presentation: .named))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

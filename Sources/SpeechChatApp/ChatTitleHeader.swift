import SwiftUI

// ChatTitleHeader (plan §3 PR 7.3) — moved verbatim from ChatView.swift as an
// extension: it reads/writes ChatView's own title-editing state
// (`isEditingTitle`, `titleDraft`, `titleFieldFocused`), so an extension
// keeps that state plumbing exactly as it was rather than turning it into
// bindings for no behavioural reason.
extension ChatView {
    /// The open chat's name, editable in place. The detail pane previously
    /// showed nothing identifying the conversation you were in.
    var chatTitleHeader: some View {
        HStack(spacing: 6) {
            if isEditingTitle {
                TextField("Chat name", text: $titleDraft)
                    .textFieldStyle(.plain)
                    .font(.headline)
                    .focused($titleFieldFocused)
                    .onSubmit(commitTitleEdit)
                    .onKeyPress(.escape) { cancelTitleEdit(); return .handled }
            } else if isTitling {
                // The name on screen is the one being replaced. Showing it
                // through the call and then swapping reads as a glitch — say
                // what is happening instead.
                Text("Naming…")
                    .font(.headline)
                    .italic()
                    .foregroundStyle(.secondary)
                ProgressView()
                    .controlSize(.small)
                Spacer()
            } else {
                Text(model.selectedConversation?.displayTitle ?? "")
                    .font(.headline)
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: beginTitleEdit)

                Button(action: beginTitleEdit) {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Rename this chat")

                // `sparkles` rather than a robot: it is the platform's own
                // "generate this for me" mark, and the pencil beside it keeps
                // meaning the manual edit.
                Button(action: regenerateTitle) {
                    Image(systemName: "sparkles")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Name this chat automatically")
                .disabled(model.selectedConversation?.titlingSlice == nil)

                Spacer()
            }
        }
        .padding(.bottom, 8)
        .onChange(of: titleFieldFocused) { _, focused in
            model.isRenamingChat = focused
            if !focused { commitTitleEdit() }   // click-away commits, Finder-style
        }
        .onDisappear {
            // Never leave the flag stuck true — it gates the talk key. Guarded
            // so tearing this view down (an engine swap rebuilds ChatView by
            // .id) can't clear a SIDEBAR rename's claim on the same flag.
            if isEditingTitle { cancelTitleEdit() }
        }
    }

    /// True while this chat's titler is running.
    private var isTitling: Bool {
        model.selectedConversationID.map(model.isTitling) ?? false
    }

    private func beginTitleEdit() {
        guard let convo = model.selectedConversation else { return }
        titleDraft = convo.title
        isEditingTitle = true
        // Focus one runloop turn later: set in the same update pass that
        // creates the field, SwiftUI drops it and the field stays inert.
        Task { @MainActor in titleFieldFocused = true }
    }

    private func commitTitleEdit() {
        guard isEditingTitle, let id = model.selectedConversationID else { return }
        isEditingTitle = false
        titleFieldFocused = false
        model.isRenamingChat = false
        model.rename(id, to: titleDraft)
    }

    private func cancelTitleEdit() {
        isEditingTitle = false
        titleFieldFocused = false
        model.isRenamingChat = false
    }

    /// force: the user asked for a name explicitly, so this may replace one
    /// they typed.
    private func regenerateTitle() {
        guard let id = model.selectedConversationID else { return }
        model.regenerateTitle(id, force: true)
    }
}

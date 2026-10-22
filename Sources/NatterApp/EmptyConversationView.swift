import NatterStyle
import SwiftUI

/// Shown in the detail column when no conversation is selected (plan §3 PR
/// 7.3 — moved verbatim from `ChatView.swift`: it was already its own
/// independent view). Since 2026-10-11 it has a New Chat button (the UI
/// audit's F11) that makes the same `AppModel.newConversation()` call as the
/// sidebar's New Chat button. The model comes from the environment, which
/// `NatterApp` injects on the detail column, as `ChatView` gets it.
struct EmptyConversationView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ContentUnavailableView {
            Label("No Conversation Selected", systemImage: "bubble.left.and.bubble.right")
        } description: {
            Text("Select a conversation, or start a new one.")
        } actions: {
            Button {
                model.newConversation()
            } label: {
                Label("New Chat", concept: .newChat)
            }
            .buttonStyle(.glassProminent)
        }
    }
}

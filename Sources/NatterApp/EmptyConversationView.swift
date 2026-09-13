import SwiftUI

/// Shown in the detail column when no conversation is selected (plan §3 PR
/// 7.3 — moved verbatim from `ChatView.swift`, unchanged: it was already its
/// own independent view).
struct EmptyConversationView: View {
    var body: some View {
        ContentUnavailableView(
            "No Conversation Selected",
            systemImage: "bubble.left.and.bubble.right",
            description: Text("Select a conversation, or start a new one.")
        )
    }
}

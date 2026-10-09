import AppKit
import SwiftUI
import NatterClient
import NatterComposition
import NatterProtocol
import UniformTypeIdentifiers

/// The chat detail view: title header, transcript, pending-approval card,
/// status capsule and controls. Composed from the per-concern files split
/// out in plan §3 PR 7.3 (`ChatTitleHeader.swift`, `TranscriptView.swift`,
/// `ApprovalCardView.swift`, `StatusCapsule.swift`, `ControlsBar.swift`,
/// `QuickConfigBar.swift`, `KeyMonitor.swift`) — this file keeps only the
/// composition `body` and the state every one of those extensions shares.
///
/// State below is `internal` (not `private`) precisely because it is now read
/// and written from extensions declared in those other files: Swift's
/// same-file exception for `private` only covers extensions in THIS file, and
/// splitting the view is exactly what stops applying. Nothing here becomes
/// part of this app's public surface — the whole target is internal-only —
/// so the widening costs nothing.
struct ChatView: View {
    @EnvironmentObject var model: AppModel
    /// Observed render state. The engine itself is held un-observed below,
    /// only for its (synchronous, nonisolated-after-step-2) control calls.
    @ObservedObject var viewModel: ConversationViewModel
    let engine: VoiceSession

    @State var draftText = ""
    @State var showingSettings = false
    @State var showingFolderPicker = false
    @State var keyMonitor: Any?
    @State var talkButtonPressed = false
    @State var isEditingTitle = false
    @State var titleDraft = ""
    @FocusState var draftFieldFocused: Bool
    @FocusState var titleFieldFocused: Bool
    @Environment(\.openWindow) var openWindow

    var micMode: MicMode { model.effectiveConfig.micMode }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            chatTitleHeader

            transcriptScrollView

            // Pinned, not inline in the transcript: the claude turn is PARKED
            // on this answer, so the prompt must not be scrollable away — and
            // it has to still be obvious to someone who walked off and came
            // back. The transcript records the outcome as a notice turn.
            if let ask = viewModel.pendingApprovals.first {
                ApprovalCardView(ask: ask, queued: viewModel.pendingApprovals.count - 1)
                    .padding(.top, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Always-present slot: appearing/disappearing text must not resize
            // the transcript above it (that visibly swallowed the bottom of
            // the last reply and made the line flicker in and out).
            Text(viewModel.partialText.isEmpty ? " " : viewModel.partialText)
                .font(.callout)
                .italic()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
                .padding(.top, 6)
                .opacity(viewModel.partialText.isEmpty ? 0 : 1)

            statusRow
                .padding(.top, 8)

            Divider()
                .padding(.vertical, 10)

            controlsRow
        }
        .padding()
        // Drives the approval card's insert/remove transition. Keyed on the
        // ids, not the array, so a re-published equal list animates nothing.
        .animation(.snappy(duration: 0.25), value: viewModel.pendingApprovals.map(\.id))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    openWindow(id: ChangesWindow.id)
                } label: {
                    Label("Display", systemImage: "plusminus")
                }
                .help("Show the Display window: the workspace diff, the agent's edits and what it showed (⇧⌘D)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsSheet(
                config: model.effectiveConfig,
                defaultModel: model.preferences.defaultModel,
                activeModel: viewModel.activeModel,
                permissions: model.permissions,
                onRevoke: { model.revokeAlwaysAllow($0) }
            ) { newConfig, newDefaultModel in
                model.apply(config: newConfig, defaultModel: newDefaultModel)
            }
        }
        // The Changes window's "open automatically" (ADR 0017, amended
        // 2026-09-28): AppModel decides when; only a view can open a window.
        .onChange(of: model.changesOpenRequest) { openWindow(id: ChangesWindow.id) }
        .onAppear { installKeyMonitor() }
        .onDisappear { removeKeyMonitor() }
        // Edit ▸ Copy Conversation reads the transcript from here (natter#242).
        // Scene-wide rather than focused-view, so the item stays enabled while
        // the sidebar list has focus.
        .focusedSceneValue(\.conversationTurns, viewModel.transcript)
    }
}

import AppKit
import SwiftUI
import NatterClient
import NatterComposition
import NatterProtocol
import NatterStyle
import UniformTypeIdentifiers

/// The chat detail view: title header, find bar (while open), transcript,
/// pending-approval card, status capsule and controls. Composed from the
/// per-concern files split out in plan §3 PR 7.3 (`ChatTitleHeader.swift`,
/// `TranscriptView.swift`, `ApprovalCardView.swift`, `StatusCapsule.swift`,
/// `ControlsBar.swift`, `QuickConfigBar.swift`, `KeyMonitor.swift`) and
/// `FindBar.swift` (natter#244) — this file keeps only the composition `body`
/// and the state every one of those extensions shares.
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
    /// The message Up or Down last recalled into the field (natter#240), by index
    /// among the chat's user messages; nil when not browsing.
    @State var recallBrowsing: Int?
    @State var showingSettings = false
    @State var showingFolderPicker = false
    @State var keyMonitor: Any?
    @State var talkButtonPressed = false
    @State var isEditingTitle = false
    @State var titleDraft = ""
    @FocusState var draftFieldFocused: Bool
    @FocusState var titleFieldFocused: Bool
    /// The find bar's state (natter#244). Per chat: this view is rebuilt for
    /// each conversation (`.id` in `NatterApp`), so a new chat opens with the
    /// bar closed. The Edit menu reaches it through `AppModel.keyChatFind`.
    @StateObject var find = TranscriptFind()
    /// The find field has the keyboard. Like `draftFieldFocused` it decides
    /// whether Space is a letter or the talk key (`KeyMonitor`, `ControlsBar`).
    @FocusState var findFieldFocused: Bool
    @Environment(\.openWindow) var openWindow
    /// `.key` while this chat's window is the key window; what the Find commands
    /// check (`TranscriptFind.isInKeyWindow`).
    @Environment(\.controlActiveState) var controlActiveState

    var micMode: MicMode { model.effectiveConfig.micMode }

    var body: some View {
        // The search, derived from the transcript once per pass and read by the
        // bar and the bubbles alike (natter#244).
        let found = find.found(in: viewModel.transcript)
        VStack(alignment: .leading, spacing: 0) {
            chatTitleHeader

            // Above the transcript and outside its scroll view, so the
            // FOLLOW/UNPIN rules never see it. Not animated: a discrete,
            // one-time change of the transcript's height, which FOLLOW already
            // handles for a window resize.
            if find.isOpen {
                findBar(found)
            }

            transcriptScrollView(found: found)
                // An overlay beside the scroll view, never inside it: the
                // transcript's scroll rules (#31) must not see the placeholder.
                .overlay { emptyTranscriptOverlay }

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
                    Label("Display", concept: .display)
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
                recallIncludesSpoken: model.preferences.recallIncludesSpoken,
                sessionNotes: model.sessionNotes,
                activeModel: viewModel.activeModel,
                permissions: model.permissions,
                onRevoke: { model.revokeAlwaysAllow($0, harness: $1) }
            ) { applied in
                model.setRecallIncludesSpoken(applied.recallIncludesSpoken)
                model.setSessionNotes(applied.sessionNotes)
                model.apply(config: applied.config, defaultModel: applied.defaultModel)
            }
        }
        // The Changes window's "open automatically" (ADR 0017, amended
        // 2026-09-28): AppModel decides when; only a view can open a window.
        .onChange(of: model.changesOpenRequest) { openWindow(id: ChangesWindow.id) }
        // Edit ▸ Find… and its siblings (`NatterApp.swift`) act on this chat's find
        // bar while its window is the key one — see `AppModel.chatFinds`.
        .onChange(of: controlActiveState, initial: true) {
            find.isInKeyWindow = controlActiveState == .key
        }
        // Focus is asked for one runloop turn later, as `beginTitleEdit` does:
        // set in the update pass that creates the field, SwiftUI drops it.
        .onChange(of: find.focusRequest) {
            Task { @MainActor in findFieldFocused = true }
        }
        .onAppear {
            installKeyMonitor()
            // Through the model, not the captured `viewModel`: the engine (and
            // with it the view model) is rebuilt under a running chat, and this
            // object must read the live one — see `TranscriptFind.turns`.
            let model = model
            find.turns = { model.viewModel?.transcript ?? [] }
            model.register(find: find)
        }
        .onDisappear {
            removeKeyMonitor()
            model.unregister(find: find)
        }
        // A scene value, not a focused one. A focused value is read only while
        // this view, or one inside it, holds keyboard focus; clicking the sidebar
        // list moves focus out of the chat, which would grey Copy Conversation out.
        .focusedSceneValue(\.copyConversation, CopyConversationTarget(
            conversation: viewModel, canCopy: TranscriptCopy.canCopy(viewModel.transcript)))
    }
}

/// What Edit ▸ Copy Conversation needs from the focused window (natter#242).
///
/// It names the conversation rather than carrying its transcript. A focused value
/// is handed to the menu again whenever it changes, and the transcript changes on
/// every streamed token; the menu reads `conversation.transcript` only when the
/// item is used. `canCopy` is what the enablement follows, and it changes only when
/// the conversation first gains or loses text to copy, so `==` compares just those
/// two, and an update that changes neither is no change.
struct CopyConversationTarget: Equatable {
    let conversation: ConversationViewModel
    let canCopy: Bool

    static func == (lhs: CopyConversationTarget, rhs: CopyConversationTarget) -> Bool {
        lhs.conversation === rhs.conversation && lhs.canCopy == rhs.canCopy
    }
}

private struct CopyConversationKey: FocusedValueKey {
    typealias Value = CopyConversationTarget
}

extension FocusedValues {
    var copyConversation: CopyConversationTarget? {
        get { self[CopyConversationKey.self] }
        set { self[CopyConversationKey.self] = newValue }
    }
}

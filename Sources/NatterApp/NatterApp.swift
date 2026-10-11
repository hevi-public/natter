import SwiftUI
import AppKit

/// App delegate whose sole job is cleanup at quit: stop the live engine
/// (which shuts down the persistent `claude -p` and TTS worker subprocesses)
/// and flush the debounced store write. stop() is async on the engine actor,
/// and applicationWillTerminate cannot await — so termination goes through
/// applicationShouldTerminate + .terminateLater with a 3s deadline. (G7)
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    private var terminationInFlight = false
    private var cleanupDone = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if cleanupDone { return .terminateNow }
        if terminationInFlight { return .terminateLater }   // Cmd+Q again while waiting:
                                                            // no second racer pair, and
                                                            // replyOnce guards the reply
        guard let model else { return .terminateNow }
        // Synchronous, before anything can hang: flush the debounced store
        // write and stop the non-engine machinery.
        model.flushStoreNow()
        model.stopAncillary()
        terminationInFlight = true
        // Two INDEPENDENT unstructured tasks racing to replyOnce; the loser
        // is simply abandoned (process exit reclaims it). Deliberately NOT
        // a task group: withTaskGroup implicitly awaits ALL children at
        // closure exit, and the shutdown child is not cancellation-
        // interruptible (Task<Void,Never>.value cannot exit early, and a
        // wedged AVAudioEngine teardown ignores cancellation) — a group
        // would hang the reply forever in exactly the wedged case the 3s
        // deadline exists for. (review P1)
        Task { @MainActor [weak self] in
            await model.shutdownForTermination()
            self?.replyOnce(sender)
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.replyOnce(sender)
        }
        return .terminateLater
    }

    /// Single-shot: whichever racer arrives first flushes the settled state
    /// and replies; the second call is a no-op (MainActor-serialized).
    private func replyOnce(_ sender: NSApplication) {
        guard !cleanupDone else { return }
        cleanupDone = true
        model?.flushStoreNow()   // capture the settled final state
        sender.reply(toApplicationShouldTerminate: true)
    }

    /// Belt and braces for termination paths that bypass shouldTerminate:
    /// the store flush is sync and idempotent. Subprocesses die on their own
    /// when the app's pipe FDs close (claude -p and tts_worker exit on stdin
    /// EOF); the unbuffered FileHandle log loses nothing unclosed.
    func applicationWillTerminate(_ notification: Notification) {
        model?.flushStoreNow()
    }
}

/// The main window's size floor, and the narrowest the chat may be made inside
/// it. `ChatView` has to lay out in the width the floor leaves beside the
/// sidebar at its own minimum, whatever widens the controls row, and in
/// `chatMinWidth` (`ChatViewWidthTests`). The detail column declares
/// `chatMinWidth`, so the split view stops the sidebar's divider before the chat
/// is squeezed past it. Measurements: this module's README, "As implemented
/// 2026-10-10" (natter#246, #187).
enum WindowLayout {
    static let minWidth: CGFloat = 900
    static let minHeight: CGFloat = 520
    static let chatMinWidth: CGFloat = 560
}

@main
struct NatterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    init() {
        // Running via `swift run`, this executable has no bundle/Info.plist
        // driven activation policy, so it stays background-only unless we
        // ask AppKit to front a real window. NSApp is still nil this early,
        // so go through NSApplication.shared (which instantiates it).
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        // `swift run` can also hand the process an inherited Darwin
        // BACKGROUND clamp: the whole app then runs at priority ~4 (normal
        // is ~31), and under system load its timers, task pool, and queues
        // freeze for tens of seconds at a time (field samples: every thread
        // parked mid-conversation, `ps` PRI 4). A process may clear the
        // clamp on itself; harmless when none is set.
        setpriority(PRIO_DARWIN_PROCESS, 0, 0)
    }

    var body: some Scene {
        WindowGroup {
            NavigationSplitView {
                ConversationSidebarView()
                    .environmentObject(model)
            } detail: {
                Group {
                    if let engine = model.engine, let viewModel = model.viewModel {
                        ChatView(viewModel: viewModel, engine: engine)
                            .id(model.selectedConversationID)
                    } else if model.selectedConversationID != nil {
                        // A conversation IS selected; its engine swap is in flight on the
                        // lifecycle chain. Neutral placeholder — never "No Conversation
                        // Selected" under a highlighted sidebar row. Typically visible for
                        // tens of ms; longer only when the old engine's stop is slow.
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        EmptyConversationView()
                    }
                }
                .environmentObject(model)
                // Declared so the split view stops the sidebar's divider where
                // the chat would get less than this; without it the sidebar
                // drags as wide as the window and the chat spills past its edge
                // (natter#246, README). `ideal` is required by the API and was
                // measured to change nothing.
                .navigationSplitViewColumnWidth(min: WindowLayout.chatMinWidth, ideal: WindowLayout.chatMinWidth)
            }
            .frame(minWidth: WindowLayout.minWidth, minHeight: WindowLayout.minHeight)
            .onAppear {
                NSApplication.shared.activate()
                appDelegate.model = model
            }
        }
        .defaultSize(width: 900, height: 560)
        .windowResizability(.contentSize)
        .commands {
            // In the menu bar rather than hidden behind the controls row, so
            // the shortcut is discoverable — and so it still works while a
            // text field owns focus. The title is deliberately static: it
            // hangs off the engine's live value, which this builder does not
            // observe, so a state-dependent label would go stale.
            CommandGroup(after: .toolbar) {
                Button("Toggle Barge-in") { model.toggleBargeIn() }
                    .keyboardShortcut("b", modifiers: [.command])
                ShowChangesButton()
                Toggle("Open Changes Automatically", isOn: Binding(
                    get: { model.preferences.openChangesAutomatically },
                    set: { model.setOpenChangesAutomatically($0) }))
            }
            // Edit ▸ Copy Conversation (natter#242), after the standard pasteboard items.
            CommandGroup(after: .pasteboard) {
                CopyConversationButton()
            }
            // Edit ▸ Find… (natter#244). Never disabled, and acting through the
            // model: SwiftUI refreshes a menu item only when the menu is opened,
            // so a command that waits to be enabled by the state of the chat
            // does nothing on its first use — see `AppModel.chatFinds`.
            CommandGroup(after: .textEditing) {
                Button("Find…") { model.keyChatFind?.open() }
                    .keyboardShortcut("f", modifiers: [.command])
                // AppKit hands ⇧⌘G to the first item on the letter G, which is
                // this one, whatever Shift says (reproduced with a plain NSMenu
                // and synthetic events in a scratch harness; not with a key
                // press), so this item reads Shift itself.
                Button("Find Next") {
                    model.keyChatFind?.step(NSEvent.modifierFlags.contains(.shift) ? .previous : .next)
                }
                .keyboardShortcut("g", modifiers: [.command])
                Button("Find Previous") { model.keyChatFind?.step(.previous) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
        }

        // The file changes the agent asked for, as diffs, in a window of their
        // own (ADR 0017), and since natter#206 phase B what the agent shows on
        // the canvas: the Display window. `Window`, not `WindowGroup`: one
        // window, following whichever conversation the main window has selected.
        Window(ChangesWindow.title, id: ChangesWindow.id) {
            ChangesWindowRoot()
                .environmentObject(model)
                // natter#228 item 4: these and `.unifiedCompact` below are
                // meant to remove the empty band above the content and the
                // small square control at its trailing end. This scene has no
                // toolbar content, so both can only be SwiftUI's own unified
                // titlebar: the scene title as a toolbar item, and what AppKit
                // draws for an empty toolbar. Confirmed by looking: Hevi
                // checked the window on 2026-10-05, light and dark, and the
                // band and the control are gone.
                .toolbar(removing: .title)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        .defaultSize(width: 860, height: 560)
        .windowToolbarStyle(.unifiedCompact)
    }
}

/// The menu command. Its own view because `openWindow` is an environment
/// value, which a `Commands` builder cannot read directly.
private struct ShowChangesButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show Display") { openWindow(id: ChangesWindow.id) }
            .keyboardShortcut("d", modifiers: [.command, .shift])
    }
}

/// Edit ▸ Copy Conversation (natter#242). Its own view because it reads the focused
/// window's conversation (`ChatView` sets it), which a `Commands` builder cannot.
private struct CopyConversationButton: View {
    @FocusedValue(\.copyConversation) private var target: CopyConversationTarget?

    var body: some View {
        Button("Copy Conversation") {
            // Read now, not when the menu was drawn: the transcript has moved on since.
            guard let conversation = target?.conversation else { return }
            TranscriptCopy.copyToPasteboard(TranscriptCopy.markdown(conversation.transcript))
        }
        .keyboardShortcut("c", modifiers: [.command, .option])
        .disabled(!(target?.canCopy ?? false))
    }
}

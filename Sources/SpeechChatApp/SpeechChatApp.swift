import SwiftUI
import AppKit

/// App delegate whose sole job is cleanup at quit: stop the live engine (which
/// shuts down the persistent `claude -p` and TTS worker subprocesses — nothing
/// else does this on the Cmd+Q path) and flush any debounced store write so
/// the final transcript/session id isn't lost. The model reference is wired
/// in from the SwiftUI scene once it appears.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationWillTerminate(_ notification: Notification) {
        model?.prepareForTermination()
    }
}

@main
struct SpeechChatApp: App {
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
                    } else {
                        EmptyConversationView()
                    }
                }
                .environmentObject(model)
            }
            .frame(minWidth: 900, minHeight: 520)
            .onAppear {
                NSApplication.shared.activate()
                appDelegate.model = model
            }
        }
        .defaultSize(width: 900, height: 560)
        .windowResizability(.contentSize)
    }
}

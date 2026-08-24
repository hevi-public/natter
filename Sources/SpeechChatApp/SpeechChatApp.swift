import SwiftUI
import AppKit

@main
struct SpeechChatApp: App {
    @StateObject private var model = AppModel()

    init() {
        // Running via `swift run`, this executable has no bundle/Info.plist
        // driven activation policy, so it stays background-only unless we
        // ask AppKit to front a real window. NSApp is still nil this early,
        // so go through NSApplication.shared (which instantiates it).
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup {
            ChatView(engine: model.engine)
                .environmentObject(model)
                .frame(minWidth: 700, minHeight: 500)
                .onAppear { NSApplication.shared.activate() }
        }
        .defaultSize(width: 700, height: 500)
        .windowResizability(.contentSize)
    }
}

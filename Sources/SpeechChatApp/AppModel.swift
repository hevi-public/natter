import Foundation
import SpeechChatCore

/// Owns the single `ChatEngine` instance for the app. Recreates the engine
/// whenever settings are applied, since `ChatConfig` is only consumed at
/// `ChatEngine.init`.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var engine: ChatEngine
    @Published private(set) var config: ChatConfig

    init(config: ChatConfig = ChatConfig()) {
        self.config = config
        self.engine = ChatEngine(config: config)
    }

    func start() {
        let current = engine
        Task { await current.start() }
    }

    func stop() {
        engine.stop()
    }

    /// Stops the current engine and replaces it with a fresh one built from
    /// `newConfig`. Called from the settings sheet's Apply action.
    func apply(config newConfig: ChatConfig) {
        engine.stop()
        config = newConfig
        engine = ChatEngine(config: newConfig)
    }
}

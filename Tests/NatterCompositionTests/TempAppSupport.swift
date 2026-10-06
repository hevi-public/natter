import Foundation
@testable import NatterApp
import NatterApprovals
import NatterComposition
import NatterPersistence
import NatterSupport

/// A throwaway Application Support folder, and the one way a test in this
/// target builds an `AppModel`.
///
/// Every store the model owns is pointed into it through the injected
/// `init` parameters: a store left to its default resolves the developer's
/// real `~/Library/Application Support/Natter` file, and `AppModel.init` both
/// loads the real chat list and schedules a write of it (a 1 s debounce). The
/// files are named by an `AppSupportLocator` over the temp directory, so the
/// layout is production's; the locator's plain `init` reads no environment and
/// runs no migration, and nothing here calls `setenv` (the undefined behaviour
/// recorded in `PermissionRuleStore.init(fileURL:)`).
@MainActor
struct TempAppSupport {
    /// The directory standing in for `~/Library/Application Support`.
    let base: URL
    let locator: AppSupportLocator

    init() {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-appmodel-\(UUID().uuidString)", isDirectory: true)
        locator = AppSupportLocator(base: base)
    }

    /// The archive store a model built here keeps its archived Display panels
    /// in (natter#233): production's layout, under `base`. A test that wants
    /// panels to survive a "relaunch" builds its own `CanvasPanels` over it
    /// (`StubCanvasHost.store(archiveStore:)`), and a second model over the
    /// same `base` is the relaunch.
    var archiveStore: CanvasArchiveStore {
        CanvasArchiveStore(directory: locator.canvasArchiveDirectory)
    }

    /// An `AppModel` whose three stores all live under `base`, plus the
    /// permission store it holds so a test can read what was recorded. Its
    /// canvas panels are `StubCanvasHost`s unless a test passes a store
    /// (natter#206 phase B): no `AppModel` test starts a WebContent process.
    /// The two diff panels likewise (natter#214).
    func makeModel(
        config: ChatConfig = ChatConfig(), canvasPanels: CanvasPanels? = nil,
        workspaceDiffPanel: DiffCanvasPanel? = nil, agentEditsPanel: DiffCanvasPanel? = nil
    ) -> (AppModel, PermissionRuleStore) {
        let permissions = PermissionRuleStore(fileURL: locator.permissionRulesFile)
        let model = AppModel(
            config: config,
            permissions: permissions,
            store: ChatStore(fileURL: locator.conversationsFile),
            preferencesStore: PreferencesStore(fileURL: locator.preferencesFile),
            canvasPanels: canvasPanels ?? StubCanvasHost.store(archiveStore: archiveStore),
            workspaceDiffPanel: workspaceDiffPanel ?? StubCanvasHost.diffPanel("workspace"),
            agentEditsPanel: agentEditsPanel ?? StubCanvasHost.diffPanel("agent-edits"))
        return (model, permissions)
    }

    /// Builds a model, runs `body`, then removes the folder. The chat list is
    /// flushed first, which also cancels the debounced write `init` scheduled:
    /// without that, the write lands a second later and puts the folder back.
    func withModel(
        config: ChatConfig = ChatConfig(),
        canvasPanels: CanvasPanels? = nil,
        workspaceDiffPanel: DiffCanvasPanel? = nil,
        agentEditsPanel: DiffCanvasPanel? = nil,
        _ body: @MainActor (AppModel, PermissionRuleStore) async throws -> Void
    ) async rethrows {
        let (model, permissions) = makeModel(
            config: config, canvasPanels: canvasPanels,
            workspaceDiffPanel: workspaceDiffPanel, agentEditsPanel: agentEditsPanel)
        defer {
            model.flushStoreNow()
            try? FileManager.default.removeItem(at: base)
        }
        try await body(model, permissions)
    }

    /// Every regular file under `base`, as paths relative to it, sorted.
    func filesWritten() -> [String] {
        let root = base.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        guard let walker = FileManager.default.enumerator(
            at: base, includingPropertiesForKeys: [.isRegularFileKey])
        else { return [] }
        return walker.compactMap { item -> String? in
            guard let url = item as? URL,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { return nil }
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
        }
        .sorted()
    }
}

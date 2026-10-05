import AppKit
import NatterCanvas
import NatterProtocol
import os

/// What `CanvasPanels` needs from a panel: `CanvasPanel` in the app, a
/// stand-in in tests so an `AppModel` test starts no WebContent process.
@MainActor
protocol CanvasPanelHosting: AnyObject {
    var view: NSView { get }
    var onEvent: (CanvasPanelEvent) -> Void { get set }
    func load(template: CanvasTemplate, timeout: Duration) async -> CanvasLoadResult
    func render(_ data: JSONValue, timeout: Duration) async throws -> JSONValue
    /// `window.natterCanvas.step(payload)`: a `present` step or a
    /// `show_diff` in the diff template (natter#214).
    func step(_ payload: JSONValue, timeout: Duration) async throws -> JSONValue
    func applyTheme(_ tokens: [String: String], timeout: Duration) async throws -> Bool
    func startMonitoring()
    func close()
}

extension CanvasPanel: CanvasPanelHosting {
    var view: NSView { webView }
}

/// One canvas tab as the Display window shows it. Its title is the agent's
/// plain text; nothing here is ever the page's own words.
struct CanvasPanelState: Identifiable, Equatable {
    let id: PanelID
    var title: String
    var phase: CanvasPanelPhase
    /// The replay ring dropped this panel's data (`DisplayCommand.showElided`).
    var isElided: Bool
    /// A web view exists for this panel.
    var hasView: Bool
}

/// The session's canvas panels (ADR 0019 items 5 and 6, natter#206 phase B,
/// 2026-10-03): one `CanvasPanel` per `PanelID`, at most
/// `DisplayLimits.maxCanvasPanels`, the least recently shown closed first.
/// They live for the session and are not persisted (ADR 0017 decided the
/// same for edits); `AppModel` closes them all when it binds a new engine
/// and at quit. Closing a panel kills its WebContent process
/// (`CanvasPanel.close`). Each panel's heartbeat runs while it exists.
@MainActor
final class CanvasPanels: ObservableObject {
    typealias Factory = @MainActor () async throws -> any CanvasPanelHosting
    typealias Theme = @MainActor () -> [String: String]

    /// What an elided panel says instead of its content.
    static let unavailableText = "This panel's content is no longer available."
    private static let log = Logger(subsystem: "local.natter.app", category: "canvas")

    /// In tab order: the order panels were first shown.
    @Published private(set) var panels: [CanvasPanelState] = []

    private let factory: Factory
    private let theme: Theme
    private var hosts: [PanelID: any CanvasPanelHosting] = [:]
    private var loadedTemplates: [PanelID: CanvasTemplateName] = [:]
    /// The last data each panel was shown, to render again after a recovery.
    private var lastData: [PanelID: JSONValue] = [:]
    /// The last `present` step each panel was given (natter#205), to apply
    /// again after a recovery.
    private var lastStep: [PanelID: JSONValue] = [:]
    /// Least recently shown first.
    private var recency: [PanelID] = []
    /// Each panel's queue: one render or theme change at a time, in order.
    private var work: [PanelID: Task<Void, Never>] = [:]

    init(factory: @escaping Factory = { try await CanvasPanel.make() }, theme: @escaping Theme = CanvasTheme.current) {
        self.factory = factory
        self.theme = theme
    }

    func view(for id: PanelID) -> NSView? { hosts[id]?.view }

    /// Renders `data` with `template` in panel `id`, opening it if needed.
    func show(_ id: PanelID, template: CanvasTemplateName, data: JSONValue, title: String?) {
        show(id, template: template, title: title) { data }
    }

    /// The same, for data natter must fetch first (natter#205: `show_file`'s
    /// read, run off the main actor). The tab appears at once; `data` runs
    /// on the panel's own queue, so the panel's renders stay in call order.
    func show(
        _ id: PanelID, template: CanvasTemplateName, title: String?,
        data: @escaping @Sendable () async -> JSONValue
    ) {
        upsert(id, title: title ?? template.defaultTitle, isElided: false)
        lastData[id] = nil
        lastStep[id] = nil
        enqueue(id) { panels in
            let value = await data()
            guard panels.panels.contains(where: { $0.id == id }) else { return }
            panels.lastData[id] = value
            await panels.render(id, template: template, data: value)
        }
    }

    /// Whether `id` is one of the open panels.
    func contains(_ id: PanelID) -> Bool { panels.contains { $0.id == id } }

    /// A `present` step for panel `id` (natter#205): its template's
    /// `step(focus)`, queued behind the panel's renders. A panel that is not
    /// open is ignored: the server cannot know which panels the app has.
    func step(_ id: PanelID, focus: JSONValue) {
        guard contains(id) else { return }
        recency.removeAll { $0 == id }
        recency.append(id)
        lastStep[id] = focus
        enqueue(id) { panels in
            guard let host = panels.hosts[id], panels.loadedTemplates[id] != nil else { return }
            _ = try? await host.step(focus, timeout: .seconds(5))
        }
    }

    /// A `show` whose data the replay ring dropped: the tab says so.
    func showElided(_ id: PanelID, template: CanvasTemplateName, title: String?) {
        upsert(id, title: title ?? template.defaultTitle, isElided: true)
        lastData[id] = nil
        lastStep[id] = nil
    }

    /// Re-applies natter's theme tokens to every panel (appearance change).
    func applyTheme() {
        for id in hosts.keys {
            enqueue(id) { panels in _ = try? await panels.hosts[id]?.applyTheme(panels.theme(), timeout: .seconds(5)) }
        }
    }

    func close(_ id: PanelID) {
        work.removeValue(forKey: id)?.cancel()
        hosts.removeValue(forKey: id)?.close()
        panels.removeAll { $0.id == id }
        recency.removeAll { $0 == id }
        lastData[id] = nil
        lastStep[id] = nil
        loadedTemplates[id] = nil
    }

    func closeAll() {
        for id in panels.map(\.id) { close(id) }
    }

    /// Waits for every queued render and theme change, so a test awaits
    /// rather than polls.
    func settled() async {
        for task in Array(work.values) { await task.value }
    }

    // MARK: - private

    private func upsert(_ id: PanelID, title: String, isElided: Bool) {
        recency.removeAll { $0 == id }
        recency.append(id)
        if let index = panels.firstIndex(where: { $0.id == id }) {
            panels[index].title = title
            panels[index].isElided = isElided
            panels[index].phase = .loading
            return
        }
        panels.append(CanvasPanelState(id: id, title: title, phase: .loading, isElided: isElided, hasView: false))
        while panels.count > DisplayLimits.maxCanvasPanels, let oldest = recency.first { close(oldest) }
    }

    private func enqueue(_ id: PanelID, _ job: @escaping @MainActor (CanvasPanels) async -> Void) {
        let previous = work[id]
        work[id] = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            await job(self)
        }
    }

    private func render(_ id: PanelID, template: CanvasTemplateName, data: JSONValue) async {
        guard let host = await host(for: id, template: template) else { return setPhase(.failed, of: id) }
        do {
            _ = try await host.render(data, timeout: .seconds(10))
        } catch {
            setPhase(.failed, of: id)
        }
    }

    /// The panel's host with `template` loaded, themed and monitored; nil
    /// when it could not be made or loaded, or the panel closed meanwhile.
    private func host(for id: PanelID, template: CanvasTemplateName) async -> (any CanvasPanelHosting)? {
        if let host = hosts[id], loadedTemplates[id] == template { return host }
        guard let host = await existingOrNewHost(for: id),
              let entry = CanvasTemplateRegistry.builtIn[template],
              await host.load(template: entry, timeout: .seconds(10)) == .finished,
              hosts[id] === host
        else { return nil }
        loadedTemplates[id] = template
        _ = try? await host.applyTheme(theme(), timeout: .seconds(5))
        host.startMonitoring()
        return host
    }

    private func existingOrNewHost(for id: PanelID) async -> (any CanvasPanelHosting)? {
        if let host = hosts[id] { return host }
        guard let host = try? await factory() else { return nil }
        guard let index = panels.firstIndex(where: { $0.id == id }) else {
            host.close()
            return nil
        }
        hosts[id] = host
        host.onEvent = { [weak self] event in self?.receive(event, from: id) }
        panels[index].hasView = true
        return host
    }

    /// INV-CANVAS-status-never-speaks-or-approves: see docs/invariants/INV-CANVAS-status-never-speaks-or-approves.md.
    /// The one consumer of a panel's events: they move the panel between
    /// fixed phases and are logged by name, and nothing else reads them.
    private func receive(_ event: CanvasPanelEvent, from id: PanelID) {
        Self.log.debug("panel \(id.rawValue, privacy: .public): \(event.traceName, privacy: .public)")
        guard let index = panels.firstIndex(where: { $0.id == id }) else { return }
        panels[index].phase = panels[index].phase.applying(event)
        if case .recovered = event { enqueue(id) { panels in await panels.restore(id) } }
    }

    /// After a recovery the template has loaded again, blank: theme it and
    /// render its last data again, then its last step (natter#205).
    private func restore(_ id: PanelID) async {
        guard let host = hosts[id], let data = lastData[id] else { return }
        _ = try? await host.applyTheme(theme(), timeout: .seconds(5))
        do {
            _ = try await host.render(data, timeout: .seconds(10))
        } catch {
            return setPhase(.failed, of: id)
        }
        if let focus = lastStep[id] { _ = try? await host.step(focus, timeout: .seconds(5)) }
    }

    private func setPhase(_ phase: CanvasPanelPhase, of id: PanelID) {
        guard let index = panels.firstIndex(where: { $0.id == id }) else { return }
        panels[index].phase = phase
    }
}

/// natter's colours, as the theme tokens the kit's `theme.js` reads, so a
/// canvas page matches the native chrome around it (natter#206 phase B).
@MainActor
enum CanvasTheme {
    static func current() -> [String: String] {
        let appearance = NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        var tokens = ["appearance": isDark ? "dark" : "light"]
        appearance.performAsCurrentDrawingAppearance {
            for (key, color) in colors() {
                if let hex = hex(color) { tokens[key] = hex }
            }
        }
        return tokens
    }

    private static func colors() -> [(String, NSColor)] {
        [
            ("text", .labelColor), ("secondaryText", .secondaryLabelColor), ("background", .textBackgroundColor),
            ("separator", .separatorColor), ("accent", .controlAccentColor), ("link", .linkColor),
            ("codeBackground", .unemphasizedSelectedContentBackgroundColor),
        ]
    }

    /// `#rrggbb`, or `#rrggbbaa` when the colour is not opaque.
    static func hex(_ color: NSColor) -> String? {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        let parts = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
            + (rgb.alphaComponent < 1 ? [rgb.alphaComponent] : [])
        return "#" + parts.map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
    }
}

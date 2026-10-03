import AppKit
import NatterCanvas
import NatterProtocol
import os

/// One of the Display window's two fixed diff tabs, Workspace or Agent
/// edits, rendered by the `diff` template (ADR 0019 item 5, natter#214,
/// 2026-10-03). It replaces DiffViewKit's SwiftUI `DiffView`.
///
/// Not a `CanvasPanels` entry: those are the agent's `show` panels, evicted
/// at eight, closed when an engine is bound, and each a tab of its own. These
/// two are natter's: fed only from natter's own reads (`WorkspaceChanges`,
/// the view model's `fileEdits`), never from agent `show` data, and they live
/// as long as the app.
///
/// The web view is made on first `activate()`, which the tab calls when it
/// appears, so no WebContent process starts until someone looks. Data and
/// steps that arrive before that are kept and delivered then; a `present`
/// step still goes to the page the moment it arrives once the panel is live.
@MainActor
final class DiffCanvasPanel: ObservableObject {
    private static let log = Logger(subsystem: "local.natter.app", category: "canvas")

    @Published private(set) var phase: CanvasPanelPhase = .loading
    /// A web view exists for this panel.
    @Published private(set) var hasView = false

    private let name: String
    private let factory: CanvasPanels.Factory
    private let theme: CanvasPanels.Theme
    private let limit: Int
    private var host: (any CanvasPanelHosting)?
    private var isActive = false
    /// The latest data and step, delivered again after a recovery (the page
    /// reloads blank).
    private var data: JSONValue?
    private var lastStep: JSONValue?
    /// What arrived before `activate`, delivered once the page has loaded.
    /// After that, each one is queued as it arrives.
    private var waitingData: JSONValue?
    private var waitingStep: JSONValue?
    /// One render, step or theme change at a time, in order.
    private var work: Task<Void, Never>?
    private var encoding: Task<Void, Never>?
    private var generation = 0

    init(
        name: String,
        factory: @escaping CanvasPanels.Factory = { try await CanvasPanel.make() },
        theme: @escaping CanvasPanels.Theme = CanvasTheme.current,
        limit: Int = CanvasTemplateRegistry.diffMaxDataBytes
    ) {
        self.name = name
        self.factory = factory
        self.theme = theme
        self.limit = limit
    }

    var view: NSView? { host?.view }

    /// Makes the web view and delivers what is waiting. Idempotent.
    func activate() {
        guard !isActive else { return }
        isActive = true
        enqueue { panel in await panel.start() }
    }

    /// New contents. Encoded off the main actor (the expensive part of a
    /// large diff, `DiffTemplateData`), then rendered; a newer document
    /// overtakes one still encoding.
    func setDocument(_ document: DiffTemplateData.Document) {
        generation += 1
        let generation = self.generation
        let limit = self.limit
        let previous = encoding
        encoding = Task { [weak self] in
            await previous?.value
            let value = await Task.detached(priority: .userInitiated) {
                try? DiffTemplateData.payload(document, limit: limit)
            }.value
            guard let self, let value, generation == self.generation else { return }
            self.setData(value)
        }
    }

    /// `step(payload)` in the page: select, highlight and scroll.
    func step(_ payload: JSONValue) {
        lastStep = payload
        guard isActive else { return waitingStep = payload }
        enqueue { panel in _ = try? await panel.host?.step(payload, timeout: .seconds(5)) }
    }

    func applyTheme() {
        guard isActive else { return }
        enqueue { panel in _ = try? await panel.host?.applyTheme(panel.theme(), timeout: .seconds(5)) }
    }

    /// Kills the WebContent process (at quit). A later `activate` starts over.
    func close() {
        work?.cancel()
        work = nil
        host?.close()
        host = nil
        hasView = false
        isActive = false
        phase = .loading
        waitingData = data
        waitingStep = lastStep
    }

    /// Waits for pending encodes, renders, steps and theme changes, so a test
    /// awaits rather than polls.
    func settled() async {
        await encoding?.value
        await work?.value
    }

    // MARK: - private

    private func setData(_ value: JSONValue) {
        data = value
        guard isActive else { return waitingData = value }
        enqueue { panel in await panel.render(value) }
    }

    private func enqueue(_ job: @escaping @MainActor (DiffCanvasPanel) async -> Void) {
        let previous = work
        work = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            await job(self)
        }
    }

    /// Makes, loads, themes and monitors the web view, then delivers the
    /// waiting data and step.
    private func start() async {
        guard let made = try? await factory() else { return phase = .failed }
        guard isActive, let entry = CanvasTemplateRegistry.builtIn[.diff] else { return made.close() }
        host = made
        hasView = true
        made.onEvent = { [weak self] event in self?.receive(event) }
        guard await made.load(template: entry, timeout: .seconds(10)) == .finished, host === made else {
            return phase = .failed
        }
        made.startMonitoring()
        await deliver(data: waitingData, step: waitingStep)
        waitingData = nil
        waitingStep = nil
    }

    /// After a recovery the page has loaded again, blank: the latest data
    /// and step again.
    private func restore() async {
        await deliver(data: data, step: lastStep)
    }

    /// The theme, then `data`, then `step`.
    private func deliver(data: JSONValue?, step: JSONValue?) async {
        guard let host else { return }
        _ = try? await host.applyTheme(theme(), timeout: .seconds(5))
        if let data { await render(data) }
        if let step { _ = try? await host.step(step, timeout: .seconds(5)) }
    }

    private func render(_ value: JSONValue) async {
        guard let host else { return }
        do {
            _ = try await host.render(value, timeout: .seconds(10))
        } catch {
            phase = .failed
        }
    }

    /// INV-CANVAS-status-never-speaks-or-approves: see docs/invariants/INV-CANVAS-status-never-speaks-or-approves.md.
    /// This panel's events move its fixed phase and are logged by name;
    /// nothing else reads them, and the page's words are never kept.
    private func receive(_ event: CanvasPanelEvent) {
        Self.log.debug("diff panel \(self.name, privacy: .public): \(event.traceName, privacy: .public)")
        phase = phase.applying(event)
        if case .recovered = event { enqueue { panel in await panel.restore() } }
    }
}

import AppKit
import NatterCanvas
import NatterPersistence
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

/// One canvas panel as the Display window lists it. Its title is the agent's
/// plain text; nothing here is ever the page's own words.
struct CanvasPanelState: Identifiable, Equatable {
    let id: PanelID
    /// The template the panel's data renders with: the list row's icon, and
    /// what unarchiving renders the panel's last data with (natter#228).
    var template: CanvasTemplateName
    var title: String
    var phase: CanvasPanelPhase
    /// The replay ring dropped this panel's data (`DisplayCommand.showElided`).
    var isElided: Bool
    /// A web view exists for this panel. False for an elided panel and for an
    /// archived one, which gave its web view up (natter#228).
    var hasView: Bool
    /// When the agent last showed this panel. The list shows it, so a panel
    /// shown ten minutes ago reads as older than the one just shown; the
    /// list's ORDER comes from `recency`, not from this (two shows can land
    /// in one clock tick and still have an order).
    var shownAt: Date
}

/// The session's canvas panels (ADR 0019 items 5 and 6, natter#206 phase B,
/// 2026-10-03): one `CanvasPanel` per `PanelID`, at most
/// `DisplayLimits.maxCanvasPanels`, the least recently shown closed first.
/// They live for the session and are not persisted (ADR 0017 decided the
/// same for edits); `AppModel` closes them all when it binds a new engine
/// and at quit. Closing a panel kills its WebContent process
/// (`CanvasPanel.close`). Each panel's heartbeat runs while it exists.
///
/// *natter#228, 2026-10-04:* a panel can also be **archived** for the rest of
/// the session. An archived panel keeps only its last data, not a live web
/// view: archiving closes its host, which kills its WebContent process, and
/// unarchiving makes a fresh one and renders that data again. So an archived
/// panel costs no process and does NOT count toward
/// `DisplayLimits.maxCanvasPanels`; the cap is about live web views. Both
/// decisions are recorded in ADR 0019 item 5.
///
/// *natter#233, 2026-10-06:* **archived panels, and only those, outlive the
/// session.** With a `CanvasArchiveStore` and a conversation (`attach`), the
/// archive is written to that conversation's own file at every change and read
/// back when the conversation's engine is bound again; live panels still go
/// away at quit (ADR 0019 item 5, "As decided 2026-10-06"). What is kept, what
/// is never written (a `diff` panel, an elided one, a `show_file` read that
/// failed, a file now under a private folder) and the caps are in
/// `CanvasArchive.swift` and the ADR. `closeAll` closes what is in memory and
/// leaves the files alone; `close` is the user's own act and removes the
/// panel's record.
@MainActor
final class CanvasPanels: ObservableObject {
    typealias Factory = @MainActor () async throws -> any CanvasPanelHosting
    typealias Theme = @MainActor () -> [String: String]
    typealias Clock = @MainActor () -> Date

    /// What an elided panel says instead of its content.
    static let unavailableText = "This panel's content is no longer available."
    private static let log = Logger(subsystem: "local.natter.app", category: "canvas")

    /// The live panels, in the order they were first shown.
    @Published private(set) var panels: [CanvasPanelState] = []
    /// The archived panels, most recently archived first (natter#228). Each
    /// one's data is still here; its web view is not.
    @Published private(set) var archived: [CanvasPanelState] = []

    private let factory: Factory
    private let theme: Theme
    private let now: Clock
    /// Where archived panels are kept across a relaunch (natter#233), or nil:
    /// no persistence at all, which is every `CanvasPanels` a test builds
    /// without one and nothing a user's app runs without.
    private let archiveStore: CanvasArchiveStore?
    /// The conversation the panels belong to and what it may read, set by
    /// `attach`. Nil until then, and nil again after its conversation is
    /// deleted, so nothing is written for a conversation that is gone.
    private var conversation: UUID?
    private var scope: CanvasArchiveScope?
    /// What was last written for `conversation`, so a change that does not
    /// touch the archive (a live panel closing, say) costs no write.
    private var lastPersisted: CanvasArchiveRecord?
    /// Encoded size of each ARCHIVED panel's data, for the byte cap. Measured
    /// when a panel is archived or its data lands, not for live panels: an
    /// encode of a megabyte is work a `show` need not pay.
    private var dataBytes: [PanelID: Int] = [:]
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

    init(
        factory: @escaping Factory = { try await CanvasPanel.make() },
        theme: @escaping Theme = CanvasTheme.current,
        now: @escaping Clock = { Date() },
        archiveStore: CanvasArchiveStore? = nil
    ) {
        self.factory = factory
        self.theme = theme
        self.now = now
        self.archiveStore = archiveStore
    }

    func view(for id: PanelID) -> NSView? { hosts[id]?.view }

    /// The live panels as the Display window lists them: most recently shown
    /// first (natter#228). Derived from `recency`, which has an order even
    /// when two shows share a `shownAt`.
    var newestFirst: [CanvasPanelState] {
        recency.reversed().compactMap { id in panels.first { $0.id == id } }
    }

    /// Renders `data` with `template` in panel `id`, opening it if needed.
    func show(_ id: PanelID, template: CanvasTemplateName, data: JSONValue, title: String?) {
        show(id, template: template, title: title) { data }
    }

    /// The same, for data natter must fetch first (natter#205: `show_file`'s
    /// read, run off the main actor). The row appears at once; `data` runs
    /// on the panel's own queue, so the panel's renders stay in call order.
    /// A `show` to an archived panel brings it back (natter#228): the agent is
    /// replacing that panel's content, which is not something to do to a panel
    /// the user put away without showing it again.
    func show(
        _ id: PanelID, template: CanvasTemplateName, title: String?,
        data: @escaping @Sendable () async -> JSONValue
    ) {
        upsert(id, template: template, title: title ?? template.defaultTitle, isElided: false, shownAt: now())
        lastData[id] = nil
        lastStep[id] = nil
        enqueue(id) { panels in
            let value = await data()
            // Kept for an archived panel too, so unarchiving has it to render;
            // rendered only into a live one.
            let isArchived = panels.archived.contains(where: { $0.id == id })
            guard panels.contains(id) || isArchived else { return }
            panels.lastData[id] = value
            if isArchived {
                // The data of a panel archived while it loaded arrives only
                // now, so this is the moment it can be kept (natter#233).
                panels.measure(id)
                panels.enforceArchiveLimits()
                panels.persistArchive()
                return
            }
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

    /// A `show` whose data the replay ring dropped: the panel says so.
    func showElided(_ id: PanelID, template: CanvasTemplateName, title: String?) {
        upsert(id, template: template, title: title ?? template.defaultTitle, isElided: true, shownAt: now())
        lastData[id] = nil
        lastStep[id] = nil
    }

    /// Re-applies natter's theme tokens to every panel (appearance change).
    func applyTheme() {
        for id in hosts.keys {
            enqueue(id) { panels in _ = try? await panels.hosts[id]?.applyTheme(panels.theme(), timeout: .seconds(5)) }
        }
    }

    /// Closes a panel for good, live or archived: its WebContent process dies
    /// with it (`CanvasPanel.close`) and its data goes. Closing an archived
    /// panel removes it from the archive on disk too (natter#233): the user
    /// asked for it gone, and a relaunch must not bring it back.
    func close(_ id: PanelID) {
        let wasArchived = archived.contains { $0.id == id }
        discard(id)
        if wasArchived { persistArchive() }
    }

    /// Everything in memory goes, live and archived, and the archive's files
    /// do not (natter#233): this is a new engine being bound or the app
    /// quitting, not the user closing panels. The archived panels come back
    /// from disk when their conversation is bound again (`attach`).
    func closeAll() {
        for id in (panels + archived).map(\.id) { discard(id) }
    }

    /// Binds the panels to `conversation`: closes whatever is in memory, then
    /// brings back that conversation's archive from disk (natter#233). Called
    /// whenever an engine is bound, so a switch to another conversation and
    /// back, and a relaunch, both end with the archive in the list.
    ///
    /// `scope` is what the conversation may read NOW. A kept `show_file` panel
    /// is brought back only if its path is still readable under it, and a
    /// file that holds one that is not is rewritten without it, so the copy
    /// does not stay on disk (INV-DISPLAY-read-never-wider-than-agent).
    func attach(conversation id: UUID, scope: CanvasArchiveScope) {
        closeAll()
        conversation = id
        self.scope = scope
        lastPersisted = nil
        guard let archiveStore else { return }
        let loaded = archiveStore.load(for: id, scope: scope)
        for entry in loaded.panels {
            guard let template = CanvasTemplateName(rawValue: entry.template) else { continue }
            let panelID = PanelID(rawValue: entry.id)
            archived.append(CanvasPanelState(
                id: panelID, template: template, title: entry.title, phase: .loading,
                isElided: false, hasView: false, shownAt: entry.shownAt))
            lastData[panelID] = entry.data
            lastStep[panelID] = entry.step
            measure(panelID)
        }
        if loaded.dropped == 0 {
            lastPersisted = CanvasArchiveRecord(workspaceDirectory: scope.workspaceDirectory, panels: loaded.panels)
        } else {
            persistArchive()
        }
    }

    /// The conversation was deleted: its archive goes with it, and nothing is
    /// written for it again, even by a panel still in memory (natter#233). The
    /// order matters: unbind first, or the last write would put it back.
    func discardArchive(of id: UUID) {
        if conversation == id {
            closeAll()
            conversation = nil
            scope = nil
            lastPersisted = nil
        }
        archiveStore?.delete(for: id)
    }

    private func discard(_ id: PanelID) {
        work.removeValue(forKey: id)?.cancel()
        hosts.removeValue(forKey: id)?.close()
        panels.removeAll { $0.id == id }
        archived.removeAll { $0.id == id }
        recency.removeAll { $0 == id }
        lastData[id] = nil
        lastStep[id] = nil
        loadedTemplates[id] = nil
        dataBytes[id] = nil
    }

    /// Puts a live panel away for the rest of the session (natter#228): its
    /// web view and WebContent process go, its last data and last step stay,
    /// and it stops counting toward the live cap. The phase it had is left
    /// alone — nothing shows an archived panel's phase, and `unarchive` sets
    /// it afresh.
    ///
    /// Its queue is left to run, not cancelled as `close` does: a `show`
    /// whose data is still being read, or is waiting behind another render,
    /// must still deliver that data, or unarchiving would have nothing to
    /// render and the panel would stay `loading`. The show keeps the data
    /// without rendering it, and every other queued job does nothing to a
    /// panel with no host. Since only `close` cancels a queue, and it removes
    /// the panel, an archived panel that is not elided always gets its data.
    func archive(_ id: PanelID) {
        guard let index = panels.firstIndex(where: { $0.id == id }) else { return }
        hosts.removeValue(forKey: id)?.close()
        loadedTemplates[id] = nil
        recency.removeAll { $0 == id }
        var state = panels.remove(at: index)
        state.hasView = false
        archived.insert(state, at: 0)
        measure(id)
        enforceArchiveLimits()
        persistArchive()
    }

    /// Brings an archived panel back and renders its last data again, then its
    /// last step — the same restoring `restore(_:)` does after a recovery. An
    /// elided panel has no data to render, so it comes back elided.
    ///
    /// Its `shownAt` is kept: the row says when the AGENT last showed the
    /// panel, and unarchiving is the user's doing, not a `show`. It does
    /// become the most recently shown for ordering and for the cap, because
    /// that is about which live web view to give up next.
    func unarchive(_ id: PanelID) {
        guard let index = archived.firstIndex(where: { $0.id == id }) else { return }
        let state = archived[index]
        upsert(
            id, template: state.template, title: state.title,
            isElided: state.isElided, shownAt: state.shownAt)
        // Not `restore(_:)`: that one needs a live host, and archiving took
        // this panel's away. `render` makes a fresh one (themed and
        // monitored), then the last step goes on top, as a recovery does.
        // The data is read when the job runs, behind any `show` still queued
        // from before the archive; if that show already rendered into a
        // fresh host, there is nothing left to do.
        guard !state.isElided else { return }
        enqueue(id) { panels in
            guard panels.contains(id), panels.hosts[id] == nil, let data = panels.lastData[id] else { return }
            await panels.render(id, template: state.template, data: data)
            guard let host = panels.hosts[id], let focus = panels.lastStep[id] else { return }
            _ = try? await host.step(focus, timeout: .seconds(5))
        }
    }

    /// Waits for every queued render and theme change, so a test awaits
    /// rather than polls.
    func settled() async {
        for task in Array(work.values) { await task.value }
    }

    // MARK: - private

    /// Makes `id` the most recently shown live panel, bringing it back from
    /// the archive if it was there. The cap counts `panels` only, so archived
    /// panels do not evict a live one (natter#228, ADR 0019 item 5).
    private func upsert(
        _ id: PanelID, template: CanvasTemplateName, title: String, isElided: Bool, shownAt: Date
    ) {
        let wasArchived = archived.contains { $0.id == id }
        archived.removeAll { $0.id == id }
        // Out of the archive means out of its file too (natter#233): a panel
        // unarchived, or shown to again, is live and does not persist.
        defer { if wasArchived { persistArchive() } }
        recency.removeAll { $0 == id }
        recency.append(id)
        if let index = panels.firstIndex(where: { $0.id == id }) {
            panels[index].template = template
            panels[index].title = title
            panels[index].isElided = isElided
            panels[index].phase = .loading
            panels[index].shownAt = shownAt
            return
        }
        panels.append(CanvasPanelState(
            id: id, template: template, title: title, phase: .loading,
            isElided: isElided, hasView: false, shownAt: shownAt))
        while panels.count > DisplayLimits.maxCanvasPanels, let oldest = recency.first { close(oldest) }
    }

    /// Records the size of an archived panel's data, for `enforceArchiveLimits`.
    private func measure(_ id: PanelID) {
        dataBytes[id] = lastData[id].flatMap { try? $0.encodedByteCount() } ?? 0
    }

    /// Past `CanvasArchiveLimits`, the panel archived LONGEST AGO goes (the end
    /// of `archived`), until the archive fits again or one panel is left
    /// (natter#233, ADR 0019 item 5). Dropping rather than refusing the
    /// gesture: the user asked to put THIS panel away, and the oldest is the
    /// one they have gone longest without opening. The memory and the disk
    /// share the one cap, so a relaunch brings back what the list showed.
    private func enforceArchiveLimits() {
        var bytes = archived.reduce(0) { $0 + (dataBytes[$1.id] ?? 0) }
        while archived.count > 1,
              archived.count > CanvasArchiveLimits.maxPanels || bytes > CanvasArchiveLimits.maxDataBytes,
              let oldest = archived.last {
            bytes -= dataBytes[oldest.id] ?? 0
            discard(oldest.id)
        }
    }

    /// Writes `conversation`'s archive when it differs from what was last
    /// written, or removes its file when nothing is left to keep. Called at
    /// each point the archive changes, so quitting has nothing to flush, and
    /// never from `closeAll` or `attach`'s teardown, which would write an
    /// empty archive over the one on disk.
    ///
    /// Written: archived panels with data, that are not elided, that
    /// `ArchivedCanvasPanel.isKept` allows. Live panels are never written.
    private func persistArchive() {
        guard let archiveStore, let conversation, let scope else { return }
        let entries = archived.compactMap { state -> ArchivedCanvasPanel? in
            guard !state.isElided, let data = lastData[state.id] else { return nil }
            let entry = ArchivedCanvasPanel(
                id: state.id, template: state.template, title: state.title,
                shownAt: state.shownAt, data: data, step: lastStep[state.id])
            return entry.isKept(under: scope) ? entry : nil
        }
        let record = CanvasArchiveRecord(workspaceDirectory: scope.workspaceDirectory, panels: entries)
        guard record != lastPersisted else { return }
        if entries.isEmpty {
            archiveStore.delete(for: conversation)
        } else {
            archiveStore.save(record, for: conversation)
        }
        lastPersisted = record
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
    /// Every token key this sends. It is also the contract with the kit:
    /// `DisplayKit/theme.js` reads exactly these colour keys plus
    /// `appearance`, and `DisplayKit/theme.css` declares a `--natter-*`
    /// variable for each with a light default and a dark override. Adding a
    /// token means editing all three; `CanvasThemeTokenTests` fails until
    /// this list and the kit agree (natter#228).
    static let tokenKeys: Set<String> = [
        "appearance", "text", "secondaryText", "background", "separator", "accent", "link", "codeBackground",
    ]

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

    /// The colour token keys `current()` actually sends, read off the one
    /// list, so a token added there and nowhere else is a test failure rather
    /// than a page that quietly keeps the kit's default colour.
    static var colorTokenKeys: [String] { colors().map(\.0) }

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

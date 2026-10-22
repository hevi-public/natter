import AppKit
import Foundation
import NatterCanvas
import NatterProtocol
import NatterSupport
import WebKit

/// `natter canvas-check media [--offscreen]` (natter#220, owner sign-off
/// 2026-10-09): do `<audio src>` and `<video src>` aimed at a 127.0.0.1
/// listener reach it from the shipped panel, in a panel that is in a real
/// window?
///
/// Why this is not a swift-testing test: the `swift test` corpus found that
/// media elements issue no request at all in a window-less panel, with or
/// without containment (`networkState` 3, no error), so "zero connections"
/// there proves nothing about containment; and attaching an `NSWindow` inside
/// `swift test` killed the test process. This check gives the panel a real
/// borderless window, in this process, where the media machinery can run.
///
/// The verdict needs the controls and the shipped arm:
/// - control: the same media elements, given a `natter-canvas:` kit URL (the
///   one origin the shipped panel permits), must fire `loadstart` in this
///   window. No internal API is needed, so the check controls with the
///   shipped panel itself. If they do not, media loading is not running here
///   and the result is UNPROVEN, never PASS.
/// - shipped: the same elements aimed at the listener, as markup and as page
///   script (`.load()`, `.play()`), leave the listener with zero connections.
///
/// A second control, added because the kit URL is itself CSP-blocked (the
/// policy has no `media-src`, so it falls back to `default-src 'none'`; the
/// control elements end with `error` 4): a plain, uncontained `WKWebView` in
/// the same window, given the same listener URLs, must reach the listener.
/// Without it a pass would show only that media elements start loading, not
/// that this window lets a media request through to a socket.
@MainActor
func checkMedia(offscreen: Bool) async throws -> Bool {
    let listener = try LoopbackListener()
    defer { listener.stop() }
    let control = listener.connectFromHere()
    let alive = await waitFor(seconds: 2) { listener.connections >= 1 }
    print("[media] 127.0.0.1:\(listener.port) native control connect: \(control ? "ok" : "failed"), "
        + "listener recorded \(listener.connections) connection(s)")
    guard alive else {
        print("[media] FAIL: the listener never saw the control connection, so zero would prove nothing")
        return false
    }

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let panel = try await CanvasPanel.make()
    let window = MediaWindow(offscreen: offscreen)
    defer { window.close() }
    window.host(panel.webView)
    print("[media] window \(window.describe)")
    guard await window.settle(panel.webView) else {
        print("[media] FAIL: the panel's web view never reported a window")
        return false
    }

    // Control: the shipped panel, media elements aimed at the kit.
    let kit = CanvasPolicy.kitURL("theme.css")?.absoluteString ?? ""
    let controlResult = try await runMediaPage(on: panel, name: "media-control", audio: kit, video: kit)
    print("[media] control page saw: \(describeElements(controlResult))")
    let controlLoads = loadstartFired(controlResult)
    let controlRuns = controlLoads.audio && controlLoads.video
    print("[media] control (natter-canvas: kit URL): audio loadstart=\(controlLoads.audio) "
        + "video loadstart=\(controlLoads.video) -> \(controlRuns ? "media loading runs" : "NO LOADING")")

    // Shipped arm: the same elements aimed at the listener.
    let base = "http://127.0.0.1:\(listener.port)"
    let before = listener.connections
    let shipped = try await runMediaPage(
        on: panel, name: "media-shipped", audio: base + "/audio.mp3", video: base + "/video.mp4")
    try? await Task.sleep(for: .milliseconds(500))
    let fromPage = listener.connections - before
    print("[media] shipped page saw: \(describeElements(shipped))")
    print("[media] connections from the shipped panel: \(fromPage)")

    let plain = await plainWebViewControl(in: window, listener: listener, base: base)
    print("[media] second control, uncontained plain WKWebView in the same window: \(plain) connection(s) from the page")

    guard controlRuns, plain > 0 else {
        print("[media] UNPROVEN: media loading did not run in this window (kit loadstart \(controlRuns), uncontained "
            + "web view reached the listener \(plain > 0)), so \(fromPage) connection(s) from the shipped panel "
            + "shows nothing about containment")
        return false
    }
    let ok = fromPage == 0
    print("[media] \(ok ? "PASS" : "FAIL"): shipped panel recorded \(fromPage) connection(s), control proved media loads")
    return ok
}

/// Loads a document with `<audio>` and `<video>` elements pointed at `audio`
/// and `video`, then runs the same page script on it: it also builds one
/// element of each in script, and calls `.load()` and `.play()` on all four.
@MainActor
private func runMediaPage(on panel: CanvasPanel, name: String, audio: String, video: String) async throws -> JSONValue {
    try panel.setDocument(mediaDocument(audio: audio, video: video), named: name)
    guard await panel.load(document: name) == .finished else { throw CLIError("canvas-check: \(name) did not load") }
    return try await panel.evaluate(
        mediaScript, arguments: ["audio": .string(audio), "video": .string(video)], timeout: .seconds(10))
}

private func mediaDocument(audio: String, video: String) -> String {
    "<!doctype html><html><head><meta charset=\"utf-8\"><title>media</title></head><body>"
        + "<audio id=\"markup-audio\" src=\"\(attribute(audio))\" preload=\"auto\"></audio>"
        + "<video id=\"markup-video\" src=\"\(attribute(video))\" preload=\"auto\"></video>"
        + "</body></html>"
}

/// Shared by the panel and the uncontained web view. Reports, per element, the
/// events it fired, `networkState`, `readyState` and `error.code`.
private let mediaScript: StaticString = """
    const watch = ['loadstart', 'error', 'abort', 'stalled', 'suspend', 'emptied', 'loadedmetadata'];
    const made = { audio: new Audio(), video: document.createElement('video') };
    made.audio.src = audio;
    made.video.src = video;
    document.body.appendChild(made.video);
    const subjects = [
      ['audio', made.audio], ['video', made.video],
      ['markupAudio', document.getElementById('markup-audio')], ['markupVideo', document.getElementById('markup-video')],
    ];
    const tracked = subjects.map(([label, element]) => {
      const events = [];
      for (const name of watch) element.addEventListener(name, () => events.push(name));
      return [label, element, events];
    });
    for (const [label, element] of tracked) {
      element.preload = 'auto';
      element.load();
      element.play().catch(() => {});
    }
    await new Promise((resolve) => setTimeout(resolve, 2000));
    const out = {};
    for (const [label, element, events] of tracked) {
      out[label] = events.join(',') + ' | networkState=' + element.networkState
        + ' readyState=' + element.readyState + ' error=' + (element.error ? element.error.code : 'none');
      out[label + 'Loadstart'] = events.includes('loadstart');
    }
    return out;
    """

private func loadstartFired(_ value: JSONValue) -> (audio: Bool, video: Bool) {
    guard case .object(let fields) = value else { return (false, false) }
    return (fields["audioLoadstart"] == .bool(true), fields["videoLoadstart"] == .bool(true))
}

/// The per-element lines, without the `...Loadstart` flags the verdict reads.
private func describeElements(_ value: JSONValue) -> String {
    guard case .object(let fields) = value else { return "\(value)" }
    return describe(.object(fields.filter { !$0.key.hasSuffix("Loadstart") }))
}

private func attribute(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
}

/// An uncontained `WKWebView` (no content rules, no CSP, default network
/// settings) in the same window, with the same markup and script. Returns the
/// listener connections it caused, or -1 if it could not be set up.
@MainActor
private func plainWebViewControl(in window: MediaWindow, listener: LoopbackListener, base: String) async -> Int {
    let plain = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    window.host(plain)
    guard await window.settle(plain) else { return -1 }
    let before = listener.connections
    plain.loadHTMLString(mediaDocument(audio: base + "/audio.mp3", video: base + "/video.mp4"), baseURL: nil)
    try? await Task.sleep(for: .milliseconds(300))
    guard await waitFor(seconds: 5, { !plain.isLoading }) else { return -1 }
    _ = try? await plain.callAsyncJavaScript(
        mediaScript.description, arguments: ["audio": base + "/audio.mp3", "video": base + "/video.mp4"],
        in: nil, contentWorld: .page)
    try? await Task.sleep(for: .milliseconds(500))
    return listener.connections - before
}

// MARK: - the window

/// A small borderless window that hosts one web view at a time. On screen it
/// sits in the bottom-right corner of the main display; `--offscreen` puts it
/// far outside every display, which is how the check records whether that is
/// enough for media to load.
@MainActor
private final class MediaWindow {
    private let window: NSWindow
    private let size = NSSize(width: 320, height: 240)
    let describe: String

    init(offscreen: Bool) {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = offscreen
            ? NSPoint(x: -20_000, y: -20_000)
            : NSPoint(x: screen.maxX - size.width, y: screen.minY)
        window = NSWindow(
            contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        describe = "borderless \(Int(size.width))x\(Int(size.height)) at (\(Int(origin.x)), \(Int(origin.y))) "
            + (offscreen ? "OFF-SCREEN" : "ON-SCREEN")
        window.orderFrontRegardless()
    }

    func host(_ view: WKWebView) {
        window.contentView = view
        view.frame = NSRect(origin: .zero, size: size)
        window.orderFrontRegardless()
    }

    /// Waits until the view is in the window, then a beat for WebKit to hear of it.
    func settle(_ view: WKWebView) async -> Bool {
        let inWindow = await waitFor(seconds: 3) { view.window === window }
        try? await Task.sleep(for: .milliseconds(300))
        print("[media] view in window: \(inWindow); window visible: \(window.isVisible); "
            + "occlusion visible: \(window.occlusionState.contains(.visible))")
        return inWindow
    }

    func close() {
        window.contentView = nil
        window.orderOut(nil)
        window.close()
    }
}

import Darwin
import Foundation
import NatterCanvas
import NatterProtocol
import NatterSupport

/// `natter canvas-check [listener|runaway|media|all]` (natter#206 phase A, ADR
/// 0019 item 9 "Where the tests live"): the containment checks that need a
/// real local listener, a runaway page or a real window, run by
/// scripts/verify-canvas.sh.
///
/// - listener: a page's plain `fetch` and plain `<img>` aimed at a 127.0.0.1
///   listener this process opens are blocked; the listener records zero
///   connections from the page. Only those two benign requests; every other
///   request kind is natter#220's.
/// - runaway: a `while(true){}` page is caught by the heartbeat and
///   recovered with the kill selector, after which the panel answers again.
/// - media (natter#220, CanvasMediaCheck.swift): `<audio src>` and
///   `<video src>` aimed at the listener, in a panel inside a real window,
///   reach it zero times; a control proves media loading runs in that window.
///   `media --offscreen` places the window outside every display.
///
/// Prints one line per observation and a VERDICT line; exits 1 on a failure.
@MainActor
func runCanvasCheck(_ args: [String]) async throws {
    let which = args.first ?? "all"
    guard ["listener", "runaway", "media", "all"].contains(which) else {
        throw CLIError("canvas-check: unknown check '\(which)' (listener|runaway|media|all)")
    }
    printSwitchReport()
    var passed = true
    if which == "listener" || which == "all" { passed = try await checkListener() && passed }
    if which == "runaway" || which == "all" { passed = try await checkRunaway() && passed }
    if which == "media" || which == "all" {
        passed = try await checkMedia(offscreen: args.dropFirst().contains("--offscreen")) && passed
    }
    print("VERDICT: \(passed ? "PASS" : "FAIL")")
    if !passed { throw ExitCode(1) }
}

@MainActor
private func printSwitchReport() {
    let a = PrivateWebKit.availability()
    print("[webkit] private selectors present: peerConnectionSetter=\(a.peerConnectionSetter) "
        + "loadsFromNetworkSetter=\(a.loadsFromNetworkSetter) killAndReset=\(a.killAndReset) "
        + "webProcessIdentifier=\(a.webProcessIdentifier)")
}

// MARK: - listener

@MainActor
private func checkListener() async throws -> Bool {
    let listener = try LoopbackListener()
    defer { listener.stop() }
    let control = listener.connectFromHere()
    let alive = await waitFor(seconds: 2) { listener.connections >= 1 }
    print("[listener] 127.0.0.1:\(listener.port) native control connect: \(control ? "ok" : "failed"), "
        + "listener recorded \(listener.connections) connection(s)")
    guard alive else {
        print("[listener] FAIL: the listener never saw the control connection, so zero would prove nothing")
        return false
    }
    let panel = try await CanvasPanel.make()
    defer { panel.close() }
    print("[listener] panel switches: peerConnectionDisabled=\(panel.privateSwitches.peerConnectionDisabled) "
        + "networkLoadsDisabled=\(panel.privateSwitches.networkLoadsDisabled) "
        + "domPasteRequestsDisabled=\(panel.privateSwitches.domPasteRequestsDisabled)")
    guard await panel.load(template: .selftest) == .finished else {
        print("[listener] FAIL: the self-test page did not load")
        return false
    }
    let seen = try await panel.evaluate("""
        const out = {};
        try { const r = await fetch(base + '/fetch'); out.fetch = 'reached, status ' + r.status; }
        catch (e) { out.fetch = 'blocked (' + e.name + ')'; }
        const timeout = new Promise((resolve) => setTimeout(() => resolve('no callback'), 3000));
        out.img = await Promise.race([timeout, new Promise((resolve) => {
          const img = new Image();
          img.onload = () => resolve('reached, loaded');
          img.onerror = () => resolve('blocked (error event)');
          img.src = base + '/img.png';
          document.body.appendChild(img);
        })]);
        return out;
        """, arguments: ["base": .string("http://127.0.0.1:\(listener.port)")], timeout: .seconds(8))
    try? await Task.sleep(for: .milliseconds(500))
    let fromPage = listener.connections - 1
    print("[listener] page saw: \(describe(seen))")
    print("[listener] connections from the page: \(fromPage) -> \(fromPage == 0 ? "PASS" : "FAIL")")
    return fromPage == 0
}

// MARK: - runaway

@MainActor
private func checkRunaway() async throws -> Bool {
    let policy = CanvasHeartbeatPolicy(interval: .milliseconds(500), timeout: .seconds(1))
    let panel = try await CanvasPanel.make(heartbeat: policy)
    defer { panel.close() }
    var events: [(Duration, CanvasPanelEvent)] = []
    let clock = ContinuousClock()
    let start = clock.now
    panel.onEvent = { events.append((clock.now - start, $0)) }
    guard await panel.load(template: .selftest) == .finished, let spinningPID = panel.webProcessIdentifier else {
        print("[runaway] FAIL: the self-test page did not load")
        return false
    }
    print("[runaway] loaded on pid \(spinningPID); heartbeat answers: \(await panel.isResponsive())")
    _ = try await panel.evaluate("setTimeout(() => { while (true) {} }, 50); return true;")
    let armed = clock.now - start
    print("[runaway] armed while(true){} at \(ms(armed)); monitoring every \(policy.interval), timeout \(policy.timeout)")
    panel.startMonitoring()
    let settled = await waitFor(seconds: 20) { events.contains { $0.1 == .recovered || $0.1 == .recoveryFailed } }
    let recovered = events.contains { $0.1 == .recovered }
    panel.stopMonitoring()
    for (at, event) in events where at >= armed { print("[runaway]   +\(ms(at)) \(event)") }
    let answers = await panel.isResponsive()
    let newPID = panel.webProcessIdentifier
    let oldGone = await waitFor(seconds: 3) { kill(spinningPID, 0) != 0 }
    let killed = events.contains { if case .processKilled = $0.1 { true } else { false } }
    let ok = settled && recovered && killed && answers && newPID != spinningPID && oldGone
    print("[runaway] recovered: \(recovered), answers after: \(answers), pid \(spinningPID) -> "
        + "\(newPID.map(String.init) ?? "none"), old process gone: \(oldGone) -> \(ok ? "PASS" : "FAIL")")
    return ok
}

// MARK: - helpers

@MainActor
func waitFor(seconds: Double, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

private func ms(_ duration: Duration) -> String {
    let (seconds, attoseconds) = duration.components
    return "\(seconds * 1000 + attoseconds / 1_000_000_000_000_000) ms"
}

func describe(_ value: JSONValue) -> String {
    guard case .object(let fields) = value else { return "\(value)" }
    return fields.keys.sorted().map { key in
        if case .string(let text) = fields[key] { return "\(key): \(text)" }
        return "\(key): \(String(describing: fields[key]))"
    }.joined(separator: "; ")
}

/// A TCP listener on 127.0.0.1 that counts accepted connections and answers
/// nothing. It exists for the duration of one check.
final class LoopbackListener: @unchecked Sendable {
    // Unchecked: `count` and `stopped` are only touched under `lock`; `fd`
    // and `port` are immutable after init.
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var count = 0
    private var stopped = false

    var connections: Int { lock.withLock { count } }

    init() throws {
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { throw CLIError("canvas-check: socket() failed") }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socketFD, $0, length) == 0 && listen(socketFD, 16) == 0 && getsockname(socketFD, $0, &length) == 0
            }
        }
        guard bound else {
            close(socketFD)
            throw CLIError("canvas-check: could not listen on 127.0.0.1")
        }
        fd = socketFD
        port = UInt16(bigEndian: address.sin_port)
        Thread { [self] in acceptLoop() }.start()
    }

    private func acceptLoop() {
        var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while !lock.withLock({ stopped }) {
            guard poll(&poller, 1, 100) > 0 else { continue }
            let client = accept(fd, nil, nil)
            if client >= 0 {
                lock.withLock { count += 1 }
                close(client)
            }
        }
        close(fd)
    }

    /// One connection from natter itself, proving the listener is reachable.
    func connectFromHere() -> Bool {
        let client = socket(AF_INET, SOCK_STREAM, 0)
        guard client >= 0 else { return false }
        defer { close(client) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = port.bigEndian
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    func stop() {
        lock.withLock { stopped = true }
    }
}

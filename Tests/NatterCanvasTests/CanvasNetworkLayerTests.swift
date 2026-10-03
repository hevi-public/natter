import Darwin
import Foundation
@testable import NatterCanvas
import Testing

/// ADR 0019 item 2(a): each of the three network layers blocks the same two
/// plain requests (one `fetch`, one `<img>`) to a 127.0.0.1 listener on its
/// own, so removing any one of them is caught here rather than hidden by the
/// other two. The control arm, with no layer, shows the listener is
/// reachable from a page at all. Only these two benign requests are made;
/// every other request kind is natter#220's. `natter canvas-check` runs the
/// full configuration against its own listener.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CanvasNetworkLayerTests {
    /// Connections the page made, after its two requests settled.
    static func pageConnections(layers: CanvasNetworkLayers) async throws -> Int {
        let listener = try TestListener()
        defer { listener.stop() }
        let panel = CanvasPanel(
            kit: .bundled(), rules: try await CanvasContentRules.compiled(),
            heartbeat: .standard, layers: layers)
        defer { panel.close() }
        try #require(await panel.load(template: .selftest) == .finished)
        _ = try await panel.evaluate("""
            try { await fetch(base + '/fetch'); } catch (e) {}
            const timeout = new Promise((resolve) => setTimeout(resolve, 3000));
            await Promise.race([timeout, new Promise((resolve) => {
              const img = new Image();
              img.onload = resolve;
              img.onerror = resolve;
              img.src = base + '/img.png';
              document.body.appendChild(img);
            })]);
            return true;
            """, arguments: ["base": .string("http://127.0.0.1:\(listener.port)")], timeout: .seconds(8))
        try? await Task.sleep(for: .milliseconds(300))
        return listener.connections
    }

    @Test("with no layer, both requests reach the listener (the control)")
    func controlReachesListener() async throws {
        #expect(try await Self.pageConnections(layers: []) >= 2)
    }

    @Test(
        "each network layer alone blocks a plain fetch and a plain img to 127.0.0.1", .tags(.security),
        arguments: [
            ("rule list", CanvasNetworkLayers.ruleList), ("CSP header", .cspHeader),
            ("loadsFromNetwork off", .loadsFromNetworkOff), ("all three", .all),
        ] as [(String, CanvasNetworkLayers)])
    func eachLayerBlocks(name: String, layers: CanvasNetworkLayers) async throws {
        #expect(try await Self.pageConnections(layers: layers) == 0, "\(name)")
    }
}

/// A 127.0.0.1 TCP listener that counts accepted connections and answers nothing.
final class TestListener: @unchecked Sendable {
    // Unchecked: `count` and `stopped` are only touched under `lock`.
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var count = 0
    private var stopped = false

    var connections: Int { lock.withLock { count } }

    init() throws {
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        try #require(socketFD >= 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socketFD, $0, length) == 0 && listen(socketFD, 16) == 0 && getsockname(socketFD, $0, &length) == 0
            }
        }
        if !bound { close(socketFD) }
        try #require(bound)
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

    func stop() {
        lock.withLock { stopped = true }
    }
}

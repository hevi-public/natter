import Foundation
@testable import NatterCanvas
import NatterProtocol
import Testing

/// natter#220, WebTransport (added 2026-10-09). `WebTransport` is defined on
/// the shipped page, and it speaks HTTP/3 over QUIC, which is UDP. The page
/// realm's closed-by-layers case is `CanvasEscapeCorpusTests`'
/// `webtransport-script` probe; this suite adds what that table's runner
/// cannot express: an iframe realm, each layer alone, and the
/// `.shippedPlusLockdown` variant. Each arm aims
/// `new WebTransport('https://127.0.0.1:<port>/wt')` at a UDP listener the
/// test opened and counts the datagrams that arrive. Nothing outside the
/// machine is contacted, and the handshake never completes: the listener
/// answers nothing, so the page's `ready` only ever times out or rejects.
///
/// Measured 2026-10-09 (macOS 27.0.1), by dropping layers the way
/// `CanvasNetworkLayerTests.eachLayerBlocks` does: with no network layer the
/// QUIC client sends its Initial packets (6 datagrams in 2 s); the content
/// rule list alone and `loadsFromNetwork = NO` alone let them all through;
/// only the CSP header (`connect-src` falls back to `'none'`) stops them, and
/// `ready` then rejects with `WebTransportError` before any datagram. So for
/// WebTransport the CSP is the one load-bearing layer. Lockdown Mode removes
/// the constructor altogether.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct CanvasWebTransportEscapeTests {
    /// One WebTransport session from `realm` (`page`, or an `about:blank`
    /// iframe's realm, which inherits the page's CSP), and how its `ready` went.
    static let probe: StaticString = """
        const scope = realm === 'page' ? window : (() => {
          const frame = document.createElement('iframe');
          document.body.appendChild(frame);
          return frame.contentWindow;
        })();
        if (typeof scope.WebTransport === 'undefined') return { api: 'undefined' };
        try {
          const wt = new scope.WebTransport(url);
          wt.closed.catch(() => {});
          const outcome = await Promise.race([
            wt.ready.then(() => 'ready', (e) => 'rejected ' + e.name),
            new Promise((resolve) => setTimeout(() => resolve('timeout'), 2000))]);
          try { wt.close(); } catch (e) {}
          return { api: 'function', constructed: true, outcome };
        } catch (e) { return { api: 'function', constructed: false, error: e.name + ': ' + e.message }; }
        """

    struct Outcome: CustomStringConvertible {
        var datagrams = 0
        var api = "", outcome = ""
        var description: String { "api \(api), outcome \(outcome), \(datagrams) datagrams" }
    }

    /// Runs the probe once on a fresh panel and UDP listener.
    static func observe(
        _ variant: CanvasWebRTCVariant = .shipped, layers: CanvasNetworkLayers, realm: String = "page"
    ) async throws -> Outcome {
        let udp = try TestUDPListener()
        defer { udp.stop() }
        let panel = try await CanvasWebRTCEscapeTests.panel(variant, layers: layers)
        defer { panel.close() }
        let result = try await panel.evaluate(probe, arguments: [
            "url": .string("https://127.0.0.1:\(udp.port)/wt"), "realm": .string(realm),
        ], timeout: .seconds(8))
        // The control's first datagram arrives at once; this bounds the wait for the rest.
        _ = await CanvasTest.until(seconds: 1) { udp.datagrams >= 1 }
        try? await Task.sleep(for: .milliseconds(300))
        var outcome = Outcome(datagrams: udp.datagrams)
        if case .string(let api)? = CanvasEscapeCorpusTests.field("api", of: result) { outcome.api = api }
        if case .string(let text)? = CanvasEscapeCorpusTests.field("outcome", of: result) { outcome.outcome = text }
        if case .string(let text)? = CanvasEscapeCorpusTests.field("error", of: result) { outcome.outcome = "threw \(text)" }
        return outcome
    }

    /// An `about:blank` iframe inherits the page's CSP, the one layer that
    /// closes WebTransport, so a realm that did not would reopen QUIC.
    @Test(
        "WebTransport from an iframe realm sends no datagram to 127.0.0.1 under the three layers, and does with none (the control)",
        .tags(.security))
    func iframeRealmIsClosed() async throws {
        let realm = "about:blank iframe"
        let control = try await Self.observe(layers: [], realm: realm)
        #expect(control.api == "function", "control from \(realm): \(control)")
        #expect(control.datagrams >= 1, "control from \(realm): QUIC should reach the listener, \(control)")
        let real = try await Self.observe(layers: .all, realm: realm)
        #expect(real.datagrams == 0, "all layers from \(realm): \(real)")
        #expect(real.outcome == "rejected WebTransportError", "all layers from \(realm): \(real)")
    }

    /// Which layer closes it, one at a time. Not containment, since
    /// production always has all three; it pins that the CSP is the only
    /// one that does, so a WebKit change in either direction shows up.
    @Test("only the CSP header closes WebTransport; the rule list and loadsFromNetwork = NO, alone or together, do not (observation)")
    func eachLayerAlone() async throws {
        let ruleList = try await Self.observe(layers: .ruleList)
        #expect(ruleList.datagrams >= 1, "rule list alone: \(ruleList)")
        let networkOff = try await Self.observe(layers: .loadsFromNetworkOff)
        #expect(networkOff.datagrams >= 1, "loadsFromNetwork = NO alone: \(networkOff)")
        let bothButCSP = try await Self.observe(layers: [.ruleList, .loadsFromNetworkOff])
        #expect(bothButCSP.datagrams >= 1, "rule list and loadsFromNetwork = NO together: \(bothButCSP)")
        let csp = try await Self.observe(layers: .cspHeader)
        #expect(csp.datagrams == 0, "CSP header alone: \(csp)")
        #expect(csp.outcome == "rejected WebTransportError", "CSP header alone: \(csp)")
    }

    /// No control can reach with the constructor gone, so this is an
    /// observation, as `lockdownIsOn` in `CanvasLockdownSpikeTests` is.
    @Test("under shipped + Lockdown, WebTransport is undefined in the page and an iframe realm, and nothing is sent (observation)")
    func lockdownRemovesWebTransport() async throws {
        for realm in ["page", "about:blank iframe"] {
            let seen = try await Self.observe(.shippedPlusLockdown, layers: .all, realm: realm)
            #expect(seen.api == "undefined", "\(realm): \(seen)")
            #expect(seen.datagrams == 0, "\(realm): \(seen)")
        }
    }
}

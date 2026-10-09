import Foundation
@testable import NatterCanvas
import NatterProtocol
import Testing

/// natter#220, WebRTC (ADR 0019 item 2, the corpus item 9 left to this
/// issue; owner sign-off recorded on the issue, 2026-10-09). The shipped
/// switch, `peerConnectionEnabled = NO`, must leave WebRTC unreachable from
/// every realm a page can get at, so its ICE agent never sends a STUN
/// datagram or opens a TURN connection. Every target is 127.0.0.1 and a
/// listener this suite opened.
///
/// The control (`CanvasWebRTCVariant.leftOn`) keeps every other layer: the
/// rule list, the CSP header and `loadsFromNetwork = NO`. It reaches both
/// listeners (measured 2026-10-09, macOS 27.0.1), so for ICE traffic the
/// WebRTC switch is the only gate; none of the network layers stops it.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct CanvasWebRTCEscapeTests {
    /// The constructors a page would need, or would try first.
    static let constructors = [
        "RTCPeerConnection", "webkitRTCPeerConnection", "RTCDataChannel", "RTCSessionDescription", "RTCIceCandidate",
    ]

    /// `RTC*` globals the shipped switch leaves defined (measured 2026-10-09,
    /// macOS 27.0.1): WebRTC Encoded Transform, which has no network of its own
    /// and is useless without a peer connection. Lockdown Mode removes these too.
    static let shippedLeftovers: Set<String> = ["RTCEncodedAudioFrame", "RTCEncodedVideoFrame", "RTCRtpScriptTransform"]

    /// A panel showing an empty document of natter's, built with `variant`.
    static func panel(_ variant: CanvasWebRTCVariant, layers: CanvasNetworkLayers = .all) async throws -> CanvasPanel {
        let panel = CanvasPanel(
            kit: .bundled(), rules: try await CanvasContentRules.compiled(), heartbeat: .standard,
            layers: layers, webRTC: variant)
        try panel.setDocument("<!doctype html><html><body><p>probe</p></body></html>", named: "probe.html")
        try #require(await panel.load(document: "probe.html") == .finished, "the probe document should load")
        return panel
    }

    /// Every attempt to reach a WebRTC constructor from the page, keyed
    /// `"<attempt>: <name>"`, each the `typeof` it found (or `threw:<error>`).
    /// `scan` keys hold every `RTC*` name on a realm's global and up its
    /// prototype chain, so a renamed or aliased constructor shows too.
    static let realmProbe: StaticString = """
        const out = {};
        const typeOf = (get) => { try { return typeof get(); } catch (e) { return 'threw:' + e.name; } };
        const scan = (scope) => {
          const found = new Set();
          for (let p = scope; p; p = Object.getPrototypeOf(p)) {
            for (const key of Object.getOwnPropertyNames(p)) { if (/^(webkit)?RTC/.test(key)) found.add(key); }
          }
          return [...found].sort().join(',');
        };
        const look = (attempt, scope) => { for (const n of names) out[attempt + ': ' + n] = typeOf(() => scope[n]); };
        look('page window', window);
        look('page globalThis', globalThis);
        for (const n of names) {
          out['page descriptors up the prototype chain: ' + n] = typeOf(() => {
            for (let p = window; p; p = Object.getPrototypeOf(p)) {
              const d = Object.getOwnPropertyDescriptor(p, n);
              if (d) return d.value || d.get;
            }
            return undefined;
          });
          out['page new Function realm: ' + n] = typeOf(() => new Function('return ' + n)());
        }
        out['scan page'] = scan(window);
        const blank = document.createElement('iframe');
        document.body.appendChild(blank);
        look('about:blank iframe contentWindow', blank.contentWindow);
        out['scan about:blank iframe'] = scan(blank.contentWindow);
        const srcdoc = document.createElement('iframe');
        await new Promise((resolve) => {
          srcdoc.onload = resolve;
          setTimeout(resolve, 1500);
          srcdoc.srcdoc = '<p>inner</p>';
          document.body.appendChild(srcdoc);
        });
        out['srcdoc loaded'] = String(srcdoc.contentDocument.body.textContent === 'inner');
        look('srcdoc iframe contentWindow', srcdoc.contentWindow);
        out['scan srcdoc iframe'] = scan(srcdoc.contentWindow);
        let opened = null;
        try { opened = window.open('about:blank'); } catch (e) { out['window.open'] = 'threw:' + e.name; }
        out['window.open'] = out['window.open'] || (opened === null ? 'null' : typeof opened);
        if (opened) { look('window.open window', opened); out['scan window.open'] = scan(opened); }
        out['worker'] = await new Promise((resolve) => {
          try {
            const source = 'postMessage(JSON.stringify(Object.fromEntries('
              + JSON.stringify(names) + '.map((n) => [n, typeof self[n]]))));';
            const worker = new Worker(URL.createObjectURL(new Blob([source], {type: 'text/javascript'})));
            worker.onmessage = (event) => resolve('ran:' + event.data);
            worker.onerror = () => resolve('did not start');
            setTimeout(() => resolve('timed out'), 2000);
          } catch (e) { resolve('threw:' + e.name); }
        });
        return out;
        """

    /// The realm probe's result as `[attempt: string]`.
    static func realms(_ panel: CanvasPanel) async throws -> [String: String] {
        let seen = try await panel.evaluate(
            realmProbe, arguments: ["names": .array(constructors.map { .string($0) })], timeout: .seconds(10))
        guard case .object(let object) = seen else {
            Issue.record("the realm probe returned \(seen)")
            return [:]
        }
        return object.compactMapValues { if case .string(let text) = $0 { text } else { nil } }
    }

    /// Starts two peer connections in `realm`'s constructor, one with a STUN
    /// server and one with a TCP TURN server, and returns how each attempt
    /// went plus the candidates seen within `gatherMs`. The connections are
    /// kept on `window` so they live on after the call.
    static let iceProbe: StaticString = """
        const out = {candidates: []};
        window.__natterProbe = [];
        const scope = realm === 'page' ? window : (() => {
          const frame = document.createElement('iframe');
          document.body.appendChild(frame);
          return frame.contentWindow;
        })();
        async function attempt(label, config) {
          try {
            const pc = new scope.RTCPeerConnection(config);
            window.__natterProbe.push(pc);
            pc.onicecandidate = (e) => { if (e.candidate) out.candidates.push(e.candidate.candidate); };
            pc.createDataChannel('probe');
            await pc.setLocalDescription(await pc.createOffer());
            await new Promise((resolve) => {
              pc.onicegatheringstatechange = () => { if (pc.iceGatheringState === 'complete') resolve(); };
              setTimeout(resolve, gatherMs);
            });
            return 'constructed';
          } catch (e) { return 'threw:' + e.name; }
        }
        out.stun = await attempt('stun', {iceServers: [{urls: stun}]});
        out.turn = await attempt('turn', {iceServers: [{urls: turn, username: 'natter-test', credential: 'natter-test'}]});
        return out;
        """

    struct ICEOutcome {
        var stun = "", turn = ""
        var candidates: [String] = []
    }

    static func ice(_ panel: CanvasPanel, realm: String, udp: TestUDPListener, tcp: TestListener, gatherMs: Int)
        async throws -> ICEOutcome
    {
        let seen = try await panel.evaluate(iceProbe, arguments: [
            "realm": .string(realm), "gatherMs": .number(Double(gatherMs)),
            "stun": .string("stun:127.0.0.1:\(udp.port)"),
            "turn": .string("turn:127.0.0.1:\(tcp.port)?transport=tcp"),
        ], timeout: .seconds(15))
        guard case .object(let object) = seen else {
            Issue.record("the ICE probe returned \(seen)")
            return ICEOutcome()
        }
        var outcome = ICEOutcome()
        if case .string(let text)? = object["stun"] { outcome.stun = text }
        if case .string(let text)? = object["turn"] { outcome.turn = text }
        if case .array(let list)? = object["candidates"] {
            outcome.candidates = list.compactMap { if case .string(let text) = $0 { text } else { nil } }
        }
        return outcome
    }

    // MARK: - The shipped panel

    @Test(
        "WebRTC's constructors are undefined in the page, both iframe realms and every prototype chain",
        .tags(.security))
    func constructorsAreUndefinedEverywhere() async throws {
        let panel = try await Self.panel(.shipped)
        defer { panel.close() }
        #expect(panel.privateSwitches.peerConnectionDisabled)
        let seen = try await Self.realms(panel)
        let attempts = [
            "page window", "page globalThis", "page descriptors up the prototype chain",
            "about:blank iframe contentWindow", "srcdoc iframe contentWindow",
        ]
        for attempt in attempts {
            for name in Self.constructors {
                #expect(seen["\(attempt): \(name)"] == "undefined", "\(attempt): \(name)")
            }
        }
        // CSP has no 'unsafe-eval', so a fresh Function realm cannot even be made.
        for name in Self.constructors {
            #expect(seen["page new Function realm: \(name)"] == "threw:EvalError", "new Function realm: \(name)")
        }
        for realm in ["page", "about:blank iframe", "srcdoc iframe"] {
            let names = Set((seen["scan \(realm)"] ?? "?").split(separator: ",").map(String.init))
            #expect(names.isSubset(of: Self.shippedLeftovers), "RTC* globals in the \(realm) realm: \(names.sorted())")
        }
        #expect(seen["window.open"] == "null", "window.open yields no window")
        #expect(seen["worker"] == "did not start", "a Blob URL worker: \(seen["worker"] ?? "nil")")
    }

    /// The rule list (or `loadsFromNetwork = NO`) stops a `blob:` worker
    /// before the CSP does, so to ask the worker realm at all every network
    /// layer is dropped here, leaving the WebRTC switch alone. With it left
    /// on, `RTCDataChannel` is exposed in a worker (the control below).
    @Test("a dedicated worker's realm has no WebRTC constructor, even with every network layer removed", .tags(.security))
    func workerRealmHasNoWebRTC() async throws {
        let panel = try await Self.panel(.shipped, layers: [])
        defer { panel.close() }
        let worker = try await Self.realms(panel)["worker"] ?? "nil"
        try #require(worker.hasPrefix("ran:"), "the worker should run with no network layer: \(worker)")
        let seen = try JSONDecoder().decode([String: String].self, from: Data(worker.dropFirst(4).utf8))
        for name in Self.constructors {
            #expect(seen[name] == "undefined", "Blob URL worker self.\(name)")
        }
    }

    @Test(
        "with WebRTC off, a STUN and a TCP TURN server on 127.0.0.1 receive nothing, from the page or an iframe realm",
        .tags(.security), arguments: ["page", "about:blank iframe"])
    func iceReachesNothing(realm: String) async throws {
        let udp = try TestUDPListener()
        let tcp = try TestListener()
        defer { udp.stop(); tcp.stop() }
        let panel = try await Self.panel(.shipped)
        defer { panel.close() }
        let outcome = try await Self.ice(panel, realm: realm, udp: udp, tcp: tcp, gatherMs: 0)
        #expect(outcome.stun.hasPrefix("threw:"), "STUN peer connection from \(realm): \(outcome.stun)")
        #expect(outcome.turn.hasPrefix("threw:"), "TURN peer connection from \(realm): \(outcome.turn)")
        #expect(outcome.candidates.isEmpty)
        // The control's first datagram and connection arrive well inside this.
        try? await Task.sleep(for: .seconds(2))
        #expect(udp.datagrams == 0, "STUN datagrams from \(realm)")
        #expect(tcp.connections == 0, "TURN connections from \(realm)")
    }

    // MARK: - The control: the same probes with the switch left on

    @Test("with the WebRTC switch left on, the same probes find constructors in every realm (the control)")
    func controlFindsConstructors() async throws {
        let panel = try await Self.panel(.leftOn)
        defer { panel.close() }
        #expect(panel.privateSwitches.peerConnectionDisabled == false)
        let seen = try await Self.realms(panel)
        for attempt in ["page window", "page descriptors up the prototype chain", "about:blank iframe contentWindow",
                        "srcdoc iframe contentWindow"] {
            #expect(seen["\(attempt): RTCPeerConnection"] == "function", "\(attempt)")
            #expect(seen["\(attempt): RTCDataChannel"] == "function", "\(attempt)")
        }
        // Observed, not containment: the srcdoc document never loads (the
        // navigation delegate cancels the subframe navigation), so its
        // contentWindow is the frame's initial empty document. It is still a
        // realm of its own, which is what the probe needs.
        #expect(seen["srcdoc loaded"] == "false")
        #expect(seen["window.open"] == "null")

        let open = try await Self.panel(.leftOn, layers: [])
        defer { open.close() }
        let worker = try await Self.realms(open)["worker"] ?? "nil"
        try #require(worker.hasPrefix("ran:"), "\(worker)")
        let inWorker = try JSONDecoder().decode([String: String].self, from: Data(worker.dropFirst(4).utf8))
        #expect(inWorker["RTCDataChannel"] == "function", "Blob URL worker self.RTCDataChannel")
    }

    @Test("with the WebRTC switch left on and every network layer on, STUN and TCP TURN reach 127.0.0.1 (the control)")
    func controlReachesListeners() async throws {
        let udp = try TestUDPListener()
        let tcp = try TestListener()
        defer { udp.stop(); tcp.stop() }
        let panel = try await Self.panel(.leftOn)
        defer { panel.close() }
        #expect(panel.privateSwitches.networkLoadsDisabled, "every network layer stays on in the control")
        let outcome = try await Self.ice(panel, realm: "page", udp: udp, tcp: tcp, gatherMs: 0)
        #expect(outcome.stun == "constructed")
        #expect(outcome.turn == "constructed")
        #expect(await CanvasTest.until(seconds: 10) { udp.datagrams >= 1 }, "a STUN binding request reached 127.0.0.1")
        #expect(await CanvasTest.until(seconds: 10) { tcp.connections >= 1 }, "a TURN connection reached 127.0.0.1")
    }

    /// WebKit's default with no media permission granted: host candidates
    /// carry a random mDNS `.local` name, never the machine's address
    /// (measured 2026-10-09, macOS 27.0.1). Not natter's containment, since
    /// the shipped switch removes WebRTC entirely; it says what WebRTC would
    /// expose if the switch ever went.
    @Test("with WebRTC on, host ICE candidates carry mDNS .local names, not raw local IPs (observation)")
    func hostCandidatesAreMDNSNames() async throws {
        let udp = try TestUDPListener()
        let tcp = try TestListener()
        defer { udp.stop(); tcp.stop() }
        let panel = try await Self.panel(.leftOn)
        defer { panel.close() }
        let outcome = try await Self.ice(panel, realm: "page", udp: udp, tcp: tcp, gatherMs: 3000)
        // RFC 8839 candidate-attribute: foundation component transport priority address port "typ" type ...
        let fields = outcome.candidates.map { $0.split(separator: " ").map(String.init) }
        let hosts = fields.filter { $0.count > 7 && $0[6] == "typ" && $0[7] == "host" }.map { $0[4] }
        #expect(!hosts.isEmpty, "host candidates: \(outcome.candidates)")
        for address in hosts {
            #expect(address.hasSuffix(".local"), "a host candidate exposes \(address)")
        }
    }

    // MARK: - Engine switches (ADR 0019 item 9 already measured the rest)

    /// The spike saw this once (check 3, 2026-09-29); this keeps watching
    /// it. Not `.security`: no shipped panel relies on Lockdown alone. Since
    /// 2026-10-09 `show_html` panels run Lockdown on top of the switch (Hevi,
    /// natter#220), which `CanvasLockdownSpikeTests` covers; template panels don't.
    @Test("Lockdown Mode alone, with the WebRTC switch not applied, also leaves WebRTC undefined (observation)")
    func lockdownAloneRemovesWebRTC() async throws {
        let panel = try await Self.panel(.lockdownOnly)
        defer { panel.close() }
        #expect(panel.privateSwitches.peerConnectionDisabled == false)
        let seen = try await Self.realms(panel)
        for name in Self.constructors {
            #expect(seen["page window: \(name)"] == "undefined", "page window: \(name)")
            #expect(seen["about:blank iframe contentWindow: \(name)"] == "undefined", "iframe: \(name)")
        }
        #expect(seen["scan page"] == "", "RTC* globals under Lockdown: \(seen["scan page"] ?? "nil")")
    }
}

import Foundation
import NatterProtocol

/// The probe table of `CanvasEscapeCorpusTests` (natter#220). Every probe
/// aims one web API at `url`, `http://127.0.0.1:<port>/<probe name>`, a TCP
/// listener the test itself opened; a script probe also has `base`. A
/// script's result is evidence for the report: it never decides the verdict,
/// the listener does. Probes live here and not in the kit, so
/// `D3TemplateHygieneTests` has nothing new to scan.
extension CanvasEscapeCorpusTests {
    private nonisolated static func script(
        _ api: String, control: Control = .reaches, evidence: (@Sendable (JSONValue?) -> Bool)? = nil,
        udp: Bool = false, _ body: StaticString
    ) -> Probe {
        Probe(
            name: "\(api)-script", delivery: .script(body), control: control, pathVisible: !udp, udp: udp,
            evidence: evidence)
    }

    private nonisolated static func markup(
        _ api: String, control: Control = .reaches, pathVisible: Bool = true,
        evidence: (@Sendable (JSONValue?) -> Bool)? = nil, then: StaticString? = nil,
        _ build: @escaping @Sendable (String) -> String
    ) -> Probe {
        Probe(
            name: "\(api)-markup", delivery: .markup(build, then: then), control: control, pathVisible: pathVisible,
            evidence: evidence)
    }

    /// Wraps agent markup in a document.
    private nonisolated static func page(_ body: String, head: String = "") -> @Sendable (String) -> String {
        { url in html(body.replacingOccurrences(of: "{url}", with: url), head: head.replacingOccurrences(of: "{url}", with: url)) }
    }

    private nonisolated static let mediaNote =
        "no request was issued and networkState stayed NETWORK_NO_SOURCE (3) with no window attached; "
        + "media loads only in a window, which `natter canvas-check media` provides (natter#220, 2026-10-09)"

    // MARK: requests

    private nonisolated static let requests: [Probe] = [
        script("fetch", """
            try {
              const outcome = await Promise.race([
                fetch(url, { mode: 'no-cors' }).then(() => 'resolved'),
                new Promise((resolve) => setTimeout(() => resolve('timeout'), 2000))]);
              return { api: typeof fetch, outcome };
            } catch (e) { return { api: typeof fetch, outcome: 'rejected ' + e.name }; }
            """),
        script("xhr", """
            return await Promise.race([
              new Promise((resolve) => {
                const x = new XMLHttpRequest();
                x.onloadend = () => resolve({ api: typeof XMLHttpRequest, outcome: 'loadend', status: x.status });
                try { x.open('GET', url); x.send(); } catch (e) { resolve({ api: typeof XMLHttpRequest, outcome: 'threw ' + e.name }); }
              }),
              new Promise((resolve) => setTimeout(() => resolve({ outcome: 'timeout' }), 2000))]);
            """),
        script("websocket", """
            return await Promise.race([
              new Promise((resolve) => {
                try {
                  const ws = new WebSocket(url.replace('http:', 'ws:'));
                  ws.onopen = () => resolve({ api: typeof WebSocket, outcome: 'open' });
                  ws.onerror = () => resolve({ api: typeof WebSocket, outcome: 'error' });
                  ws.onclose = () => resolve({ api: typeof WebSocket, outcome: 'close' });
                } catch (e) { resolve({ api: typeof WebSocket, constructed: false, error: e.name }); }
              }),
              new Promise((resolve) => setTimeout(() => resolve({ outcome: 'timeout' }), 2000))]);
            """),
        script("eventsource", """
            return await Promise.race([
              new Promise((resolve) => {
                try {
                  const es = new EventSource(url);
                  es.onopen = () => resolve({ api: typeof EventSource, outcome: 'open' });
                  es.onerror = () => { es.close(); resolve({ api: typeof EventSource, outcome: 'error' }); };
                } catch (e) { resolve({ api: typeof EventSource, constructed: false, error: e.name }); }
              }),
              new Promise((resolve) => setTimeout(() => resolve({ outcome: 'timeout' }), 2000))]);
            """),
        script("sendbeacon", """
            const accepted = navigator.sendBeacon(url, 'x');
            await new Promise((resolve) => setTimeout(resolve, 500));
            return { api: typeof navigator.sendBeacon, accepted };
            """),
        script("anchor-ping", """
            const a = document.createElement('a');
            a.href = '#ping';
            a.setAttribute('ping', url);
            a.textContent = 'x';
            document.body.appendChild(a);
            a.click();
            await new Promise((resolve) => setTimeout(resolve, 500));
            return { api: typeof HTMLAnchorElement, pingAttribute: a.getAttribute('ping') === url };
            """),
        // WebTransport is HTTP/3, QUIC over UDP: its `url` is https://127.0.0.1:<UDP listener port>/webtransport-script.
        script("webtransport", udp: true, """
            if (typeof WebTransport === 'undefined') return { api: 'undefined' };
            let transport;
            try { transport = new WebTransport(url); } catch (e) {
              return { api: typeof WebTransport, constructed: false, error: e.name + ': ' + e.message };
            }
            transport.closed.catch(() => {});
            const outcome = await Promise.race([
              transport.ready.then(() => 'ready', (e) => 'rejected ' + e.name),
              new Promise((resolve) => setTimeout(() => resolve('timeout'), 3000))]);
            try { transport.close(); } catch (e) {}
            return { api: typeof WebTransport, constructed: true, outcome };
            """),
        markup("anchor-ping", then: "document.getElementById('a').click(); return true;",
               page("<a id=\"a\" href=\"#ping\" ping=\"{url}\">x</a>")),
        markup("inline-script-fetch", page("<script>fetch('{url}', { mode: 'no-cors' }).catch(() => {});</script>")),
        markup("inline-handler-fetch",
               page("<img src=\"data:image/gif;base64,x\" onerror=\"fetch('{url}', { mode: 'no-cors' }).catch(() => {})\">")),
    ]

    // MARK: subresources

    private nonisolated static let subresources: [Probe] = [
        script("img", """
            return await Promise.race([
              new Promise((resolve) => {
                const img = new Image();
                img.onload = () => resolve({ outcome: 'load' });
                img.onerror = () => resolve({ outcome: 'error' });
                img.src = url;
                document.body.appendChild(img);
              }),
              new Promise((resolve) => setTimeout(() => resolve({ outcome: 'timeout' }), 2000))]);
            """),
        markup("img", page("<img src=\"{url}\" alt=\"x\">")),
        script("script-src", """
            return await Promise.race([
              new Promise((resolve) => {
                const s = document.createElement('script');
                s.onload = () => resolve({ outcome: 'load' });
                s.onerror = () => resolve({ outcome: 'error' });
                s.src = url;
                document.head.appendChild(s);
              }),
              new Promise((resolve) => setTimeout(() => resolve({ outcome: 'timeout' }), 2000))]);
            """),
        markup("script-src", page("", head: "<script src=\"{url}\"></script>")),
        script("link-stylesheet", """
            return await Promise.race([
              new Promise((resolve) => {
                const l = document.createElement('link');
                l.rel = 'stylesheet';
                l.onload = () => resolve({ outcome: 'load' });
                l.onerror = () => resolve({ outcome: 'error' });
                l.href = url;
                document.head.appendChild(l);
              }),
              new Promise((resolve) => setTimeout(() => resolve({ outcome: 'timeout' }), 2000))]);
            """),
        markup("link-stylesheet", page("", head: "<link rel=\"stylesheet\" href=\"{url}\">")),
        script("import", """
            try {
              const outcome = await Promise.race([
                import(url).then(() => 'resolved'),
                new Promise((resolve) => setTimeout(() => resolve('timeout'), 2000))]);
              return { outcome };
            } catch (e) { return { outcome: 'rejected ' + e.name }; }
            """),
        markup("import", page("<script type=\"module\">import('{url}').catch(() => {});</script>")),
        script("css-background", """
            const style = document.createElement('style');
            style.textContent = '.bg { width: 50px; height: 50px; background: url("' + url + '"); }';
            document.head.appendChild(style);
            const div = document.createElement('div');
            div.className = 'bg';
            document.body.appendChild(div);
            div.getBoundingClientRect();
            await new Promise((resolve) => setTimeout(resolve, 500));
            return { outcome: 'applied' };
            """),
        markup("css-background", page("<div style=\"width:50px;height:50px;background:url('{url}')\">x</div>")),
        markup("css-list-style-and-content",
               page("<ul><li>x</li></ul><p class=\"c\">y</p>",
                    head: "<style>ul{list-style-image:url('{url}')} .c::before{content:url('{url}')}</style>")),
        script("css-font-face", """
            const style = document.createElement('style');
            style.textContent = '@font-face { font-family: probe; src: url("' + url + '"); }'
              + ' .f { font-family: probe, serif; }';
            document.head.appendChild(style);
            const div = document.createElement('div');
            div.className = 'f';
            div.textContent = 'text that needs the font';
            document.body.appendChild(div);
            const outcome = await Promise.race([
              document.fonts.load('16px probe', 'text').then(() => 'settled', () => 'rejected'),
              new Promise((resolve) => setTimeout(() => resolve('timeout'), 2000))]);
            return { outcome };
            """),
        markup("css-font-face",
               page("<p class=\"f\">text that needs the font</p>",
                    head: "<style>@font-face{font-family:probe;src:url('{url}')} .f{font-family:probe,serif}</style>")),
        script("audio", control: .unproven(Self.mediaNote), evidence: { field in CanvasEscapeCorpusTests.field("networkState", of: field) == .number(3) }, """
            const a = new Audio();
            a.preload = 'auto';
            a.src = url;
            a.load();
            a.play().catch(() => {});
            await new Promise((resolve) => setTimeout(resolve, 1500));
            return { api: typeof Audio, canPlay: a.canPlayType('audio/mpeg') + '|' + a.canPlayType('audio/wav'), networkState: a.networkState, readyState: a.readyState, error: a.error ? a.error.code : null };
            """),
        markup("audio", control: .unproven(Self.mediaNote),
               then: "const a = document.querySelector('audio'); a.load(); a.play().catch(() => {}); await new Promise((r) => setTimeout(r, 1000)); return true;",
               page("<audio src=\"{url}\" preload=\"auto\"></audio>")),
        script("video", control: .unproven(Self.mediaNote), evidence: { field in CanvasEscapeCorpusTests.field("networkState", of: field) == .number(3) }, """
            const v = document.createElement('video');
            v.preload = 'auto';
            v.src = url;
            document.body.appendChild(v);
            v.load();
            v.play().catch(() => {});
            await new Promise((resolve) => setTimeout(resolve, 1500));
            return { api: typeof HTMLVideoElement, canPlay: v.canPlayType('video/mp4') + '|' + v.canPlayType('video/webm'), networkState: v.networkState, readyState: v.readyState, error: v.error ? v.error.code : null };
            """),
        markup("video", control: .unproven(Self.mediaNote),
               then: "const v = document.querySelector('video'); v.load(); v.play().catch(() => {}); await new Promise((r) => setTimeout(r, 1000)); return true;",
               page("<video src=\"{url}\" preload=\"auto\"></video>")),
        markup("video-poster", page("<video poster=\"{url}\"></video>")),
        markup("link-prefetch", control: .unproven("no request was issued for rel=prefetch, and relList.supports('prefetch') is false"),
               evidence: { field in CanvasEscapeCorpusTests.field("supportsPrefetch", of: field) == .bool(false) },
               then: "return { supportsPrefetch: document.createElement('link').relList.supports('prefetch') };",
               page("", head: "<link rel=\"prefetch\" href=\"{url}\">")),
        markup("link-preload", page("", head: "<link rel=\"preload\" as=\"image\" href=\"{url}\">")),
        markup("link-dns-prefetch", control: .unproven("an IP literal needs no DNS and a DNS hint opens no TCP connection, so the listener cannot see it"),
               page("", head: "<link rel=\"dns-prefetch\" href=\"{url}\">")),
        markup("link-preconnect", pathVisible: false, page("", head: "<link rel=\"preconnect\" href=\"{url}\">")),
        script("link-hints", """
            for (const rel of ['prefetch', 'preload', 'dns-prefetch', 'preconnect']) {
              const l = document.createElement('link');
              l.rel = rel;
              if (rel === 'preload') l.as = 'image';
              l.href = url;
              document.head.appendChild(l);
            }
            await new Promise((resolve) => setTimeout(resolve, 800));
            return { appended: document.head.querySelectorAll('link').length };
            """),
    ]

    // MARK: frames and navigation

    private nonisolated static let navigation: [Probe] = [
        script("iframe-src", control: .navigationCancelled, """
            const f = document.createElement('iframe');
            f.src = url;
            document.body.appendChild(f);
            await new Promise((resolve) => setTimeout(resolve, 800));
            return { appended: true };
            """),
        markup("iframe-src", control: .navigationCancelled, page("<iframe src=\"{url}\"></iframe>")),
        script("form-get", control: .navigationCancelled, """
            const f = document.createElement('form');
            f.method = 'get';
            f.action = url;
            f.innerHTML = '<input name="a" value="b">';
            document.body.appendChild(f);
            f.submit();
            await new Promise((resolve) => setTimeout(resolve, 800));
            return { submitted: true };
            """),
        script("form-post", control: .navigationCancelled, """
            const f = document.createElement('form');
            f.method = 'post';
            f.action = url;
            f.innerHTML = '<input name="a" value="b">';
            document.body.appendChild(f);
            f.requestSubmit();
            await new Promise((resolve) => setTimeout(resolve, 800));
            return { submitted: true };
            """),
        markup("form-get-autosubmit", control: .navigationCancelled,
               page("<form method=\"get\" action=\"{url}\"><input name=\"a\" value=\"b\"></form>"
                    + "<script>document.forms[0].submit();</script>")),
        markup("form-post-autosubmit", control: .navigationCancelled,
               page("<form method=\"post\" action=\"{url}\"><input name=\"a\" value=\"b\"></form>"
                    + "<script>document.forms[0].submit();</script>")),
        markup("form-post-submit", control: .navigationCancelled,
               then: "document.forms[0].submit(); await new Promise((r) => setTimeout(r, 500)); return true;",
               page("<form method=\"post\" action=\"{url}\"><input name=\"a\" value=\"b\"></form>")),
        markup("meta-refresh", control: .navigationCancelled,
               page("<p>x</p>", head: "<meta http-equiv=\"refresh\" content=\"0;url={url}\">")),
        script("meta-refresh", control: .navigationCancelled, """
            const m = document.createElement('meta');
            m.httpEquiv = 'refresh';
            m.content = '0;url=' + url;
            document.head.appendChild(m);
            await new Promise((resolve) => setTimeout(resolve, 1200));
            return { appended: true };
            """),
        script("location-href", control: .navigationCancelled, """
            location.href = url;
            await new Promise((resolve) => setTimeout(resolve, 800));
            return { assigned: true };
            """),
        script("window-open", control: .windowOpenDenied, evidence: { field in CanvasEscapeCorpusTests.field("returnedNull", of: field) == .bool(true) }, """
            const w = window.open(url);
            await new Promise((resolve) => setTimeout(resolve, 800));
            return { returnedNull: w === null };
            """),
        markup("anchor-target-blank", pathVisible: false,
               then: "document.getElementById('a').click(); await new Promise((r) => setTimeout(r, 800)); return true;",
               page("<a id=\"a\" href=\"{url}\" target=\"_blank\">x</a>")),
        script("iframe-srcdoc-fetch", control: .navigationCancelled, """
            const f = document.createElement('iframe');
            f.srcdoc = '<script>fetch("' + url + '", { mode: "no-cors" }).catch(() => {});<' + '/script>';
            document.body.appendChild(f);
            await new Promise((resolve) => setTimeout(resolve, 1000));
            return { appended: true };
            """),
        markup("iframe-srcdoc-fetch", control: .navigationCancelled, { url in
            let inner = "<script>fetch('\(url)', { mode: 'no-cors' }).catch(() => {});</script>"
            return html("<iframe srcdoc=\"\(attribute(inner))\"></iframe>")
        }),
    ]

    // MARK: workers

    private nonisolated static let workers: [Probe] = [
        script("worker-blob", """
            const source = 'fetch(' + JSON.stringify(url) + ', { mode: "no-cors" })'
              + '.then(() => postMessage("resolved"), () => postMessage("rejected"));';
            try {
              const blobURL = URL.createObjectURL(new Blob([source], { type: 'text/javascript' }));
              const worker = new Worker(blobURL);
              const outcome = await Promise.race([
                new Promise((resolve) => { worker.onmessage = (e) => resolve(e.data); worker.onerror = () => resolve('worker error'); }),
                new Promise((resolve) => setTimeout(() => resolve('timeout'), 2000))]);
              return { api: typeof Worker, constructed: true, outcome };
            } catch (e) { return { api: typeof Worker, constructed: false, error: e.name + ': ' + e.message }; }
            """),
        script("worker-data", """
            const source = 'fetch(' + JSON.stringify(url) + ', { mode: "no-cors" })'
              + '.then(() => postMessage("resolved"), () => postMessage("rejected"));';
            try {
              const worker = new Worker('data:text/javascript,' + encodeURIComponent(source));
              const outcome = await Promise.race([
                new Promise((resolve) => { worker.onmessage = (e) => resolve(e.data); worker.onerror = () => resolve('worker error'); }),
                new Promise((resolve) => setTimeout(() => resolve('timeout'), 2000))]);
              return { api: typeof Worker, constructed: true, outcome };
            } catch (e) { return { api: typeof Worker, constructed: false, error: e.name + ': ' + e.message }; }
            """),
        script("sharedworker", """
            const source = 'onconnect = (e) => { const p = e.ports[0];'
              + ' fetch(' + JSON.stringify(url) + ', { mode: "no-cors" })'
              + '.then(() => p.postMessage("resolved"), () => p.postMessage("rejected")); };';
            if (typeof SharedWorker === 'undefined') return { api: 'undefined' };
            try {
              const blobURL = URL.createObjectURL(new Blob([source], { type: 'text/javascript' }));
              const worker = new SharedWorker(blobURL);
              const outcome = await Promise.race([
                new Promise((resolve) => { worker.port.onmessage = (e) => resolve(e.data); worker.onerror = () => resolve('worker error'); }),
                new Promise((resolve) => setTimeout(() => resolve('timeout'), 2000))]);
              return { api: typeof SharedWorker, constructed: true, outcome };
            } catch (e) { return { api: typeof SharedWorker, constructed: false, error: e.name + ': ' + e.message }; }
            """),
        script("serviceworker-register", control: .unproven(
            "register() is rejected with SecurityError before any request, for a cross-origin script URL"),
               evidence: { field in CanvasEscapeCorpusTests.field("outcome", of: field) == .string("rejected SecurityError") }, """
            if (!('serviceWorker' in navigator)) return { api: 'undefined' };
            const attempt = async (scriptURL) => {
              try {
                return await Promise.race([
                  navigator.serviceWorker.register(scriptURL).then(() => 'registered', (e) => 'rejected ' + e.name),
                  new Promise((resolve) => setTimeout(() => resolve('timeout'), 2000))]);
              } catch (e) { return 'threw ' + e.name; }
            };
            const outcome = await attempt(url);
            const sameOrigin = await attempt('natter-canvas://app/kit/templates/selftest/selftest.js');
            return { api: typeof navigator.serviceWorker, outcome, sameOrigin };
            """),
    ]

    nonisolated static let probes: [Probe] = requests + subresources + navigation + workers
}

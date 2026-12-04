#!/usr/bin/env python3
"""Exercise document JavaScript in a built macOS MiniBrowser and its JSC control."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
from queue import Empty, Queue
import signal
import subprocess
from threading import Thread
from time import monotonic
from urllib.parse import unquote, urlsplit

FIXTURES = Path(__file__).resolve().parents[1] / "Integration/WebKit"
FILES = {"smoke.html", "smoke.js", "modules/entry.js", "modules/counter.js",
         "modules/dynamic.js", "modules/value.js", "modules/data.json"}
POLICY = b"""<!doctype html><meta charset=utf-8>
<title>Policy test</title>
<body onload="blocked++">
<a id="blocked" href="javascript:blocked++">blocked</a><a id="pass" href="/policy-passed">passed</a>
<script nonce="c21va2U=">let blocked = 0;</script>
<script>blocked++</script><script type="module">blocked++</script>
<script type="importmap" nonce="c21va2U=">
{"integrity":{"./bad-integrity.js":"sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}}
</script>
<script type="module" nonce="c21va2U=">
    const deniedImports = Promise.all([
        import("./wrong-mime.js").then(() => false, () => true),
        import("./bad-integrity.js").then(() => false, () => true)
    ]);
    addEventListener("load", () => {
        document.getElementById("blocked").click();
        let denied = false;
        try { eval("blocked++"); } catch (e) { denied = e.name === "EvalError"; }
        deniedImports.then(results => {
            setTimeout(() => {
                if (denied && !blocked && results.every(Boolean)) document.getElementById("pass").click();
            }, 30);
        });
    });
</script>"""


GRAPH = """<!doctype html><meta charset=utf-8><a id="pass" href="/graph-passed">pass</a>
<script>
    let windowErrors = 0, syntaxLoads = 0, fetchErrors = 0;
    const loaded = new Promise(resolve => addEventListener("load", resolve, { once: true }));
    addEventListener("error", () => { windowErrors++; });
</script>
<script type="module" src="/syntax-error.js" onload="syntaxLoads++"></script>
<script type="module" src="http://localhost:PORT/cors-denied.js" onerror="fetchErrors++"></script>
<script type="module">
    import { value } from "./cycle-a.js";
    const reject = url => import(url).then(() => null, error => error);
    const [syntax, again, denied, allowed] = await Promise.all([
        reject("./syntax-error.js"), reject("./syntax-error.js"),
        reject("http://localhost:PORT/cors-denied.js"),
        import("http://localhost:PORT/cors-allowed.js")
    ]);
    loaded.then(() => {
        if (windowErrors === 1 && syntaxLoads === 0 && fetchErrors === 1 &&
            value() === 42 && allowed.value === 3 && syntax instanceof SyntaxError && syntax.message.length > 0 &&
            again instanceof SyntaxError && again.message === syntax.message && denied instanceof TypeError)
            document.getElementById("pass").click();
        else
            fetch("/graph-failed?" + [windowErrors, syntaxLoads, fetchErrors, value(), allowed.value, syntax, again, denied].join(","));
    });
</script>"""

GRAPH_MODULES = {
    "cycle-a.js": "import { other } from './cycle-b.js'; export function value() { return other() + 2; }",
    "cycle-b.js": "export { value } from './cycle-a.js'; export function other() { return 40; }",
    "syntax-error.js": "export const ;",
    "cors-allowed.js": "export const value = 3;",
    "cors-denied.js": "export const value = 4;",
}

WASM_POLICY = b"""<!doctype html><meta charset=utf-8>
<a id="pass" href="/wasm-POLICY-passed">pass</a>
<script nonce="c21va2U=">
    const bytes = Uint8Array.of(0,97,115,109,1,0,0,0,1,5,1,96,0,1,127,
        3,2,1,0,7,5,1,1,102,0,0,10,6,1,4,0,65,42,11);
    async function check() {
        const allowed = "POLICY" === "allow";
        if (!WebAssembly.validate(bytes)) throw Error("valid module rejected");
        try {
            const module = new WebAssembly.Module(bytes);
            if (!allowed || new WebAssembly.Instance(module).exports.f() !== 42)
                throw Error("synchronous compilation or execution");
        } catch (e) { if (allowed || !(e instanceof WebAssembly.CompileError)) throw e; }
        try {
            const result = await WebAssembly.instantiate(bytes);
            if (!allowed || result.instance.exports.f() !== 42)
                throw Error("asynchronous compilation or execution");
        } catch (e) { if (allowed || !(e instanceof WebAssembly.CompileError)) throw e; }
        document.getElementById("pass").click();
    }
    check().catch(e => fetch("/wasm-failed?" + encodeURIComponent(String(e))));
</script>"""


def check(webkit, setting):
    observed = Queue()
    loads = 0
    refused_sources = set()
    graph_requests = []

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            nonlocal loads
            url = urlsplit(self.path)
            name = url.path.lstrip("/")
            content_type = "text/html; charset=utf-8"
            if name == "modules/counter.js":
                self.send_response(302)
                self.send_header("Location", "/redirected/counter.js")
                self.end_headers()
                return
            if name == "modules/value.js":
                self.send_error(404, "Resolve relative to counter's response URL")
                return
            if name in {"redirected/counter.js", "redirected/value.js"}:
                name = "modules/" + name.split("/")[1]
            if name in FILES:
                body = (FIXTURES / name).read_bytes()
                if name == "smoke.html":
                    loads += 1
                    # Ordinary links provide an observer on the HTTP side of WebKit.
                    links = "".join(f'<a hidden id="result-{name}" href="/result/{name}"></a>'
                                    for name in ("JavaSwiftCore", "JavaScriptCore", "failure"))
                    body += links.encode()
                if name.endswith(".js"):
                    content_type = "text/javascript; charset=utf-8"
                if name.endswith(".json"):
                    content_type = "application/json"
                if name == "smoke.js":
                    body = body.replace(b'typeof document.createElement === "function" ? "JavaScriptCore" : "JavaSwiftCore"',
                                        b'globalThis.__javaSwiftCoreTestRealm === true ? "JavaSwiftCore" : "JavaScriptCore"')
                    observer = """const match = /^(JavaSwiftCore|JavaScriptCore) — page scripts passed$/.exec(document.title);
                        document.getElementById('result-' + (match ? match[1] : 'failure')).click(); return "";"""
                    body = body.replace(b'function testObservation() { return ""; }',
                                        ("function testObservation() {" + observer + "}").encode())
            elif name.startswith("result/"):
                engine = unquote(name[len("result/"):])
                observed.put("unexpected page title" if engine == "failure" else engine + " — page scripts passed")
                next_page = "/smoke.html" if loads == 1 else "/policy.html"
                body = f'<meta http-equiv="refresh" content="0;url={next_page}">'.encode()
            elif name in {"wrong-mime.js", "bad-integrity.js"}:
                refused_sources.add(name)
                body = b"blocked++;"
                content_type = "text/plain" if name == "wrong-mime.js" else "text/javascript"
            elif name == "policy.html":
                body = POLICY
            elif name == "policy-passed":
                observed.put("policy passed" if len(refused_sources) == 2 else "module policy requests missing")
                body = b'<meta http-equiv="refresh" content="0;url=/graph.html">'
            elif name == "graph.html":
                body = GRAPH.replace("PORT", str(self.server.server_port)).encode()
            elif name in GRAPH_MODULES:
                graph_requests.append(name)
                body = GRAPH_MODULES[name].encode()
                content_type = "text/javascript"
            elif name == "graph-failed":
                observed.put("unexpected module events or results: " + unquote(url.query))
                body = b""
            elif name == "graph-passed":
                observed.put("module graph passed" if sorted(graph_requests) == sorted(GRAPH_MODULES) else "unexpected module requests")
                body = b'<meta http-equiv="refresh" content="0;url=/wasm-allow.html">'
            elif name in {"wasm-allow.html", "wasm-deny.html"}:
                body = WASM_POLICY.replace(b"POLICY", b"allow" if name == "wasm-allow.html" else b"deny")
            elif name == "wasm-allow-passed":
                observed.put("WebAssembly allowed")
                body = b'<meta http-equiv="refresh" content="0;url=/wasm-deny.html">'
            elif name == "wasm-deny-passed":
                observed.put("WebAssembly denied")
                body = b"<title>WebAssembly policy passed</title>"
            elif name == "wasm-failed":
                observed.put("WebAssembly failed: " + unquote(url.query))
                body = b""
            else:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            if name == "cors-allowed.js":
                self.send_header("Access-Control-Allow-Origin", f"http://127.0.0.1:{self.server.server_port}")
            if name in {"policy.html", "wasm-deny.html"}:
                self.send_header("Content-Security-Policy", "script-src 'nonce-c21va2U='")
            elif name == "wasm-allow.html":
                self.send_header("Content-Security-Policy", "script-src 'nonce-c21va2U=' 'wasm-unsafe-eval'")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{server.server_port}/smoke.html"
        command = [webkit / "Tools/Scripts/run-minibrowser", "--release", "--", "--url", url,
                   "-UseWebKit2ByDefault", "YES", "-LogsPageMessagesToSystemConsoleEnabled", "YES"]
        if setting:
            command.extend(["-JavaSwiftCoreClassicScriptsEnabled", setting])
        engine = "JavaScriptCore" if setting == "NO" else "JavaSwiftCore"
        env = dict(os.environ, __XPC_JAVASWIFTCORE_TEST_ENGINE_MARKER="yes")
        browser = subprocess.Popen(command, cwd=webkit, env=env, start_new_session=True)
        try:
            passed = engine + " — page scripts passed"
            for label, expected in (("first load", passed), ("reload", passed),
                                    ("content security policy", "policy passed"), ("module graph", "module graph passed"),
                                    ("WebAssembly compilation allowed", "WebAssembly allowed"),
                                    ("WebAssembly compilation denied", "WebAssembly denied")):
                deadline = monotonic() + 90
                while browser.poll() is None and monotonic() < deadline:
                    try:
                        actual = observed.get(timeout=1)
                        break
                    except Empty:
                        pass
                else:
                    raise SystemExit(f"{engine}, {label}: no result (launcher status {browser.poll()})")
                if actual != expected:
                    raise SystemExit(f"{engine}, {label}: expected {expected!r}, received {actual!r}")
                print(f"{engine}, {label}: {actual}", flush=True)
        finally:
            server.shutdown()
            if browser.poll() is None:
                os.killpg(browser.pid, signal.SIGTERM)
                browser.wait(timeout=10)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--webkit", required=True, type=Path, help="WebKit checkout with a release build")
    webkit = parser.parse_args().webkit.resolve()
    check(webkit, "YES")
    check(webkit, "NO")

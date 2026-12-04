#!/usr/bin/env python3
"""Run background execution tests through macOS WK2 MiniBrowser."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
from queue import Queue, Empty
import signal
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import urlsplit

FIXTURES = Path(__file__).resolve().parents[1] / "Integration/WebKit/background-tests"
CASES = ("classic", "blob", "modules", "nested", "shared", "shared-module", "service", "service-module", "audio", "paint", "policy")


def check(webkit, engine, cases):
    observed = Queue()
    reported = set()
    result_lock = Lock()
    painted = Event()
    blocked_request = Event()
    legacy_paint = (FIXTURES / "paint.mjs").read_text().replace(
        'import { identity } from "./extra.mjs";', (FIXTURES / "extra.mjs").read_text().replace("export ", ""))

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            path = urlsplit(self.path).path
            parts = path.strip("/").split("/")
            mime = "text/html; charset=utf-8"
            if len(parts) == 3 and parts[:2] == ["background", "run"] and parts[2] in cases:
                case = parts[2]
                body = f"""<!doctype html><base href="/background/">
                    <meta http-equiv="refresh" content="30;url=/result/{case}/timeout">
                    <style>#tile {{ width: 96px; height: 96px; background-image: paint(swift-tile); }}</style>
                    <div id="tile"></div><title>{case}</title><a id="pass" href="/result/{case}/pass">Pass</a>
                    <a id="fail" href="/result/{case}/fail">Fail</a>
                    <script>const expected={json.dumps(engine)}, which={json.dumps(case)};
                    const baseURL="http://127.0.0.1:{self.server.server_port}/background/";
                    const legacyPaintSource={json.dumps(legacy_paint if engine == "JavaScriptCore" and case == "paint" else "")};</script>
                    <script type="module" src="check.mjs"></script>""".encode()
            elif path == "/background/blocked.js":
                blocked_request.set()
                mime = "text/javascript"
                body = b'postMessage("unexpected worker execution");'
            elif path == "/background/intercept":
                body = b"unexpected network response"
            elif path == "/background/wrong-mime.txt":
                body = b"throw new Error('should never run')"
                mime = "text/plain"
            elif len(parts) == 2 and parts[0] == "background" and (FIXTURES / parts[1]).is_file() and parts[1] not in (".", ".."):
                body = (FIXTURES / parts[1]).read_bytes()
                mime = "application/json" if parts[1].endswith(".json") else "text/javascript; charset=utf-8"
            elif len(parts) == 3 and parts[0] == "result" and parts[1] in cases:
                case, result = parts[1:]
                # A navigation can cancel an outstanding operation just as the
                # timeout fires. Only the first result advances the fixture.
                with result_lock:
                    if case in reported:
                        self.send_response(204)
                        self.end_headers()
                        return
                    reported.add(case)
                    observed.put((case, result))
                n = cases.index(case) + 1
                body = (f'<meta http-equiv="refresh" content="0;url=/background/run/{cases[n]}">' if n < len(cases) else "Finished").encode()
            else:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", mime)
            if path == "/background/run/policy":
                self.send_header("Content-Security-Policy", "worker-src 'none'")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{server.server_port}/background/run/{cases[0]}"
        command = [webkit / "Tools/Scripts/run-minibrowser", "--release", "--", "--url", url,
                   "-UseWebKit2ByDefault", "YES", "-LogsPageMessagesToSystemConsoleEnabled", "YES",
                   "-CSSPaintingAPIEnabled", "YES", "-JavaSwiftCoreClassicScriptsEnabled", "YES" if engine == "JavaSwiftCore" else "NO"]
        env = dict(os.environ, __XPC_JAVASWIFTCORE_TEST_ENGINE_MARKER="yes")
        browser = subprocess.Popen(command, cwd=webkit, env=env, start_new_session=True, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True, errors="replace")
        def read_console():
            for line in browser.stdout:
                print(line.rstrip(), flush=True)
                if "background-paint-callback " + engine in line:
                    painted.set()
        Thread(target=read_console, daemon=True).start()
        failed = []
        try:
            for case in cases:
                try:
                    name, result = observed.get(timeout=65)
                except Empty:
                    raise SystemExit(f"{engine} {case} produced no result (launcher {browser.poll()})")
                if name == "policy" and blocked_request.is_set():
                    result = "blocked source reached the server"
                if name == "paint" and result == "pass" and not painted.wait(2):
                    result = "paint callback was not observed"
                print(f"{engine} {name}: {result}", flush=True)
                if (name, result) != (case, "pass"):
                    failed.append(case)
        finally:
            server.shutdown()
            if browser.poll() is None:
                os.killpg(browser.pid, signal.SIGTERM)
                browser.wait(timeout=10)
        return failed


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--webkit", required=True, type=Path)
    parser.add_argument("--engine", choices=("JavaSwiftCore", "JavaScriptCore"))
    parser.add_argument("--case", choices=CASES, action="append")
    args = parser.parse_args()
    failures = []
    for engine in ([args.engine] if args.engine else ["JavaSwiftCore", "JavaScriptCore"]):
        failures.extend((engine, case) for case in check(args.webkit.resolve(), engine, args.case or CASES))
    if failures:
        raise SystemExit(f"Failed background checks: {failures}")

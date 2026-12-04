#!/usr/bin/env python3
"""Check JavaScriptCore linkage, loaded images, and VM use in the local macOS WebKit build."""
import argparse
import plistlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import re
import signal
import ssl
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Thread
from time import monotonic, sleep


def check_linkage(products, framework="JavaScriptCore"):
    """Inspect MiniBrowser and its local WebKit services even before a page loads."""
    def executable(bundle):
        with (bundle / "Contents/Info.plist").open("rb") as info:
            name = plistlib.load(info)["CFBundleExecutable"]
        return bundle / "Contents/MacOS" / name

    def loads(binary):
        # LC_ID_DYLIB is an image's own name. Include strong, weak and
        # re-exported dependencies in the check, across all architectures.
        load = False
        for line in subprocess.check_output(["otool", "-l", binary], text=True).splitlines():
            fields = line.split()
            if fields[:1] == ["cmd"]:
                load = fields[1] in {"LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB",
                                     "LC_LOAD_UPWARD_DYLIB", "LC_LAZY_LOAD_DYLIB"}
            elif load and fields[:1] == ["name"]:
                yield line.strip()[5:].rsplit(" (offset ", 1)[0]
                load = False

    images = [executable(products / "MiniBrowser.app"), executable(products / "com.apple.WebKit.WebContent.xpc")]
    images.extend(executable(bundle) for bundle in products.glob("com.apple.WebKit.*.xpc")
                  if bundle.name != "com.apple.WebKit.WebContent.xpc")
    seen, references = set(), set()
    while images:
        binary = images.pop().resolve()
        if binary in seen:
            continue
        seen.add(binary)
        for install_name in loads(binary):
            parts = Path(install_name).parts
            if f"{framework}.framework" in parts:
                references.add((binary.name, install_name))
                continue
            # Follow the same local products that run-minibrowser places on
            # dyld's framework/library search paths.
            framework_index = next((i for i in reversed(range(len(parts))) if parts[i].endswith(".framework")), None)
            local = products.joinpath(*parts[framework_index:]) if framework_index is not None else products / parts[-1]
            if local.is_file():
                images.append(local)
    for image, dependency in sorted(references):
        print(f"{image} loads {dependency}")
    if references:
        raise SystemExit(f"MiniBrowser's local binaries still link {framework}.")
    print(f"No {framework} framework load commands in {len(seen)} local browser binaries.")


PROBES = Path(__file__).resolve().parents[1] / "Integration/WebKit/tests"


def check_webgpu(webkit, directory):
    products = webkit / "WebKitBuild/Release"
    executable = directory / "WebGPURuntime"
    subprocess.run(["xcrun", "clang++", "-std=c++2b", "-fobjc-arc", "-fblocks", "-framework", "Foundation",
                    "-F", products, "-framework", "WebGPU", "-I", webkit / "Source/WebGPU/WebGPU",
                    "-I", products / "usr/local/include", PROBES / "WebGPURuntime.mm", "-o", executable], check=True)
    subprocess.run([executable, products], check=True, env=dict(os.environ, DYLD_FRAMEWORK_PATH=str(products),
                                                       DYLD_LIBRARY_PATH=str(products)))

def check_inspector_protocol(webkit, directory):
    products = webkit / "WebKitBuild/Release"
    executable = directory / "InspectorProtocol"
    subprocess.run(["xcrun", "clang++", "-std=c++2b", "-O2", "-DNDEBUG", "-fno-rtti",
                    "-I", products / "DerivedSources/WebInspectorProtocol", "-I", products / "usr/local/include",
                    "-L", products, "-lWebInspectorProtocol", "-lWebKitSupport", PROBES / "InspectorProtocol.cpp", "-o", executable], check=True)
    result = subprocess.run([executable, products], check=True, env=dict(os.environ, DYLD_LIBRARY_PATH=str(products)),
                            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    print(result.stdout, end="")
    if "worker.js:9:3: CONSOLE TRACE guest callback" not in result.stdout or "0: callback(worker.js:9:3)" not in result.stdout:
        raise SystemExit("Inspector did not print the guest stack and source location.")


def check_process_configuration(webkit, directory):
    products = webkit / "WebKitBuild/Release"
    executable = directory / "ProcessConfiguration"
    subprocess.run(["xcrun", "clang++", "-std=c++2b", "-O2", "-DNDEBUG", "-fno-rtti",
                    "-I", products / "DerivedSources/WebKitProcessConfiguration", "-I", products / "usr/local/include",
                    "-L", products, "-lWebKitProcessConfiguration", "-lWebKitSupport",
                    PROBES / "ProcessConfiguration.cpp", "-o", executable], check=True)
    for arguments in ([], ["--swift-only"]):
        subprocess.run([executable, *arguments], check=True, env=dict(os.environ, DYLD_LIBRARY_PATH=str(products)))


def check_swift_runtime(webkit, directory):
    products = webkit / "WebKitBuild/Release"
    headers = webkit / "WebKitBuild/JavaSwiftCore/EngineHeaders"
    executable = directory / "JavaSwiftCoreRuntime"
    subprocess.run(["xcrun", "clang++", "-std=c++2b", "-fobjc-arc", "-O2", "-DNDEBUG", "-fno-rtti",
                    "-I", products / "DerivedSources/JavaSwiftCore", "-I", products / "usr/local/include",
                    "-I", webkit / "WebKitBuild/JavaSwiftCore", "-I", webkit / "Source/JavaScriptCore/yarr", "-I", webkit / "Source/JavaScriptCore/API",
                    "-I", webkit / "Source/JavaScriptCore/inspector", "-I", webkit / "Source/JavaScriptCore/runtime",
                    "-I", headers, "-I", headers / "JavaScriptCore", "-I", products / "DerivedSources",
                    "-I", products / "DerivedSources/WebInspectorProtocol", "-F", products,
                    "-L", products, "-lJavaSwiftCore", "-lWebKitSupport", "-framework", "Foundation",
                    PROBES / "JavaSwiftCoreRuntime.mm", "-o", executable], check=True)
    subprocess.run([executable, products], check=True, env=dict(os.environ, DYLD_LIBRARY_PATH=str(products)))


def application_probe(products, directory, *, measure_vm):
    bundle = directory / "ApplicationEvaluation.app/Contents"
    executable = bundle / "MacOS/ApplicationEvaluation"
    executable.parent.mkdir(parents=True)
    with (bundle / "Info.plist").open("wb") as metadata:
        plistlib.dump({"CFBundleIdentifier": "org.webkit.JavaSwiftCore.ApplicationEvaluation",
                       "CFBundleExecutable": executable.name, "CFBundlePackageType": "APPL"}, metadata)
    state = directory / "ApplicationVMState.o"
    subprocess.run(["xcrun", "clang++", "-std=c++2b", "-F", products, "-I", products / "usr/local/include",
                    "-I", products.parent / "JavaSwiftCore/EngineHeaders", "-I", products / "DerivedSources",
                    "-c", PROBES / "ApplicationVMState.mm", "-o", state], check=True)
    subprocess.run(["xcrun", "clang", "-fobjc-arc", "-fblocks", "-framework", "Cocoa", "-F", products,
                    state, "-L", products, "-lJavaSwiftCore", "-lWebKitSupport", "-lc++",
                    "-framework", "WebKit", "-framework", "Security", PROBES / "ApplicationEvaluation.m", "-o", executable], check=True)
    if measure_vm:
        plugin = bundle / "PlugIns/ApplicationVMProbe.bundle/Contents"
        binary = plugin / "MacOS/ApplicationVMProbe"
        binary.parent.mkdir(parents=True)
        with (plugin / "Info.plist").open("wb") as metadata:
            plistlib.dump({"CFBundleIdentifier": "org.webkit.JavaSwiftCore.ApplicationVMProbe",
                           "CFBundleExecutable": binary.name, "CFBundlePackageType": "BNDL"}, metadata)
        subprocess.run(["xcrun", "clang++", "-std=c++2b", "-bundle", "-F", products, "-I", products / "usr/local/include",
                        state, "-L", products, "-lWebKitSupport", "-framework", "WebKit",
                        PROBES / "ApplicationVMProbe.mm", "-o", binary], check=True)
    return executable


def secure_loopback(server, directory):
    # The Cocoa probe trusts only this leaf at 127.0.0.1 for this one process.
    key, cert, der = (directory / name for name in ("server.key", "server.pem", "server.der"))
    config = directory / "certificate.cnf"
    config.write_text("[req]\ndistinguished_name=dn\nx509_extensions=extensions\n"
                      "[dn]\n[extensions]\nsubjectAltName=IP:127.0.0.1\n")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                    "-config", config, "-subj", "/CN=127.0.0.1", "-keyout", key, "-out", cert],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    subprocess.run(["openssl", "x509", "-in", cert, "-outform", "DER", "-out", der], check=True)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    return der


def web_processes(products):
    listing = subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True)
    processes = set()
    for line in listing.splitlines():
        fields = line.strip().split(maxsplit=1)
        if len(fields) == 2:
            path = Path(fields[1])
            if path.name == "com.apple.WebKit.WebContent.Development" and path.is_relative_to(products):
                processes.add(int(fields[0]))
    return processes


STATIC_PAGE = b'<!doctype html><title>VM check</title><p>Static HTML</p><img src="/pixel.svg">'

# The CSS image is requested only after the module, timer and two DOM callbacks
# have succeeded. The originating document remains alive for the debugger.
MODULE_PAGE = b"""<!doctype html><title>Module VM check</title>
<style>#passed { background-image: url('/pixel.svg') }</style>
<button id="button" onclick="this.id = 'clicked'">Run</button><p id="result">Result</p>
<script type="module" src="/main.mjs"></script>"""
MODULES = {
    "/main.mjs": b"""import { answer } from './answer.mjs';
const button = document.getElementById('button');
button.addEventListener('click', () => {
    if (answer === 42 && button.id === 'clicked')
        document.getElementById('result').id = 'passed';
});
setTimeout(() => button.click(), 0);""",
    "/answer.mjs": b"export const answer = 42;",
}


WORKER_PAGE = b"""<!doctype html><style>#passed {background-image: url('/pixel.svg')}</style>
<p id="result">Worker result</p><script>
const worker = new Worker('/worker.js');
worker.onmessage = e => { if (e.data === 42) document.getElementById('result').id = 'passed'; };
</script>"""

def background_page(script, markup=b""):
    return (b'<!doctype html><style>#passed {background-image:url("/pixel.svg")}</style>'
            + markup + b'<p id="result">Pending</p><script>'
            b'const pass = () => { document.getElementById("result").id = "passed"; };'
            + script + b'</script>')


IMPORT_MAP_PAGE = b"""<!doctype html><style>#passed {background-image:url('/pixel.svg')}</style>
<p id="result">Module result</p>
<script type="importmap">
{"imports":{"library":"/wrong.mjs","pkg/":"/bundle/","blocked":null},
 "scopes":{"/scoped/":{"library":"/answer.mjs"}},
 "integrity":{"/unsigned.mjs":"sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}}
</script><script type="module" src="/scoped/start.mjs"></script>"""
NAVIGATION_PAGE = b"""<!doctype html><style>#passed {background-image:url('/pixel.svg')}</style>
<a id="link" href="javascript:follow()">Follow</a><p id="result"></p>
<script>function follow() { document.getElementById("result").id = "passed"; return "link completion"; }
document.getElementById("link").click();</script>"""
NAVIGATION_RESULT_PAGE = b"""<!doctype html>
<iframe src="javascript:'%3Cimg%20src=%22PROBE_IMAGE%22%3E'"></iframe>"""
TRUSTED_NAVIGATION_PAGE = b"""<!doctype html><meta http-equiv="Content-Security-Policy"
    content="require-trusted-types-for 'script'">
<style>#passed {background-image:url('/pixel.svg')}</style>
<a id="link" href="javascript:didRun=true">Blocked</a><p id="result"></p>
<script>let didRun=false, rejected=false; document.getElementById('link').click();
const script = document.createElement('script');
try { script.textContent = 'didRun = true'; }
catch (e) { rejected = e instanceof TypeError && script.firstChild === null; }
document.documentElement.appendChild(script);
setTimeout(()=>{if(!didRun && rejected) document.getElementById('result').id='passed';},50);</script>"""


FORM_PAGE = br"""<!doctype html><style>
#one:valid + #two:invalid + #raw:valid + #mail:valid + #badmail:invalid + p {background-image:url('/pixel.svg')}
</style>
<input id="one" pattern="a|ab" value="ab"><input id="two" pattern="[[a-z]&amp;&amp;[^b]]+" value="abb">
<input id="raw" pattern="a)(b" value="x"><input id="mail" type="email" multiple value="a@b.test,c@d.test">
<input id="badmail" type="email" multiple value="a@b.test,bad"><p>Validation result</p>"""


CONSOLE_PAGE = b"""<!doctype html><style>#passed {background-image:url('/pixel.svg')}</style>
<p id=result>Console</p><script src="/console-source.js"></script>"""

DOM_PAGE = br"""<!doctype html><meta charset="utf-8">
<style>#passed {background-image:url('/pixel.svg')} #parent {width:89px;height:44px;overflow:hidden;border-top:3px solid;border-left:2px solid}
#first {display:block;width:117px;height:63px}</style>
<div id="parent" data-title="outside"><span id="first" data-empty=""></span><p id="result"></p></div><div id="orphan"><article><i id="kept-leaf"></i></article></div>
<script>
try {
    const parent = document.getElementById("parent"), first = parent.firstElementChild;
    const result = first.nextElementSibling;
    function check(value, label) { if (!value) throw Error(label); }
    check(document.nodeType === 9 && document.documentElement.nodeType === 1, "node types");
    check(document.ownerDocument === null && result.ownerDocument === document, "document identity");
    check(first === document.getElementById("first") && parent.lastElementChild === result &&
          result.previousElementSibling === first && first.parentElement === parent, "sibling identity");
    check(first.firstElementChild === null && parent.hasChildNodes() && parent.childElementCount === 2, "children");
    const live = parent.childNodes, matches = parent.querySelectorAll(":scope > *");
    check(live === parent.childNodes && matches !== parent.querySelectorAll(":scope > *") &&
          live instanceof NodeList && matches instanceof NodeList && !Array.isArray(matches), "NodeList identity");
    check(live.length === 2 && live[0] === first && matches.item(1) === result &&
          matches[2] === undefined && matches.item(-1) === null, "NodeList indices and item");
    const indexed = Object.getOwnPropertyDescriptor(live, "0");
    check(indexed.enumerable && indexed.configurable && !indexed.writable && indexed.value === first &&
          Object.keys(live).join(",") === "0,1" && !Reflect.deleteProperty(live, "0") &&
          !Reflect.defineProperty(live, "7", {value: 42}), "indexed property descriptors");
    let visits = 0;
    matches.forEach((value, index, collection) => { if (value === live[index] && collection === matches) visits++; });
    check(visits === 2 && [...matches][1] === result && [...live.keys()].join(",") === "0,1" &&
          [...matches.entries()][1][1] === result, "NodeList iterators");
    live.marker = 42;
    const temporary = parent.appendChild(document.createElement("em"));
    check(parent.childNodes.marker === 42 && live.length === 3 && live.item(2) === temporary &&
          matches.length === 2 && !(2 in matches), "live and static collections");
    parent.removeChild(temporary);
    check(live.length === 2 && !(2 in live), "live collection removal");
    let badSelector = false;
    try { parent.querySelectorAll("["); } catch (e) { badSelector = e.name === "SyntaxError"; }
    check(badSelector, "querySelectorAll syntax error");
    check(parent.clientWidth === 89 && parent.clientHeight === 44 && first.isConnected, "layout");
    check(parent.clientTop === 3 && parent.clientLeft === 2 &&
          parent.scrollWidth === 117 && parent.scrollHeight >= 63, "border and scroll geometry");
    check(document.baseURI === document.URL && first.baseURI === document.baseURI &&
          document.charset === document.characterSet && document.inputEncoding === document.charset, "URLs and encoding aliases");
    check(result.nodeName === "P" && result.tagName === "P" && result.localName === "p" &&
          result.namespaceURI === "http://www.w3.org/1999/xhtml" && result.prefix === null, "names");
    check(parent.hasAttributes() && parent.hasAttribute("DATA-TITLE") && parent.getAttribute("data-title") === "outside" &&
          first.getAttribute("missing") === null && first.getAttribute("data-empty") === "", "attributes");
    check(document.compatMode === "CSS1Compat" && document.contentType === "text/html" &&
          document.characterSet === "UTF-8" && document.documentURI === document.URL, "document metadata");
    let errors = 0;
    try { parent.hasAttribute(); } catch (e) { if (e instanceof TypeError) errors++; }
    let conversions = 0;
    try { parent.getAttribute.call({}, {toString() { conversions++; return "id"; }}); }
    catch (e) { if (e instanceof TypeError && conversions === 0) errors++; }
    check(errors === 2, "Web IDL arguments and receivers");
    const doctype = document.doctype, root = document.documentElement;
    check(document.firstChild === doctype && doctype.nodeType === 10 && doctype.name === "html" &&
          doctype.publicId === "" && doctype.systemId === "" && doctype.parentNode === document &&
          doctype.nextSibling === root && root.previousSibling === doctype, "document type and root identity");
    const detached = document.createTextNode("\uD800"), comment = document.createComment("signal");
    check(detached.nodeType === 3 && detached.nodeName === "#text" && detached.data.charCodeAt(0) === 0xd800 &&
          detached.length === 1 && detached.parentNode === null && !detached.isConnected &&
          comment.nodeType === 8 && comment.length === 6 && comment.ownerDocument === document, "detached character data");
    check(detached.appendData("!") === undefined && detached.length === 2, "appendData");
    detached.data = null;
    check(detached.data === "" && detached.length === 0, "legacy null conversion");
    detached.data = undefined;
    check(detached.nodeValue === "undefined", "undefined DOMString");
    first.textContent = "inside";
    const text = first.firstChild;
    check(text === first.lastChild && text.parentNode === first && text.parentElement === first &&
          text.previousElementSibling === null && text.nodeValue === "inside" && text.isConnected, "connected text identity");
    text.nodeValue = "changed";
    check(first.textContent === "changed" && text.data === "changed", "native text mutation");
    first.textContent = undefined;
    check(first.firstChild === null && text.parentNode === null && text.nodeValue === "changed", "detached wrapper lifetime");
    const fragment = document.createDocumentFragment();
    fragment.textContent = "fragment";
    check(fragment.nodeType === 11 && fragment.firstChild.parentNode === fragment && fragment.childElementCount === 0 &&
          fragment.querySelector("div") === null && fragment.getElementById("missing") === null, "document fragment");
    let registryReads = 0;
    const made = document.createElement("AsIdE", { get customElementRegistry() { registryReads++; return null } });
    made.id = "built";
    check(made.localName === "aside" && registryReads === 1 && !made.isConnected, "native element creation");
    check(fragment.appendChild(made) === made && fragment.getElementById("built") === made &&
          made.appendChild(comment) === comment && made.insertBefore(text, comment) === text, "tree insertion");
    check(made.contains(text) && !made.contains(null) && made.isSameNode(made) && !made.isSameNode(undefined) &&
          made.compareDocumentPosition(comment) === 20 && text.isEqualNode(document.createTextNode("changed")), "node comparisons");
    let composedReads = 0, rootErrors = 0;
    check(text.getRootNode({ get composed() { ++composedReads; return true; } }) === fragment &&
          comment.getRootNode(null) === fragment && detached.getRootNode() === detached &&
          root.getRootNode() === document && composedReads === 1, "root node identity and options");
    try { text.getRootNode(1); } catch (e) { if (e instanceof TypeError) ++rootErrors; }
    try { text.getRootNode({ get composed() { throw "composed"; } }); } catch (e) { if (e === "composed") ++rootErrors; }
    check(rootErrors === 2, "root node dictionary conversion");
    check(made.replaceChild(detached, text) === text && made.firstChild === detached &&
          made.removeChild(comment) === comment && comment.parentNode === null, "tree replacement and removal");
    check(parent.appendChild(fragment) === fragment && fragment.firstChild === null &&
          document.getElementById("built") === made && made.isConnected, "connect document fragment");
    const script = document.createElement("script");
    script.textContent = "globalThis.nativeScriptRan = document.getElementById('built').firstChild.data;";
    parent.appendChild(script);
    check(nativeScriptRan === "undefined", "script started by native insertion");
    const leaf = document.getElementById("kept-leaf");
    document.getElementById("orphan").textContent = "";
    check(leaf.parentNode && leaf.parentNode.localName === "article" &&
          leaf.parentNode.firstChild === leaf && !leaf.isConnected, "retain unwrapped detached ancestor");
    const detachedContainer = document.createDocumentFragment();
    detachedContainer.appendChild(leaf.parentNode);
    check(leaf.parentNode.parentNode === detachedContainer, "detached tree reparenting");
    parent.appendChild(detachedContainer);
    check(leaf.isConnected && leaf.parentNode.parentNode === parent, "release detached root on reconnection");
    const img = document.createElement("img"), button = document.createElement("button");
    const label = document.createElement("label"), other = document.createElement("img");
    check(img.alt === "" && button.name === "" && !button.disabled && img.title === "", "missing reflected attributes");
    img.alt = "\uD800";
    img.border = null;
    img.src = "/picture-\uD800.svg";
    label.htmlFor = { toString() { return "built"; } };
    button.name = null;
    button.disabled = "false";
    const item = document.createElement("li"), source = document.createElement("source");
    item.value = { valueOf() { return "0xFFFFFFFF"; } };
    source.width = 4294967301.75;
    check(item.value === -1 && item.getAttribute("value") === "-1" &&
          source.width === 5 && source.getAttribute("width") === "5", "integer Web IDL reflection");
    let integerError = false;
    try { item.value = 1n; } catch (error) { integerError = error instanceof TypeError; }
    check(integerError && item.value === -1, "failed number conversion left the attribute intact");
    check(img.getAttribute("alt").charCodeAt(0) === 0xD800 && img.border === "" &&
          img.getAttribute("src").endsWith("\uFFFD.svg") && img.src === document.URL + "picture-%EF%BF%BD.svg" &&
          label.getAttribute("for") === "built" && button.name === "null" && button.hasAttribute("disabled"), "reflected conversions");
    button.disabled = 0;
    button.title = "title";
    script.defer = true;
    check(!button.hasAttribute("disabled") && button.getAttribute("title") === "title" && script.hasAttribute("defer"), "native reflection");
    const proto = Object.getPrototypeOf(img), alt = Object.getOwnPropertyDescriptor(proto, "alt");
    let coerced = false, wrongBrand = false;
    try { alt.set.call(button, { toString() { coerced = true; return "wrong"; } }); }
    catch (error) { wrongBrand = error instanceof TypeError; }
    check(proto === Object.getPrototypeOf(other) && !("alt" in button) && wrongBrand && !coerced &&
          alt.enumerable && alt.configurable && alt.get.call(img) === img.alt, "HTML interface receivers");
    let mutationErrors = 0;
    for (const [op, type] of [[() => made.appendChild(parent), "HierarchyRequestError"],
            [() => parent.removeChild(detached), "NotFoundError"], [() => document.createElement("<"), "InvalidCharacterError"]]) {
        try { op(); } catch (e) { if (e instanceof DOMException && e.name === type) mutationErrors++; }
    }
    try { made.appendChild({}); } catch (e) { if (e instanceof TypeError) mutationErrors++; }
    check(mutationErrors === 4, "DOM mutation errors");
    let conversionsBeforeBrand = 0;
    try { parent.getAttribute.call(comment, { toString() { conversionsBeforeBrand++; return "id" } }); }
    catch (e) { if (!(e instanceof TypeError)) throw e; }
    check(conversionsBeforeBrand === 0 && typeof comment.click === "undefined", "character data receiver");
    let cdataDenied = false;
    try { document.createCDATASection("html"); } catch (e) { cdataDenied = e instanceof DOMException && e.name === "NotSupportedError"; }
    check(cdataDenied, "HTML CDATA exception");
    result.id = "passed";
} catch(e) { fetch("/probe-failed/"+encodeURIComponent(String(e))); }
</script>"""


APPLICATION_PAGE = b"""<!doctype html><style>#passed {background-image:url('/pixel.svg')} body > p[id=result]:not(:empty) {width:41px}</style>
<script type="importmap">{"imports":{"page-only":"/world-module.mjs"}}</script>
<p id="result">Application script</p><script>const pageToken = {n:injectedAtStart + 3};</script>"""
SOURCE_PAGE = b"""<html xmlns="http://www.w3.org/1999/xhtml"><head>
<link rel="stylesheet" href="/blocking.css" />
<script type="importmap">{"imports":{"mapped":"/answer.mjs"}}</script>
<script type="speculationrules">{"prefetch":[{"source":"list","urls":["/speculative-document"]},
{"source":"document","where":{"href_matches":"/speculative/:chapter([0-9]+)"},"eagerness":"immediate"}]}</script>
<script>const steps = ['inline'];</script>
<script src="/classic-source.js"></script></head><body><p id="result">Script sources</p>
<a href="/speculative/42">Prefetch</a><a href="/speculative/no">Skip</a>
<script>import('mapped').then(m => {
    if (document.contentType === 'application/xhtml+xml') {
        const data = document.createCDATASection('raw');
        const p = document.getElementById('result');
        p.appendChild(data);
        if (data.nodeType !== 4 || data.data !== 'raw' || p.lastChild !== data) throw Error('XML CDATA');
    }
    if ([...steps, m.answer].join(',') === 'inline,external,42')
        document.getElementById('result').id = 'passed';
});</script></body></html>"""
URL_PATTERN_PAGE = b"""<!doctype html><style>#passed {background-image:url('/pixel.svg')}</style>
<p id="result">Checking URLPattern</p>
<script src="/url-pattern-harness.js"></script><script src="/urlpatterntests.js"></script>"""
URL_PATTERN_WORKER = b"""
try {
    const p = new URLPattern({pathname:'/book/:chapter([0-9]+){/:part}?'});
    const a = p.exec('https://example.test/book/42');
    const b = p.exec('https://example.test/book/42/end');
    if (!a || !b || !p.hasRegExpGroups || a.pathname.groups.chapter !== '42'
        || !Object.hasOwn(a.pathname.groups,'part') || a.pathname.groups.part !== undefined
        || b.pathname.groups.part !== 'end' || p.test('https://example.test/book/abc'))
        throw Error('Worker URLPattern match or capture');
    postMessage(true);
} catch (error) { postMessage(String(error)); }
"""
BACKGROUND_PAGES = {
    "url-pattern": URL_PATTERN_PAGE,
    "url-pattern-control": URL_PATTERN_PAGE,
    "url-pattern-worker": background_page(b"""
const w = new Worker('/url-pattern-worker.js');
w.onmessage = e => {
    if (e.data === true) pass();
    else fetch('/probe-failed/'+encodeURIComponent(String(e.data)));
};
"""),
    "animation": background_page(b"""
const target = document.getElementById('target');
target.addEventListener('animationend', () => pass());
if (target.clientWidth > 0)
    setTimeout(() => { target.id = 'running'; }, 100);
""", markup=b'<style>@keyframes fade {from {opacity:.5} to {opacity:1}} '
            b'#running {animation:fade .05s}</style><div id="target">Animation</div>'),
    "selectors": background_page(b"""
const section = document.getElementById('scope');
const leaf = document.querySelector('main > section.group > span[data-probe]');
const closest = leaf.closest('main > :has(span[data-probe])');
if (closest !== section || !leaf.matches('section.group > [data-probe]') ||
    section.querySelector(':scope > [data-probe]') !== leaf ||
    document.querySelector('aside span, main .missing, main [data-probe]') !== leaf ||
    document.querySelector('main .missing') !== null || section.clientWidth !== 111)
    throw Error('selector matching');
leaf.id = 'changed';
if (section.clientWidth !== 127 || !section.matches(':has(> #changed)'))
    throw Error('selector invalidation');
const intrinsic = DOMException;
globalThis.DOMException = function() { throw Error('unexpected constructor'); };
let errors = 0;
for (const invoke of [() => leaf.closest('['), () => leaf.matches('['), () => section.querySelector('[')]) {
    try { invoke(); } catch (e) {
        if (e instanceof intrinsic && e instanceof Error && e.name === 'SyntaxError' &&
            e.code === intrinsic.SYNTAX_ERR && e.message.length) errors++;
    }
}
if (errors === 3) pass();
""", markup=b'<style>main>section.group:has(>span[data-probe]){width:111px}'
            b'main>section.group:has(>#changed){width:127px}</style>'
            b'<main><section id="scope" class="group"><span data-probe>Leaf</span></section></main>'),
    "worker-errors": background_page(b"""
let imported = false, runtime = false, syntax = false;
function finish() { if (imported && runtime && syntax) pass(); }
const importer = new Worker('/import-errors.js');
importer.onmessage = e => { imported = e.data === true; finish(); };
const throwing = new Worker('/uncaught.js');
throwing.onerror = e => { runtime = e.message.includes('uncaught worker error'); finish(); };
const broken = new Worker('/bad-syntax.js');
broken.onerror = () => { syntax = true; finish(); };
"""),
    "sources": SOURCE_PAGE,
    "sources-control": SOURCE_PAGE,
    "xml-sources": SOURCE_PAGE.replace(b"import('mapped')", b"import('/answer.mjs')"),
    "xml-sources-control": SOURCE_PAGE.replace(b"import('mapped')", b"import('/answer.mjs')"),
    "content-rule": APPLICATION_PAGE.replace(b"/pixel.svg", b"/original-pixel.svg"),
    "application": APPLICATION_PAGE,
    "script-messages": APPLICATION_PAGE,
    "script-messages-control": APPLICATION_PAGE,
    "manifest": APPLICATION_PAGE.replace(b"<style>", b"<link rel=manifest href='/app.webmanifest'><style>"),
    "manifest-control": APPLICATION_PAGE.replace(b"<style>", b"<link rel=manifest href='/app.webmanifest'><style>"),
    "heap": APPLICATION_PAGE,
    "memory-sampler": APPLICATION_PAGE,
    "memory-sampler-control": APPLICATION_PAGE,
    "heap-control": APPLICATION_PAGE,
    "application-control": APPLICATION_PAGE,
    "application-nojit-control": APPLICATION_PAGE.replace(b"injectedAtStart + 3", b"""injectedAtStart + new WebAssembly.Instance(
        new WebAssembly.Module(new Uint8Array([0,97,115,109,1,0,0,0,1,5,1,96,0,1,127,3,2,1,0,
            7,5,1,1,102,0,0,10,6,1,4,0,65,3,11]))).exports.f()"""),
    "webdriver": APPLICATION_PAGE,
    "webdriver-control": APPLICATION_PAGE,
    "webdriver-realms": APPLICATION_PAGE,
    "webdriver-realms-control": APPLICATION_PAGE,
    "webdriver-bidi": APPLICATION_PAGE,
    "webdriver-bidi-control": APPLICATION_PAGE,
    "inspector-control": APPLICATION_PAGE,
    "inspector-gc": APPLICATION_PAGE,
    "inspector-gc-control": APPLICATION_PAGE,
    "inspector-syntax": APPLICATION_PAGE,
    "inspector-syntax-control": APPLICATION_PAGE,
    "enum-options": background_page(b"""
(async () => {
    for (const [key,value] of [["mode","CORS"],["credentials","Include"],["cache","no_store"],["redirect",""],["referrerPolicy","ORIGIN"]]) {
        let rejected = false;
        try { await fetch("/delayed",{[key]:value}); } catch (e) { rejected = e.name === "TypeError"; }
        if (!rejected) throw Error(key);
    }
    let rejected = false;
    try { new Worker("/worker.js",{type:"Module"}); } catch(e) { rejected = e.name === "TypeError"; }
    if (!rejected) throw Error("worker type");
    const response = await fetch("/delayed",{credentials:"same-origin",mode:"cors",cache:"no-store",redirect:"follow",referrerPolicy:""});
    if (response.status !== 204) throw Error("valid fetch");
    pass();
})().catch(e => fetch("/probe-failed/"+encodeURIComponent(e.message)));
"""),
    "dom": DOM_PAGE,
    "dom-control": DOM_PAGE,
    "console": CONSOLE_PAGE,
    "console-control": CONSOLE_PAGE,
    "form": FORM_PAGE,
    "form-control": FORM_PAGE,
    "binary-body": background_page(b"""
(async () => {
    const storage = new Uint8Array([9,0,42,255,9]);
    const view = storage.subarray(1,4);
    const blobBytes = view.slice();
    const blob = new Blob(["A",blobBytes,new Blob([]),"Z"]);
    const dataView = new DataView(storage.buffer,1,3);
    Object.defineProperty(dataView,"buffer",{get() { throw Error("overridden buffer getter"); }});
    const response = new Response(dataView);
    const reply = fetch("/echo",{method:"POST",headers:{"X-Probe":"swift"},body:view});
    blobBytes.fill(8);
    const bytes = async r => Array.from(new Uint8Array(await r.arrayBuffer())).join(",");
    if (blob.size !== 5 || await bytes(blob) !== "65,0,42,255,90") throw Error("Blob snapshot");
    if (response.headers.has("Content-Type") || await bytes(response) !== "0,42,255") throw Error("Response byte range");
    if (await bytes(await reply) !== "0,42,255") throw Error("Fetch upload");
    if ((await new Blob().arrayBuffer()).byteLength !== 0) throw Error("empty Blob");
    pass();
})().catch(e=>fetch("/probe-failed/"+encodeURIComponent(e.name+" "+e.message)));
"""),
    "navigation": NAVIGATION_PAGE,
    "navigation-result": NAVIGATION_RESULT_PAGE,
    "navigation-result-control": NAVIGATION_RESULT_PAGE,
    "trusted-navigation": TRUSTED_NAVIGATION_PAGE,
    "trusted-navigation-control": TRUSTED_NAVIGATION_PAGE,
    "import-map": IMPORT_MAP_PAGE,
    "import-map-control": IMPORT_MAP_PAGE,
    "worker": WORKER_PAGE,
    "fetch": background_page(b"""
(async () => {
    const r = await fetch("/data.json"), a = r.clone(), b = a.clone();
    const [x,y,z] = await Promise.all([r.json(),a.text(),b.arrayBuffer()]);
    if (x.answer !== 42 || JSON.parse(y).answer !== 42 || !z.byteLength || !a.bodyUsed) throw Error("cloned body contents or consumption state");
    let refused=false;
    try { await a.text(); } catch(e) { refused=e instanceof TypeError; }
    if (!refused) throw Error("second body read did not reject with TypeError");
    if (r.headers.get("CONTENT-TYPE") !== "application/json") throw Error("response Content-Type");
    const headers=new Headers([["X-Probe","old"]]);
    headers.set("X-Probe","swift");
    if (!headers.has("x-probe") || Array.from(headers)[0][1] !== "swift") throw Error("header iteration");
    const reply = await fetch("/echo",{method:"POST",headers,body:new Uint8Array([0,42,255])});
    const echoed = new Uint8Array(await reply.arrayBuffer());
    if (!reply.ok || echoed.length!==3 || echoed[1]!==42 || echoed[2]!==255) throw Error("POST body echo");
    const c=new AbortController(), reason={cancelled:true};
    let signalled=false;
    c.signal.onabort=()=>{signalled=true;};
    const pending=fetch("/delayed",{signal:c.signal});
    c.abort(reason);
    try { await pending; } catch(e) { if(e===reason && signalled && c.signal.aborted) { pass(); return; } }
    throw Error("Fetch abort reason or event");
})().catch(e=>fetch("/probe-failed/"+encodeURIComponent(e.name+" "+e.message)));"""),
    "ports": background_page(b"""
const c = new MessageChannel(), other = new MessageChannel(), data = {bytes:new Uint8Array([41])};
data.self = data;
let rejected=false;
try { c.port2.postMessage(null,[data.bytes.buffer,data.bytes.buffer]); }
catch(e) { rejected=e.name === "DataCloneError" && data.bytes.byteLength === 1; }
other.port1.onmessage = e => { if (rejected && e.data === 42 && data.bytes.byteLength === 0) pass(); };
c.port1.onmessage = e => {
    if (e.data.self === e.data && e.data.port === e.ports[0]) e.data.port.postMessage(e.data.bytes[0]+1);
};
data.port=other.port2;
c.port2.postMessage(data,[other.port2,data.bytes.buffer]);"""),
    "worker-fetch": background_page(b"""
const c = new MessageChannel(), worker = new Worker("/reader.mjs", {type:"module"});
c.port1.onmessage = e => { if (e.data === 42) pass(); };
worker.postMessage(c.port2,[c.port2]);"""),
    "shared-worker": background_page(b"""
const w = new SharedWorker("/shared.js");
w.port.onmessage = e => { if (e.data === 42) pass(); };
w.port.postMessage(41);"""),
    "paint-worklet": background_page(
        b'CSS.paintWorklet.addModule("/paint.mjs").then(pass);',
        b'<div style="width:64px;height:64px;background-image:paint(tile)"></div>'),
    "audio-worklet": background_page(b"""
const context = new OfflineAudioContext(1,128,44100);
context.audioWorklet.addModule("/audio.mjs").then(async () => {
    const node = new AudioWorkletNode(context,"meter",{processorOptions:{value:0.5}});
    node.connect(context.destination);
    const buffer = await context.startRendering();
    if (buffer.getChannelData(0)[127] === 0.5) pass();
});"""),
    "service-routes": background_page(b"""
(async () => {
    await navigator.serviceWorker.register("/router.js");
    await navigator.serviceWorker.ready;
    if (!navigator.serviceWorker.controller)
        await new Promise(resolve => navigator.serviceWorker.addEventListener("controllerchange",resolve,{once:true}));
    const network = await fetch("/routed/book");
    const worker = await fetch("/handled/book");
    if (await network.text() !== "static route" || await worker.text() !== "fetch event")
        throw Error("Unexpected service worker route");
    pass();
})().catch(e => fetch("/probe-failed/"+encodeURIComponent(String(e))));
"""),
    "service-worker": background_page(b"""
(async () => {
    const reg = await navigator.serviceWorker.register("/service.js");
    const ready = await navigator.serviceWorker.ready;
    if (!navigator.serviceWorker.controller)
        await new Promise(resolve => navigator.serviceWorker.addEventListener("controllerchange",resolve,{once:true}));
    const channel = new MessageChannel();
    channel.port1.onmessage = async e => {
        const r = await fetch("/intercept");
        if (e.data === 42 && await r.text() === "Swift service worker") pass();
    };
    ready.active.postMessage(41,[channel.port2]);
})();"""),
}
BACKGROUND_PAGES["service-routes-control"] = BACKGROUND_PAGES["service-routes"]
BACKGROUND_PAGES["url-pattern-worker-control"] = BACKGROUND_PAGES["url-pattern-worker"]
BACKGROUND_PAGES["selectors-control"] = BACKGROUND_PAGES["selectors"]
BACKGROUND_PAGES["animation-control"] = BACKGROUND_PAGES["animation"]
BACKGROUND_PAGES["worker-errors-control"] = BACKGROUND_PAGES["worker-errors"]
BACKGROUND_PAGES["enum-options-control"] = BACKGROUND_PAGES["enum-options"]
BACKGROUND_PAGES["binary-body-control"] = BACKGROUND_PAGES["binary-body"]
BACKGROUND_RESOURCES = {
    "/url-pattern-worker.js": ("text/javascript", URL_PATTERN_WORKER),
    "/app.webmanifest": ("application/manifest+json", b'{"name":"Locale probe","lang":"DE-de-u-kn-true"}'),
    "/world-module.mjs": ("text/javascript", b"""
export const world = typeof privateValue === 'undefined' ? 0 : privateValue;
globalThis.moduleRuns = (globalThis.moduleRuns || 0) + 1;
"""),
    "/import-errors.js": ("text/javascript", b"""
const token = {}; let identical = false, syntax = false, after = false;
try { importScripts('/import-outer.js', '/after-error.js'); } catch (e) { identical = e === token; }
try { importScripts('/bad-syntax.js'); } catch (e) { syntax = e instanceof SyntaxError; }
postMessage(identical && syntax && !after);
"""),
    "/import-outer.js": ("text/javascript", b"importScripts('/throw-token.js');"),
    "/throw-token.js": ("text/javascript", b"throw token;"),
    "/after-error.js": ("text/javascript", b"after = true;"),
    "/uncaught.js": ("text/javascript", b"throw new Error('uncaught worker error');"),
    "/bad-syntax.js": ("text/javascript", b"const = ;"),
    "/speculative/42": ("text/html", b"<!doctype html><title>Matched anchor</title>"),
    "/speculative-document": ("text/html", b"<!doctype html><title>Prefetched</title>"),
    "/blocking.css": ("text/css", b"#passed { background-image:url('/pixel.svg') }"),
    "/classic-source.js": ("text/javascript", b"steps.push('external')"),
    "/console-source.js": ("text/javascript", b"""function tracePage() {
    console.trace("VM probe guest stack");
}
console.groupCollapsed("group");
tracePage();
console.groupEnd();
document.getElementById("result").id = "passed";"""),
    "/scoped/start.mjs": ("text/javascript", b"""
import { answer } from "library";
import { number } from "pkg/number.mjs";
async function denied(key) { try { await import(key); return false; } catch(e) { return e.name === "TypeError"; } }
if (answer + number === 43 && await denied("blocked") && await denied("pkg/../escape.mjs") && await denied("/unsigned.mjs"))
    document.getElementById("result").id = "passed";
"""),
    "/bundle/number.mjs": ("text/javascript", b"export const number=1;"),
    "/unsigned.mjs": ("text/javascript", b"export const value=0;"),
    "/worker.js": ("text/javascript", b"postMessage(42);"),
    "/shared.js": ("text/javascript", b"onconnect = e => { const p=e.ports[0]; p.onmessage=m=>p.postMessage(m.data+1); };"),
    "/reader.mjs": ("text/javascript", b"onmessage=async e=>{ const r=await fetch('/data.json'); e.data.postMessage((await r.json()).answer); };"),
    "/data.json": ("application/json", b'{"answer":42}'),
    "/audio.mjs": ("text/javascript", b"""
import {answer} from '/answer.mjs';
registerProcessor('meter',class extends AudioWorkletProcessor {
    constructor(o) { super(); this.value=o.processorOptions.value; }
    process(inputs,outputs) { if(answer===42) outputs[0][0].fill(this.value); return true; }
});"""),
    "/paint.mjs": ("text/javascript", b"""
import {answer} from '/answer.mjs';
if(answer!==42) throw Error('bad import');
registerPaint('tile',class {
    paint(ctx,size) {
        ctx.fillStyle='green';
        ctx.fillRect(0,0,size.width,size.height);
        if (size.width === 64 && size.height === 64) console.log('VM probe painted tile');
    }
});"""),
    "/routed/book": ("text/plain", b"static route"),
    "/router.js": ("text/javascript", b"""
self.addEventListener("install", event => {
    event.waitUntil((async () => {
        let rejected = false;
        try { await event.addRoutes({condition:{urlPattern:{pathname:"/:x([a-z]+)"}},source:"network"}); }
        catch (error) { rejected = error instanceof TypeError; }
        if (!rejected) throw Error("Expected explicit regex group to be rejected");
        await event.addRoutes([{condition:{or:[
            {urlPattern:new URLPattern({pathname:"/routed/:item"}),requestMethod:"get"},
            {urlPattern:"/another",requestMode:"same-origin"}]},source:"network"}]);
        await self.skipWaiting();
    })());
});
self.addEventListener("activate", event => event.waitUntil(self.clients.claim()));
self.addEventListener("fetch", event => {
    if (event.request.url.includes("/routed/") || event.request.url.includes("/handled/"))
        event.respondWith(new Response("fetch event"));
});
"""),
    "/service.js": ("text/javascript", b"""
oninstall = e => e.waitUntil(skipWaiting());
onactivate = e => e.waitUntil(clients.claim());
onmessage = e => e.ports[0].postMessage(e.data+1);
onfetch = e => { if(e.request.url.endsWith('/intercept')) e.respondWith(Promise.resolve(new Response('Swift service worker').clone())); };
"""),
    "/answer.mjs": ("text/javascript", b"export const answer=42;"),
}


# This runs in LLDB's Python interpreter. The breakpoint automatically resumes
# every thread. Count its hits even if a worker's VM has since been destroyed.
DEBUGGER_PROBE = """
from pathlib import Path
from time import monotonic, sleep
target = lldb.debugger.GetSelectedTarget()
process = target.GetProcess()
bp = target.BreakpointCreateByName("JSC::VMManager::notifyVMConstruction", "JavaScriptCore")
def jsc_is_loaded():
    return any(module.GetFileSpec().GetFilename() == "JavaScriptCore"
               and module.GetObjectFileHeaderAddress().GetLoadAddress(target) != lldb.LLDB_INVALID_ADDRESS
               for module in target.modules)
images = lldb.SBListener("java-swift-core-image-loads")
load_mask = lldb.SBTarget.eBroadcastBitModulesLoaded
assert images.StartListeningForEvents(target.GetBroadcaster(), load_mask) & load_mask
loaded_at_launch = jsc_is_loaded()
assert not loaded_at_launch or bp.GetNumLocations(), "JavaScriptCore constructor notification symbol is missing"
bp.SetAutoContinue(True)
probes = []
for name in symbols_to_watch:
    probe = (target.BreakpointCreateByRegex(name, probe_module) if name.startswith("@objc ")
             else target.BreakpointCreateByName(name, probe_module))
    if probe_module != "JavaScriptCore" or loaded_at_launch:
        assert probe.GetNumLocations(), "Missing " + probe_module + " symbol " + name
    probe.SetAutoContinue(True)
    probes.append(probe)
lldb.debugger.SetAsync(True)
assert process.Continue().Success(), "Could not resume WebContent"
ready.touch()
deadline = monotonic() + 60
while not finished.exists() and monotonic() < deadline:
    sleep(0.05)
if not finished.exists():
    state = lldb.SBDebugger.StateAsCString(process.GetState())
    stops = [thread.GetStopDescription(240) for thread in process if thread.GetStopReason() > lldb.eStopReasonTrace]
    raise AssertionError(f"The page did not request its completion image (WebContent {state}, stops {stops})")
sleep(1)
assert process.Stop().Success(), "Could not pause WebContent"
deadline = monotonic() + 10
while process.GetState() != lldb.eStateStopped and monotonic() < deadline:
    sleep(0.05)
assert process.GetState() == lldb.eStateStopped, "WebContent did not stop"
loaded_at_completion = jsc_is_loaded()
loaded = loaded_at_launch or loaded_at_completion
event = lldb.SBEvent()
while images.GetNextEvent(event):
    for index in range(lldb.SBTarget.GetNumModulesFromEvent(event)):
        module = lldb.SBTarget.GetModuleAtIndexFromEvent(index, event)
        loaded |= module.GetFileSpec().GetFilename() == "JavaScriptCore"
if loaded_at_completion:
    assert bp.GetNumLocations(), "JavaScriptCore was mapped without a measurable VM constructor"
    if probe_module == "JavaScriptCore":
        assert all(probe.GetNumLocations() for probe in probes), "Missing JavaScriptCore probe symbol"
symbols = target.FindSymbols("WebCore::g_commonVMOrNull", lldb.eSymbolTypeData)
symbol = symbols.GetContextAtIndex(0).GetSymbol()
pointer = 0
if symbol.IsValid():
    error = lldb.SBError()
    pointer = process.ReadPointerFromMemory(symbol.GetStartAddress().GetLoadAddress(target), error)
    assert error.Success(), str(error)
else:
    assert not loaded, "WebCore's main VM pointer is missing"
print("VM_PROBE", bp.GetHitCount(), int(bool(pointer)), sum(b.GetHitCount() for b in probes), int(loaded), flush=True)
"""


def check(webkit, page, directory, require_no_jsc_image=False, behavior_only=False):
    control = page == "control" or page.endswith("-control")
    symbols_to_watch = []
    probe_module = "JavaScriptCore"
    source_provider_pages = {"sources", "sources-control", "xml-sources", "xml-sources-control", "worker-errors",
                             "worker-errors-control", "worker-fetch", "audio-worklet", "paint-worklet"}
    if page in source_provider_pages:
        symbols_to_watch = ["JSC::SourceProvider::SourceProvider"]
        probe_module = "libJavaSwiftCore.dylib"
    elif page in {"selectors", "selectors-control"}:
        symbols_to_watch = ["WebCore::SelectorCompiler::compileSelector"]
        probe_module = "WebCore"
    elif page in {"animation", "animation-control"}:
        symbols_to_watch = ["WebCore::queueJavaSwiftCoreDocumentMicrotask"]
        probe_module = "WebCore"
    elif page in {"inspector-syntax", "inspector-syntax-control"}:
        symbols_to_watch = ["WebCore::checkJavaSwiftCoreInspectorSyntax"]
        probe_module = "WebCore"
    elif page in {"application", "application-control", "application-nojit-control", "heap", "heap-control", "memory-sampler", "memory-sampler-control", "manifest", "manifest-control", "inspector-control"}:
        symbols_to_watch = ["WebCore::ScriptController::executeApplicationScriptWithJavaSwiftCore"]
        probe_module = "WebCore"
    elif page in {"webdriver", "webdriver-control"}:
        symbols_to_watch = ["WebCore::ScriptController::evaluateWebDriverFunctionWithJavaSwiftCore", "WebCore::ScriptController::javaSwiftCoreElementForWebDriverHandle"]
        probe_module = "WebCore"
    elif page in {"webdriver-bidi", "webdriver-bidi-control", "webdriver-realms", "webdriver-realms-control"}:
        symbols_to_watch = ["WebCore::ScriptController::evaluateWebDriverBiDiWithJavaSwiftCore"]
        probe_module = "WebCore"
    elif page in {"dom", "dom-control"}:
        symbols_to_watch = ["SwiftDOM::read"]
        probe_module = "WebCore"
    elif page in {"enum-options", "enum-options-control"}:
        symbols_to_watch = ["@objc .*WebCoreBindings[.]parseFetchRequestMode", "@objc .*WebCoreBindings[.]parseWorkerType"]
        probe_module = "WebCore"
    elif page in {"import-map", "import-map-control"}:
        symbols_to_watch = ["JSC::ImportMap::" + name for name in ("parseImportMapString", "resolve", "integrityForURL")]
        probe_module = "libJavaSwiftCore.dylib"
    elif page in {"form", "form-control"}:
        symbols_to_watch = ["JSC::Yarr::RegularExpression::match"]
        probe_module = "libJavaSwiftCore.dylib"
    elif page in {"binary-body", "binary-body-control"}:
        symbols_to_watch = ["JSC::ArrayBuffer::tryCreate", "JSC::ArrayBuffer::create"]
    ready = directory / "debugger-ready"
    finished = directory / "page-finished"
    painted = Event()
    traced = Event()
    prefetched = Event()
    pattern_prefetched = Event()
    reflected_image = Event()
    rendered = Event()
    failed = Event()

    resources = BACKGROUND_RESOURCES.copy()
    if page in {"url-pattern", "url-pattern-control"}:
        suite = Path("LayoutTests/imported/w3c/web-platform-tests/urlpattern/resources")
        for name, mime in (("urlpatterntests.js", "text/javascript"), ("urlpatterntestdata.json", "application/json")):
            local = webkit / suite / name
            body = local.read_bytes() if local.is_file() else subprocess.check_output(
                ["git", "-C", webkit, "show", f"HEAD:{suite}/{name}"])
            path = "/resources/" + name if name.endswith(".json") else "/" + name
            resources[path] = (mime, body)
        harness = Path(__file__).resolve().parents[1] / "Integration/WebKit/tests/URLPatternHarness.js"
        resources["/url-pattern-harness.js"] = ("text/javascript", harness.read_bytes())

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            if self.path != "/echo" or self.headers.get("X-Probe") != "swift":
                self.send_error(400)
                return
            body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path == "/":
                # Hold the document until the VM breakpoint is armed.
                deadline = monotonic() + 45
                while not ready.exists() and monotonic() < deadline:
                    sleep(0.05)
                if not ready.exists():
                    self.send_error(503)
                    return
                body = BACKGROUND_PAGES.get(page, STATIC_PAGE if page == "static" else MODULE_PAGE)
                if page.startswith("navigation-result"):
                    image_url = f"http://127.0.0.1:{self.server.server_port}/pixel.svg"
                    body = body.replace(b"PROBE_IMAGE", image_url.encode("ascii"))
                mime = "application/xhtml+xml" if page.startswith("xml-sources") else "text/html"
            elif page in BACKGROUND_PAGES and self.path in resources:
                mime, body = resources[self.path]
                if self.path == "/blocking.css":
                    sleep(0.25)
            elif page in {"modules", "control"} and self.path in MODULES:
                body = MODULES[self.path]
                mime = "text/javascript"
            elif self.path.startswith("/probe-failed/") or self.path == "/speculative/no":
                failed.set()
                self.send_response(204)
                self.end_headers()
                return
            elif self.path == "/delayed":
                sleep(0.5)
                self.send_response(204)
                self.end_headers()
                return
            elif self.path in {"/pixel.svg", "/picture-%EF%BF%BD.svg"}:
                body = b'<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"/>'
                mime = "image/svg+xml"
            else:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", mime)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if page == "fetch" and self.path == "/data.json":
                self.wfile.flush()
                sleep(0.5)
            self.wfile.write(body)
            if self.path == "/speculative-document":
                prefetched.set()
            if self.path == "/speculative/42":
                pattern_prefetched.set()
            if self.path == "/picture-%EF%BF%BD.svg":
                reflected_image.set()
            if (self.path == "/pixel.svg" and (page != "paint-worklet" or painted.wait(10))
                    and (page not in {"console", "console-control"} or traced.wait(10))):
                rendered.set()
            if (rendered.is_set() and (page not in {"sources", "sources-control"} or (prefetched.is_set() and pattern_prefetched.is_set()))
                    and (page not in {"dom", "dom-control"} or reflected_image.is_set())):
                finished.touch()

    products = webkit / "WebKitBuild/Release"
    launch_environment = os.environ.copy()
    launch_environment.pop("JAVASWIFTCORE_PROBE_NO_JSC_IMAGE", None)
    launch_environment.pop("JAVASWIFTCORE_PROBE_REDIRECT", None)
    launch_environment.pop("JAVASWIFTCORE_PROBE_INSPECTOR", None)
    launch_environment.pop("JAVASWIFTCORE_PROBE_INSPECTOR_SYNTAX", None)
    launch_environment.pop("JAVASWIFTCORE_PROBE_NO_JIT_CONTROL", None)
    if behavior_only:
        launch_environment.pop("__XPC_WEBKIT_PAUSE_WEB_PROCESS_ON_LAUNCH", None)
        ready.touch()
    else:
        previous = web_processes(products)
        launch_environment["__XPC_WEBKIT_PAUSE_WEB_PROCESS_ON_LAUNCH"] = "1"
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        certificate = secure_loopback(server, directory) if page in {"sources", "sources-control"} else None
        Thread(target=server.serve_forever, daemon=True).start()
        scheme = "https" if certificate else "http"
        url = f"{scheme}://127.0.0.1:{server.server_port}/"
        setting = "NO" if control else "YES"
        if certificate or page in {"inspector-gc", "inspector-gc-control", "script-messages", "script-messages-control", "application", "application-control", "application-nojit-control", "heap", "heap-control", "memory-sampler", "memory-sampler-control", "manifest", "manifest-control", "inspector-control", "inspector-syntax", "inspector-syntax-control", "content-rule", "webdriver", "webdriver-control", "webdriver-bidi", "webdriver-bidi-control", "webdriver-realms", "webdriver-realms-control"}:
            executable = application_probe(products, directory, measure_vm=certificate is None)
            command = [webkit / "Tools/Scripts/run-webkit-app", "--release", executable, url, setting]
            if require_no_jsc_image and not certificate:
                launch_environment["JAVASWIFTCORE_PROBE_NO_JSC_IMAGE"] = "1"
            if page == "content-rule":
                launch_environment["JAVASWIFTCORE_PROBE_REDIRECT"] = "1"
            if page in {"manifest", "manifest-control"}:
                launch_environment["JAVASWIFTCORE_PROBE_MANIFEST"] = "1"
            if page in {"memory-sampler", "memory-sampler-control"}:
                launch_environment["JAVASWIFTCORE_PROBE_MEMORY_SAMPLER"] = "1"
            if page in {"heap", "heap-control"}:
                launch_environment["JAVASWIFTCORE_PROBE_HEAP"] = "1"
            if page.startswith("script-messages"):
                launch_environment["JAVASWIFTCORE_PROBE_MESSAGES"] = "1"
            if page == "application-nojit-control":
                launch_environment["JAVASWIFTCORE_PROBE_NO_JIT_CONTROL"] = "1"
            if page in {"webdriver-bidi", "webdriver-bidi-control", "webdriver-realms", "webdriver-realms-control"}:
                launch_environment["JAVASWIFTCORE_PROBE_BIDI"] = "1"
            if page in {"webdriver", "webdriver-control"}:
                launch_environment["JAVASWIFTCORE_PROBE_WEBDRIVER"] = "1"
            if page in {"webdriver-realms", "webdriver-realms-control"}:
                launch_environment["JAVASWIFTCORE_PROBE_BIDI_REALMS"] = "1"
            if page in {"inspector-syntax", "inspector-syntax-control"}:
                launch_environment["JAVASWIFTCORE_PROBE_INSPECTOR_SYNTAX"] = "1"
            if page in {"inspector-gc", "inspector-gc-control"}:
                launch_environment["JAVASWIFTCORE_PROBE_INSPECTOR_GC"] = "1"
            if page in {"inspector-control", "inspector-gc", "inspector-gc-control", "inspector-syntax", "inspector-syntax-control"}:
                launch_environment["JAVASWIFTCORE_PROBE_INSPECTOR"] = "1"
            if certificate:
                command.append(certificate)
        else:
            command = [webkit / "Tools/Scripts/run-minibrowser", "--release", "--", "--url", url,
                       "-UseWebKit2ByDefault", "YES", "-LogsPageMessagesToSystemConsoleEnabled", "YES",
                       "-CSSPaintingAPIEnabled", "YES", "-JavaSwiftCoreClassicScriptsEnabled", setting]
            if "sources" in page:
                command.extend(["-SpeculationRulesPrefetchEnabled", "YES"])
            if page in {"animation", "animation-control"}:
                # A test window can be occluded during an unattended run.
                command.extend(["-HiddenPageCSSAnimationSuspensionEnabled", "NO"])
        browser = subprocess.Popen(command, cwd=webkit, start_new_session=True, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True, errors="replace",
                                   env=launch_environment)
        def read_console():
            trace_lines = set()
            for line in browser.stdout:
                print(line.rstrip(), flush=True)
                if "VM probe failed" in line:
                    failed.set()
                if "VM probe painted tile" in line:
                    painted.set()
                if re.search(r"/console-source\.js:2:\d+: CONSOLE TRACE VM probe guest stack", line):
                    trace_lines.add("message")
                if re.search(r"0: tracePage\([^)]*/console-source\.js:2:\d+\)", line):
                    trace_lines.add("callee")
                if re.search(r"1: global code\([^)]*/console-source\.js:5:\d+\)", line):
                    trace_lines.add("caller")
                if len(trace_lines) == 3:
                    traced.set()

        Thread(target=read_console, daemon=True).start()
        debuggers = {}
        try:
            if behavior_only:
                deadline = monotonic() + 60
                while not finished.exists():
                    if failed.is_set() or browser.poll() is not None or monotonic() >= deadline:
                        raise SystemExit(f"The {page} fixture failed to complete.")
                    sleep(0.05)
                if failed.is_set():
                    raise SystemExit(f"The {page} page reported a failed assertion.")
                print(f"{page} behavior check passed.")
                return
            paths = f"from pathlib import Path\nready = Path({str(ready)!r})\nfinished = Path({str(finished)!r})\n"
            probe = paths + f"symbols_to_watch = {symbols_to_watch!r}\nprobe_module = {probe_module!r}\n" + DEBUGGER_PROBE
            deadline = monotonic() + 95
            while monotonic() < deadline:
                if failed.is_set():
                    raise SystemExit(f"The {page} page reported a failed assertion.")
                for pid in web_processes(products) - previous - debuggers.keys():
                    debuggers[pid] = subprocess.Popen(
                        ["xcrun", "lldb", "--batch", "-p", str(pid), "-o", f"script exec({probe!r})", "-o", "detach"],
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
                if debuggers and all(proc.poll() is not None for proc in debuggers.values()):
                    break
                sleep(0.15)
            if not debuggers:
                raise SystemExit("MiniBrowser did not launch a measurable WebContent process.")
            total, call_count, main_present, image_loaded = 0, 0, False, False
            for pid, proc in debuggers.items():
                if proc.poll() is None:
                    raise SystemExit(f"Timed out measuring WebContent {pid} for {page}.")
                output, _ = proc.communicate()
                records = [line.split() for line in output.splitlines() if line.startswith("VM_PROBE ")]
                if proc.returncode or len(records) != 1:
                    raise SystemExit(f"Unable to measure {page} in WebContent {pid}.\n{output}")
                _, count, main, hits, loaded = records[0]
                image_loaded |= bool(int(loaded))
                call_count += int(hits)
                total += int(count)
                main_present |= bool(int(main))
            print(f"{page} page completed across {len(debuggers)} WebContent process(es). "
                  f"JavaScriptCore VMs created: {total}. Main VM present: {main_present}. "
                  f"JavaScriptCore image loaded: {image_loaded}.")
            if symbols_to_watch:
                print(f"Calls to {', '.join(symbols_to_watch)}: {call_count}.")
                native_probe = page in source_provider_pages or page in {"selectors", "selectors-control", "form", "form-control", "import-map", "import-map-control"} or probe_module == "JavaScriptCore"
                expect_calls = control if native_probe else not control
                if bool(call_count) != expect_calls:
                    raise SystemExit(f"Unexpected {probe_module} call count on {page}.")
            if require_no_jsc_image and image_loaded:
                raise SystemExit("WebContent loaded JavaScriptCore.framework.")
            if control:
                # A static form can use the native regex API without a VM.
                if page != "form-control" and (not total or not main_present):
                    raise SystemExit("Expected the JavaScriptCore module control to create the main VM.")
            elif total or main_present:
                raise SystemExit(f"JavaScriptCore dependency detected on the {page} page.")
        finally:
            for debugger in debuggers.values():
                if debugger.poll() is None:
                    debugger.kill()
                    debugger.wait()
            server.shutdown()
            if browser.poll() is None:
                os.killpg(browser.pid, signal.SIGTERM)
                browser.wait(timeout=10)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--webkit", type=Path, required=True)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check-linkage", action="store_true", help="fail on a JavaScriptCore framework dependency in local browser binaries")
    mode.add_argument("--check-no-webkitlegacy", action="store_true", help="verify the WKWebView-only build has no WebKitLegacy dependency")
    mode.add_argument("--check-process-configuration", action="store_true", help="finalize the WebContent launch policy without loading JavaScriptCore")
    mode.add_argument("--check-webgpu", action="store_true", help="exercise the local WebGPU framework and check its loaded images")
    mode.add_argument("--check-swift-runtime", action="store_true", help="exercise the shared Swift engine and native regular expressions without loading JavaScriptCore")
    mode.add_argument("--check-inspector-protocol", action="store_true", help="dispatch Web Inspector messages without loading JavaScriptCore")
    mode.add_argument("--page", choices=("static", "modules", "control", *BACKGROUND_PAGES), default="static")
    parser.add_argument("--behavior-only", action="store_true", help="run page assertions without attaching a debugger")
    parser.add_argument("--require-no-jsc-image", action="store_true",
                        help="also fail if a measured process loads JavaScriptCore")
    args = parser.parse_args()
    if (args.require_no_jsc_image or args.behavior_only) and (args.check_linkage or args.check_no_webkitlegacy or args.check_process_configuration or args.check_webgpu or args.check_inspector_protocol or args.check_swift_runtime):
        parser.error("measurement options apply to page checks")
    if args.require_no_jsc_image and args.behavior_only and args.page not in {"application", "application-control"}:
        parser.error("checking loaded images without LLDB requires the application probe")
    if args.check_linkage or args.check_no_webkitlegacy:
        check_linkage(args.webkit.resolve() / "WebKitBuild/Release", "WebKitLegacy" if args.check_no_webkitlegacy else "JavaScriptCore")
    else:
        with TemporaryDirectory() as temporary:
            if args.check_process_configuration:
                check_process_configuration(args.webkit.resolve(), Path(temporary))
            elif args.check_webgpu:
                check_webgpu(args.webkit.resolve(), Path(temporary))
            elif args.check_swift_runtime:
                check_swift_runtime(args.webkit.resolve(), Path(temporary))
            elif args.check_inspector_protocol:
                check_inspector_protocol(args.webkit.resolve(), Path(temporary))
            else:
                check(args.webkit.resolve(), args.page, Path(temporary), args.require_no_jsc_image, args.behavior_only)

#if os(macOS)
import Foundation
import Interpreter
import Testing

@Test func registeredScriptMessageHandlersKeepIdentityAndPendingReplyRoots() throws {
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    let origin = "https://example.test/messages"
    var allowed = true
    var active: UInt64 = 17
    var callback: ((NSArray?, String?, Bool) -> Void)?
    var requests: [UInt64] = []
    #expect(page.installBackgroundBindings("const dispatch = () => {}; dispatch.createDOMException = (message, name) => ({message, name}); return dispatch;", invoke: { _, _ in "" }) == nil)
    page.configureMessageHandlers(access: { allowed }, legacy: true) { registration, sync, rows, reply in
        requests.append(registration)
        if registration != active { reply(nil, nil, true) }
        else if sync { reply(rows, nil, false) }
        else { callback = reply }
    }
    #expect(page.evaluateClassicScript("if ('webkit' in window) throw Error('not registered');", sourceURL: origin) == nil)
    page.updateMessageHandlers([["echo", NSNumber(value: active)]], exposed: true)
    let start = """
        const holder = webkit.messageHandlers, saved = holder.echo;
        if (holder.echo !== saved || Object.keys(holder).length) throw Error('identity');
        const arr = []; arr.push(arr);
        const roundTrip = saved.postLegacySynchronousMessage(arr);
        if (roundTrip[0] !== roundTrip) throw Error('cycle');
        let answer = 0; saved.postMessage(4).then(n => {answer = n + 1});
        """
    #expect(page.evaluateClassicScript(start, sourceURL: origin) == nil)
    page.collectGarbage()
    let send = try #require(callback)
    send([["number", 41]], nil, false)
    callback = nil
    #expect(page.evaluateClassicScript("if (answer !== 42) throw Error('lost reply');", sourceURL: origin) == nil)
    allowed = false
    #expect(page.evaluateClassicScript("if (webkit.messageHandlers !== null) throw Error('app-bound access');", sourceURL: origin) == nil)
    allowed = true
    active = 18
    page.updateMessageHandlers([["echo", NSNumber(value: active)]], exposed: true)
    #expect(page.evaluateClassicScript("let stale = ''; saved.postMessage(5).catch(e => {stale = e.name}); if (holder.echo === saved) throw Error('stale wrapper');", sourceURL: origin) == nil)
    #expect(page.evaluateClassicScript("if (stale !== 'InvalidAccessError') throw Error('stale registration');", sourceURL: origin) == nil)
    page.updateMessageHandlers([], exposed: false)
    #expect(page.evaluateClassicScript("if ('webkit' in window || holder.echo !== undefined) throw Error('unregistered');", sourceURL: origin) == nil)
    #expect(requests == [17, 17, 17])
}

@Test func webCoreUserGesturesFollowOnlyTheMicrotasksCapturedWithThem() {
    var gesture: Int? = 7
    var observed: [Int?] = []
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { title in
        if title == "clear" { gesture = nil } else { observed.append(gesture) }
    })
    page.configureTimers(schedule: { _, _ in 0 }, cancel: { _ in })
    page.configureMicrotaskGestureCapture {
        guard let captured = gesture else { return nil }
        return { run in
            let previous = gesture
            gesture = captured
            defer { gesture = previous }
            run()
        }
    }
    let source = """
        Promise.resolve().then(() => {
            document.title = "promise";
            queueMicrotask(() => { document.title = "nested"; });
            throw Error("end job");
        }).catch(() => {});
        document.title = "clear";
        queueMicrotask(() => { document.title = "ordinary"; });
        """
    #expect(page.evaluateClassicScript(source, sourceURL: "https://example.test/gesture.js") == nil)
    #expect(observed == [7, nil, 7])
    #expect(gesture == nil)
}

@Test @MainActor func mediaCueValuesRoundTripThroughTheBrowserCloneDecoder() throws {
    let input: NSDictionary = ["text": "水😀", "empty": "", "flag": true, "number": 1,
                               "signedZero": -0.0, "bytes": Data([0, 127, 255]),
                               "locale": NSLocale(localeIdentifier: "en_US"), "date": Date()]
    let data = try #require(WebKitMediaMetadata.wireBytes(for: input))
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let codec = try String(contentsOf: root.appendingPathComponent("Integration/WebKit/background/wire.js"), encoding: .utf8)
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    page.configureParserStackCheck { Thread.isMainThread }
    let source = codec + """

        const cue = webKitMessageCodec(() => undefined).decode([\(data.map(String.init).joined(separator: ","))], [], []);
        if (cue.text !== '水😀' || cue.empty !== '' || cue.flag !== true || cue.number !== 1
            || !Object.is(cue.signedZero, -0) || !(cue.bytes instanceof ArrayBuffer)
            || new Uint8Array(cue.bytes).join(',') !== '0,127,255' || cue.locale !== 'en_US'
            || 'date' in cue) throw Error('incorrect platform data cue');
        """
    #expect(page.evaluateClassicScript(source, sourceURL: "https://example.test/cue.js") == nil)
}

@Test func inspectorParsesWithoutExecutingAndReportsUTF16Ranges() {
    func check(_ source: String) -> WebKitSyntaxDiagnostic? {
        WebKitSyntaxDiagnostic.checkScript(source as NSString, hasStackSpace: { true })
    }
    #expect(check("throw new Error('must not execute')") == nil)
    let unfinished = check("if (true) {")
    #expect(unfinished?.kind == .recoverable)
    #expect(unfinished?.startOffset == 11 && unfinished?.endOffset == 11)
    #expect(check("/* comment")?.kind == .recoverable)
    #expect(check("`text")?.kind == .recoverable)
    let literal = check("'😀'; 'unfinished")
    #expect(literal?.kind == .unterminatedLiteral)
    #expect(literal?.startOffset == 6 && literal?.endOffset == 17)
    #expect(check("1e+")?.kind == .unterminatedLiteral)
    #expect(check("/[ab")?.kind == .unterminatedLiteral)
    let invalid = check("const ;")
    #expect(invalid?.kind == .irrecoverable)
    #expect(invalid?.message.isEmpty == false)
    let denied = WebKitSyntaxDiagnostic.checkScript("(42)", hasStackSpace: { false })
    #expect(denied?.kind == .irrecoverable)
}

@Test func browserParserUsesTheHostThreadStackCheck() {
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    let origin = "https://example.test/parser"
    let nested = String(repeating: "(", count: 20) + "42" + String(repeating: ")", count: 20)
    var available = true
    page.configureParserStackCheck { available }
    #expect(page.evaluateClassicScript("if (" + nested + " !== 42) throw Error()", sourceURL: origin) == nil)
    available = false
    #expect(page.evaluateClassicScript(nested, sourceURL: origin)?.contains("parser nesting limit") == true)
    available = true
    #expect(page.evaluateClassicScript("1 + 1", sourceURL: origin) == nil)
}

@Test func liveChildListSurvivesParentWrapperCollection() {
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    let origin = "https://example.test/collections"
    page.installDOMNodeLists()
    let owner = NSObject()
    var count: UInt32 = 1
    var listsCreated = 0
    page.bindDOMMember("lookup", on: .document, kind: .method) { _, _ in .element(1, owner) }
    page.bindDOMMember("childNodes", on: .node, kind: .childNodesGetter) { _, _ in
        listsCreated += 1
        return .nodeList(length: { count }, item: { index in
            index < count ? .element(Int64(index) + 2, owner) : .null
        })
    }
    #expect(page.evaluateClassicScript("let list = document.lookup().childNodes; let first = list[0]", sourceURL: origin) == nil)
    let collect = "for (let i = 0; i < 40000; ++i) { void {}; }"
    #expect(page.evaluateClassicScript(collect, sourceURL: origin) == nil)
    count = 2
    let check = """
        if (list !== document.lookup().childNodes || first !== list[0] ||
            list.length !== 2 || list[1] !== list.item(1)) throw 'lost live list';
        list.extra = 42;
        list = null;
        """
    #expect(page.evaluateClassicScript(check, sourceURL: origin) == nil)
    #expect(page.evaluateClassicScript(collect, sourceURL: origin) == nil)
    #expect(page.evaluateClassicScript("if (document.lookup().childNodes.extra !== 42) throw 'lost expando'", sourceURL: origin) == nil)
    #expect(listsCreated == 1)
}

@Test func webDriverRepliesStayBoundToTheirRequests() {
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    let origin = "https://example.test/webdriver"
    let helper = """
        (() => ({ evaluateBidiScript(expression, wait, depth, frame, id, receive) {
            (globalThis.requests ||= []).push(value => receive(1, 1, value + expression));
        } }))
        """
    var replies = [String]()
    for expression in ["first", "second"] {
        page.evaluateWebDriverBiDi(helper: helper, expression: expression as NSString, awaitPromise: true,
                                   maxDepth: 1, timeout: -1) { value, error in
            #expect(error == nil)
            replies.append(expression + "/" + value)
        }
    }
    let finish = """
        for (let i = 0; i < 40000; ++i) { void {}; }
        requests[1]('B'); requests[0]('A'); requests[1]('again');
        """
    #expect(page.evaluateClassicScript(finish, sourceURL: origin) == nil)
    #expect(replies == ["second/Bsecond", "first/Afirst"])
}

@Test func browserConsoleReportsGuestFramesAndMessageTypes() {
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    var messages = [(String, String, [WebKitConsoleFrame], Bool)]()
    page.configureConsole { messages.append(($0, $1, $2, $3)) }
    let source = """
    function write() {
        console.trace("value", 42);
    }
    function parent() { write(); }
    parent();
    console.assert(true, "ignored");
    console.assert(false, "failed", Symbol("s"));
    console.warn(new Proxy({}, { get() { throw Error("proxy inspected"); } }));
    console.groupCollapsed("group");
    console.groupEnd();
    console.clear();
    """
    let origin = page.newScriptOrigin("https://example.test/log.js")
    #expect(page.evaluateClassicScript(source, sourceURL: origin) == nil)
    #expect(messages.map { $0.0 } == ["trace", "assert", "warn", "groupCollapsed", "groupEnd", "clear"])
    #expect(messages.prefix(3).map { $0.1 } == ["value 42", "failed Symbol(s)", "[object Proxy]"])
    let stack = messages.first?.2 ?? []
    #expect(stack.prefix(2).map(\.functionName) == ["write", "parent"])
    #expect(stack.first?.sourceURL == "https://example.test/log.js")
    #expect(stack.first?.line == 2)
    #expect((stack.first?.column ?? 0) > 0)
    #expect(messages.first?.3 == false)
}

@Test func documentMicrotasksRunInOrderWithPromiseJobs() {
    var seen: [String] = []
    weak var weakPage: WebKitDocumentRealm?
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { title in
        seen.append(title)
        if title == "middle" {
            #expect(weakPage?.enqueueWebCoreMicrotask { seen.append("native") } == false)
        }
    })
    weakPage = page
    let source = "Promise.resolve().then(() => document.title='first'); document.title='middle'; Promise.resolve().then(() => document.title='last')"
    #expect(page.evaluateClassicScript(source, sourceURL: "about:blank") == nil)
    #expect(seen == ["middle", "first", "native", "last"])
    #expect(page.enqueueWebCoreMicrotask { seen.append("outside") })
    #expect(!page.enqueueWebCoreMicrotask { seen.append("next") })
    page.performWebCoreMicrotaskCheckpoint()
    #expect(seen.suffix(2) == ["outside", "next"])
}

@Test func importedWorkerScriptsRethrowTheOriginalGuestValue() {
    let worker = WebKitDocumentRealm(terminationCheck: { false })
    let bootstrap = "globalThis.testImport = () => native('importScripts', '[]'); return () => {}"
    var importCount = 0
    let installationError = worker.installBackgroundBindings(bootstrap) { [weak worker] _, _ in
        importCount += 1
        if importCount == 1 {
            _ = worker?.evaluateClassicScript("throw token", sourceURL: "https://example.test/imported.js")
        }
        return "throw-imported-script"
    }
    #expect(installationError == nil)
    let source = "const token = {}; let caught = false; try { testImport() } catch (e) { caught = e === token }; if (!caught) throw Error('lost identity')"
    #expect(worker.evaluateClassicScript(source, sourceURL: "https://example.test/worker.js") == nil)
    let next = "try { testImport() } catch (e) { if (e === token) throw Error('stale exception') }"
    #expect(worker.evaluateClassicScript(next, sourceURL: "https://example.test/worker.js") == nil)
}

@Test func applicationResultsRetainObjectsThroughJobsAndAccessorCalls() {
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    let origin = "https://example.test/application"
    let script = """
        (() => {
            const result = [];
            Promise.resolve().then(() => {
                for (let i = 0; i < 40000; ++i) { void {}; }
                result.push(result);
            });
            return result;
        })()
        """
    page.evaluateForApplication(script, sourceURL: origin, wantsResult: true) { graph, error in
        #expect(error == nil)
        let rows = graph as? [[Any]]
        #expect(rows?.count == 1)
        #expect(rows?.first?.first as? String == "array")
        #expect(rows?.first?.last as? [Int] == [0])
    }
    page.evaluateForApplication("throw new TypeError('from page')", sourceURL: origin, wantsResult: true) { graph, error in
        #expect(graph == nil)
        #expect(error == "TypeError: from page")
    }
    page.evaluateForApplication("document", sourceURL: origin, wantsResult: false) { graph, error in
        #expect(graph == nil)
        #expect(error == nil)
    }
}

@Test func asynchronousApplicationCallsSharePageStateAndSettleOnce() {
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    let origin = "https://example.test/app"
    #expect(page.evaluateClassicScript("let resume; const pageValue = 38", sourceURL: origin) == nil)
    let records: NSArray = [["array", [0, 1, 1, 2, 3]], ["object", []], ["date", 42], ["string", Data([0, 216])]]
    var replies: [String] = []
    page.callAsyncForApplication("""
        await new Promise(r => { resume = r });
        if (arg[0] !== arg || arg[1] !== arg[2] || arg[3].getTime() !== 42 || arg[4].charCodeAt(0) !== 55296)
            throw Error('argument graph');
        return { then(resolve) { resolve(pageValue + 4); resolve(0) } };
        """, sourceURL: origin, arguments: [["arg", records]], wantsResult: true) { graph, error in
        let rows = graph as? [[Any]]
        if let value = rows?.first?.last as? Int { replies.append(String(value)) }
        if let error { replies.append(error) }
    }
    #expect(replies.isEmpty)
    #expect(page.evaluateClassicScript("resume()", sourceURL: origin) == nil)
    #expect(replies == ["42"])
    page.callAsyncForApplication("throw new TypeError('rejected')", sourceURL: origin, arguments: [], wantsResult: true) { graph, error in
        #expect(graph == nil)
        replies.append(error ?? "missing rejection")
    }
    page.callAsyncForApplication("return 1", sourceURL: origin, arguments: [["bad name", [["null"]]]], wantsResult: true) { graph, error in
        #expect(graph == nil)
        replies.append(error ?? "missing syntax error")
    }
    #expect(replies == ["42", "TypeError: rejected", "SyntaxError"])
}

@Test func unreachableAsyncApplicationFunctionCompletesOnRealmTeardown() {
    var replies: [String] = []
    do {
        let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
        page.callAsyncForApplication("await new Promise(() => {})", sourceURL: "about:blank", arguments: [], wantsResult: true) { _, error in
            replies.append(error ?? "unexpected fulfillment")
        }
    }
    #expect(replies == ["Completion handler for function call is no longer reachable"])
}

@Test func browserRequestedCollectionPreservesRootsAndReleasesGarbage() {
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    let source = "globalThis.kept = { value: 42 }; for (let i = 0; i < 500; ++i) void { i };"
    #expect(page.evaluateClassicScript(source, sourceURL: "heap.js") == nil)
    let before = page.liveObjectCount
    page.collectGarbage()
    #expect(before >= page.liveObjectCount + 500)
    #expect(page.evaluateClassicScript("if (kept.value !== 42) throw 'lost reference';", sourceURL: "heap.js") == nil)
}

@Test func nativeDOMReferencesFollowTheLifetimeOfTheirSwiftWrappers() {
    final class NativeElement {}
    weak var transient: NativeElement?
    weak var retained: NativeElement?
    let origin = "https://example.test/dom"
    do {
        let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
        #expect(page.installBackgroundBindings("return (op, data) => native(op, data)", invoke: { _, data in data }) == nil)
        page.installDOMMember("lookup", on: .document, kind: .stringMethod) { _, argument in
            if argument == Array("temporary".utf16) {
                let owner = transient ?? NativeElement()
                transient = owner
                return .element(1, owner)
            }
            let owner = retained ?? NativeElement()
            retained = owner
            return .element(2, owner)
        }
        page.installDOMMember("echo", on: .element, kind: .stringMethod) { _, argument in .string(argument) }
        let setup = #"""
            document.lookup('temporary');
            let element = document.lookup('kept');
            if (element.echo('\uD800').charCodeAt(0) !== 0xD800) throw 'DOMString';
            element.extra = 42;
            element = null;
            """#
        #expect(page.evaluateClassicScript(setup, sourceURL: origin) == nil)
        #expect(transient != nil && retained != nil)
        #expect(page.evaluateClassicScript("for (let i = 0; i < 40000; ++i) { void {}; }", sourceURL: origin) == nil)
        #expect(transient == nil)
        #expect(retained != nil)
        #expect(page.evaluateClassicScript("if (document.lookup('kept').extra !== 42) throw 'lost expando'", sourceURL: origin) == nil)
        let replacePrototypes = """
            Object.setPrototypeOf(Object.getPrototypeOf(document.lookup('kept')), null);
            Object.setPrototypeOf(document, null);
            for (let i = 0; i < 40000; ++i) { void {}; }
            """
        #expect(page.evaluateClassicScript(replacePrototypes, sourceURL: origin) == nil)
        page.installDOMMember("nodeType", on: .node, kind: .getter) { _, _ in .number(1) }
        page.installDOMMember("URL", on: .document, kind: .getter) { _, _ in .null }
    }
    #expect(retained == nil)
}

@Test func nativeRegularExpressionsReturnUTF16CaptureRanges() throws {
    let regex = try #require(WebKitRegularExpression(pattern: "(a)?(b*)c", flags: "i", entireInput: false))
    let input: NSString = "😀abc-C"
    let first = try #require(regex.captureRanges(in: input, from: 0))
    #expect(first.map(\.rangeValue) == [NSRange(location: 2, length: 3), NSRange(location: 2, length: 1), NSRange(location: 3, length: 1)])
    let second = try #require(regex.captureRanges(in: input, from: 5))
    #expect(second.map(\.rangeValue) == [NSRange(location: 6, length: 1), NSRange(location: NSNotFound, length: 0), NSRange(location: 6, length: 0)])
    let overlapping = try #require(WebKitRegularExpression(pattern: "a.*|b", flags: "", entireInput: false))
    #expect(overlapping.lastMatch(in: "abb") == NSRange(location: 0, length: 3))
    let empty = try #require(WebKitRegularExpression(pattern: "", flags: "v", entireInput: false))
    #expect(empty.lastMatch(in: "😀") == NSRange(location: 2, length: 0))
    #expect(regex.captureRanges(in: input, from: 7) == nil)
    #expect(regex.captureRanges(in: input, from: -1) == nil)
    #expect(WebKitRegularExpression(pattern: "(", flags: "", entireInput: false) == nil)
}

@Test func formPatternsMatchEntireUTF16Inputs() throws {
    let alternatives = try #require(WebKitFormPattern(pattern: "a|ab", flags: "v"))
    #expect(alternatives.matches("ab"))
    #expect(!alternatives.matches("aba"))
    #expect(WebKitFormPattern(pattern: "a)(b", flags: "v") == nil)
    let unicode = try #require(WebKitFormPattern(pattern: "[\\p{Letter}&&[^b]]+", flags: "v"))
    #expect(unicode.matches("é山"))
    #expect(!unicode.matches("ab"))
    let supplementary = try #require(WebKitFormPattern(pattern: "\\u{1F600}", flags: "v"))
    #expect(supplementary.matches("😀"))
}

@Test func classicScriptsShareOneDocumentAndCheckpointAfterAnException() {
    var title = "initial"
    let page = WebKitDocumentRealm(readTitle: { title }, writeTitle: { title = $0 })
    let origin = "https://example.test/page"
    let first = """
        const initial = document.title;
        if (window !== self || window.document !== document) throw 'window';
        Promise.resolve(42).then(n => document.title = initial + n);
        throw new Error('test exception');
        """
    #expect(page.evaluateClassicScript(first, sourceURL: origin) == "Error: test exception")
    #expect(title == "initial42")
    title = "from host"
    #expect(page.evaluateClassicScript("document.title += initial; (() => 1)", sourceURL: origin) == nil)
    #expect(title == "from hostinitial")
    let other = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    #expect(other.evaluateClassicScript("initial", sourceURL: origin)?.hasPrefix("ReferenceError") == true)
}

@Test func browserRealmKeepsLibraryLimitsAndHasNoShellOrStringCompiler() {
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    func run(_ source: String) -> String? { page.evaluateClassicScript(source, sourceURL: "about:blank") }
    #expect(run("if (typeof $262 !== 'undefined' || typeof load !== 'undefined') throw 'test shell'") == nil)
    #expect(run("eval('1')") == "EvalError")
    #expect(run("(0, eval)('1')") == "EvalError")
    #expect(run("(() => {}).constructor('return 1')") == "EvalError")
    #expect(run("if (eval(42) !== 42) throw 1") == nil)
    #expect(run(String(repeating: " ", count: maximumScriptBytes + 1)) == "source exceeds 512 KiB")
}

@Test func browserModulesResumeAfterNetworkAndUseTheResponseURL() {
    let pageURL = "https://example.test/page"
    let requestURL = "https://example.test/request"
    let responseURL = "https://cdn.example.test/final/module.js"
    var title = ""
    var errors: [String] = []
    var finishFetch: ((Bool) -> Void)?
    let page = WebKitDocumentRealm(readTitle: { title }, writeTitle: { title = $0 })
    page.configure(resolve: { specifier, base in
        specifier == "./request" && base == pageURL ? requestURL : nil
    }, report: { errors.append($0) }, canCompile: { _ in false })
    let origin = page.newScriptOrigin(pageURL)
    page.setFetcher({ url, json, done in
        #expect(url == requestURL)
        #expect(!json)
        finishFetch = done
    }, forOrigin: origin)
    #expect(page.evaluateModule("const m = await import('./request'); document.title = m.url", origin: origin) == nil)
    #expect(title.isEmpty)
    #expect(finishFetch != nil)
    page.recordModule("export const url = import.meta.url", requestURL: requestURL, responseURL: responseURL, json: false)
    finishFetch?(true)
    #expect(title == responseURL)
    #expect(errors.isEmpty)
    let second = page.newScriptOrigin(pageURL)
    #expect(page.evaluateModule("await Promise.reject('module failed')", origin: second) == nil)
    #expect(errors == ["module failed"])
}

@Test func nativeModuleLoaderSharesRequestsAcrossRootsAndCycles() {
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    let base = "https://example.test/"
    let redirected = "https://example.test/redirected/"
    page.configure(resolve: { name, parent in
        if name == "./shared.js" { return base + "shared.js" }
        if name == "./data.json", parent == redirected + "shared.js" { return redirected + "data.json" }
        return nil
    }, report: { _ in }, canCompile: { _ in false })
    typealias Reply = (String?, String?) -> Void
    var pending: [String: Reply] = [:]
    var requests: [String] = []
    let fetch: WebKitDocumentRealm.ResourceFetch = { url, json, reply in
        #expect(json == url.hasSuffix(".json"))
        requests.append(url)
        pending[url] = reply
    }
    var completed = 0
    for _ in 0..<2 {
        page.prepareModuleGraph("import './shared.js'", origin: page.newScriptOrigin(base), json: false, fetch: fetch) { error, _ in
            #expect(error == nil)
            completed += 1
        }
    }
    #expect(requests == [base + "shared.js"])
    pending[base + "shared.js"]?("import './shared.js'; export { default } from './data.json' with { type: 'json' }", redirected + "shared.js")
    #expect(completed == 0)
    #expect(requests == [base + "shared.js", redirected + "data.json"])
    pending[redirected + "data.json"]?("{\"ok\": true}", redirected + "data.json")
    #expect(completed == 2)
}

@Test func moduleParseAndFetchFailuresAreCachedSeparately() {
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    for missing in [true, false] {
        let url = missing ? "https://example.test/missing" : "https://example.test/syntax"
        var requests = 0
        var errors: [String] = []
        for _ in 0..<2 {
            page.prepareNativeModuleGraph(nil, origin: url, json: false, fetch: { _, _, done in
                requests += 1
                done(missing ? nil : "export const ;", missing ? nil : url)
            }, completion: { error, fetchFailed, exceptionClass in
                #expect(fetchFailed == missing)
                #expect(exceptionClass == (missing ? "TypeError" : "SyntaxError"))
                if let error { errors.append(error) }
            })
        }
        #expect(requests == 1)
        let diagnostic = missing ? "Unable to fetch module " + url : "SyntaxError: Unexpected token ';'. Expected a parameter pattern or a ')' in parameter list."
        #expect(errors == [diagnostic, diagnostic])
    }
}

@Test func synchronousNavigationPreservesTheCallingScriptAndMicrotaskOrder() {
    var title = ""
    let page = WebKitDocumentRealm(readTitle: { title }, writeTitle: { title = $0 })
    page.configureElements(find: { _ in 1 }, click: { [weak page] _ in
        let completion = page?.evaluateNavigation("stages.push('url'); 'replacement'", sourceURL: "about:blank")
        #expect(completion == "replacement")
    }, listen: { _, _, _, _, _, _, _ in nil })
    let source = """
        const stages = [];
        Promise.resolve().then(() => document.title = stages.join(','));
        function click() {
            const local = 'return';
            document.getElementById('link').click();
            stages.push(local);
        }
        click();
        """
    #expect(page.evaluateClassicScript(source, sourceURL: "about:blank") == nil)
    #expect(title == "url,return")
    #expect(page.evaluateNavigation("42", sourceURL: "about:blank") == nil)
}

@Test func backgroundRealmsAreIsolatedAndStopBetweenInstructions() {
    var stopping = false
    let worker = WebKitDocumentRealm(terminationCheck: { stopping })
    let second = WebKitDocumentRealm(terminationCheck: { false })
    let origin = "https://example.test/worker.js"
    #expect(worker.evaluateClassicScript("const secret = 42; if (typeof document !== 'undefined' || typeof window !== 'undefined') throw 'document global'", sourceURL: origin) == nil)
    #expect(second.evaluateClassicScript("secret", sourceURL: origin)?.hasPrefix("ReferenceError") == true)
    #expect(worker.installBackgroundBindings("return (op, data) => native(op, data);", invoke: { op, data in op + data }) == nil)
    #expect(worker.dispatchBackground("message", payload: "42") == "message42")
    #expect(worker.evaluateClassicScript("function {", sourceURL: origin) == "SyntaxError: Unexpected token '{'")
    #expect(worker.lastClassicScriptHadParseError)
    #expect(worker.evaluateClassicScript("throw new SyntaxError()", sourceURL: origin) == "SyntaxError")
    #expect(!worker.lastClassicScriptHadParseError)
    stopping = true
    #expect(worker.dispatchBackground("late", payload: "") == nil)
    #expect(worker.evaluateClassicScript("for (;;) {}", sourceURL: origin) == "worker terminated")
}

@Test func importMapsMergeInRealmAndRememberSuccessfulResolutions() {
    let page = WebKitDocumentRealm(readTitle: { "" }, writeTitle: { _ in })
    let base = "https://example.test/main.mjs"
    let scoped = "https://example.test/scoped/nested.mjs"
    // WebCore supplies WHATWG parsing in the browser. These tests use absolute
    // addresses and bare keys so they can also control the exact URL inputs.
    func parse(_ input: String, _ base: String?) -> String? {
        if input.hasPrefix("https://") { return input }
        if let base, base.hasSuffix("/") { return base + input }
        return nil
    }
    var errors = 0
    func register(_ json: String) {
        page.registerImportMap(json, baseURL: base, parseURL: parse) { _, error in if error { errors += 1 } }
    }
    func resolve(_ key: String, _ from: String) -> String? {
        page.resolveImport(key, baseURL: from, remember: true, parseURL: parse)
    }
    #expect(page.evaluateClassicScript("JSON.parse=()=>{throw 1}; Object.prototype.imports={bad:'https://bad.test/'}", sourceURL: base) == nil)
    register(#"{"imports":{"a":"https://one.test/a","pkg/":"https://one.test/pkg/","blocked":null}}"#)
    #expect(resolve("a", scoped) == "https://one.test/a")
    #expect(resolve("pkg/x", scoped) == "https://one.test/pkg/x")
    #expect(resolve("blocked", base) == nil)
    register(#"{"scopes":{"https://example.test/scoped/":{"a":"https://two.test/a","pkg/x":"https://two.test/x","fresh":"https://two.test/f"}},"integrity":{"https://one.test/a":"first"}}"#)
    #expect(resolve("a", scoped) == "https://one.test/a")
    #expect(resolve("pkg/x", scoped) == "https://one.test/pkg/x")
    #expect(resolve("fresh", scoped) == "https://two.test/f")
    #expect(resolve("fresh", base) == nil)
    register(#"{"integrity":{"https://one.test/a":"second"},"imports":{"a":"https://two.test/a"}}"#)
    #expect(page.integrityForModuleURL("https://one.test/a") == "first")
    register(#"{"imports":{"leak":"https://bad.test/"},"scopes":{"invalid":[]}}"#)
    #expect(errors == 1)
    #expect(resolve("leak", base) == nil)
    #expect(resolve("bad", base) == nil)
}
#endif

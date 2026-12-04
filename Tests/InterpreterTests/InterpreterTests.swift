import Testing
@testable import Interpreter

@Test func shellBuiltinPrivateFieldsStayOffOrdinaryObjectsAndScripts() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments:[], dollarVM:true, output:{ _ in })
    let result = try realm.evaluate("""
        const put = $vm.createBuiltin('(function (o,v) { @putByIdDirectPrivate(o,"next",v); })');
        const get = $vm.createBuiltin('(function (o) { return @getByIdDirectPrivate(o,"next"); })');
        const argument = $vm.createBuiltin('(function (a) { a=42; return @argument(0); })');
        const object = {next:17};
        put(object, {answer:42});
        gc();
        if (get(object).answer !== 42 || object.next !== 17 || Reflect.ownKeys(object).length !== 1) throw 'private field';
        if (argument() !== undefined || argument(1) !== 42) throw 'argument';
        let rejected = false;
        try { eval('@argument(0)'); } catch (e) { rejected = e instanceof SyntaxError; }
        if (!rejected) throw 'intrinsic parsed in guest script';
        """)
    #expect(result.kind == "return")
}

@Test func shellGlobalCollectionPreservesEscapedIntrinsicsAndProperties() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments:[], dollarVM:true, output:{ _ in })
    let result = try realm.evaluate("""
        const first = $vm.createGlobalObject();
        const foreignArray = first.Array;
        const accessor = $vm.createCustomTestGetterSetter();
        const child = Object.create(accessor);
        const value = {};
        child.customAccessor = value;
        if (value.result !== child || child.customValue !== accessor) throw 'receiver';
        child.customValue = 42;
        if (child.customValue !== 42 || accessor.customValue !== accessor) throw 'holder';
        const descriptor = Object.getOwnPropertyDescriptor(accessor, 'customValue');
        if (descriptor.value !== accessor || !descriptor.writable || 'get' in descriptor) throw 'descriptor';
        for (let i = 0; i < 20; ++i) $vm.createGlobalObject();
        gc();
        if (Object.getPrototypeOf(new foreignArray()) !== first.Array.prototype) throw 'foreign intrinsic';
        """)
    #expect(result.kind == "return")
    realm.collectObjects()
    #expect(realm.realmRecords.records.count == 2)
}

@Test func evaluationHasAFreshEnvironment() throws {
    #expect(try evaluate("let local = 5; local").kind == "return")
    #expect(try evaluate("local").name == "ReferenceError")
}

@Test func unsupportedSyntaxAndResourceLimitsHaveSeparateOutcomes() throws {
    #expect(try evaluate("import.meta").name == "SyntaxError")
    #expect(try evaluate("let f = () => 1; f()").kind == "return")
    #expect(try evaluate("()").name == "SyntaxError")
    let nested = String(repeating: "(", count: 200) + "1" + String(repeating: ")", count: 200)
    #expect(try evaluate(nested).kind == "limit")
    #expect(try evaluate(String(repeating: " ", count: 524_289)).kind == "limit")
    let doubling = "let x = 'xx';" + String(repeating: "x = x + x;", count: 22)
    guard case .number(let size)? = try evaluate(doubling + "x.length").value else {
        Issue.record("large concatenated string did not return its length")
        return
    }
    #expect(size == String(Double(8_388_608).bitPattern,radix:16))
}

@Test func longFlatExpressionsUseAnExplicitStack() throws {
    let result = try evaluate("0" + String(repeating: "+1", count: 5000))
    guard case .number(let bits) = result.value else { Issue.record("expected a number"); return }
    #expect(bits == String(Double(5000).bitPattern, radix: 16))
}

@Test func deeplyLinkedObjectsSerializeWithoutRecursion() throws {
    let result = try evaluate("let x=null;" + String(repeating: "x={next:x};", count: 1000) + "x")
    #expect(result.objects?.count == 1000)
}

@Test func explicitErrorsKeepMessageCodeUnits() throws {
    let result = try evaluate(#"throw new Error('\uD800')"#)
    #expect(result.name == "Error")
    guard case .string(let message) = result.objects?.first?.properties.first?.value else {
        Issue.record("missing message"); return
    }
    #expect(message == [0xd800])
}

@Test func scriptsShareARealmAndPreserveLexicalBindings() throws {
    let realm = JavaScriptRealm()
    #expect(try realm.evaluate("let x = 2; var f = () => ++x;").kind == "return")
    #expect(try realm.evaluate("if (f() !== 3 || 'x' in globalThis) throw 'bad binding'").kind == "return")
    #expect(try realm.evaluate("var x").name == "SyntaxError")
    #expect(try realm.evaluate("let y=y;").name == "ReferenceError")
    #expect(try realm.evaluate("y").name == "ReferenceError")
    #expect(try JavaScriptRealm().evaluate("f()").name == "ReferenceError")
}

@Test func optimizedCallsObserveReplacedMethodsAndReceiverCoercion() throws {
    let result = try evaluate("""
        const events = [];
        const box = {test(a, b) { return a === b; }};
        function check(a, b) {
            try { if (box.test(a, b)) return true; }
            catch (error) { return error; }
            return false;
        }
        if (!check(1, 1) || check(2, 3)) throw "initial method";
        Object.defineProperty(box, "test", {get() {
            events.push("get");
            return function () { events.push(this === box); throw "wrapped"; };
        }});
        if (check(1, 1) !== "wrapped" || events.join() !== "get,true") throw "accessor";
        function readTime(x) { let date = new Date(x); return date.getTime(); }
        if (readTime(11) !== 11) throw "numeric date";
        if (readTime({valueOf() { events.push("coerce"); return 12; }}) !== 12) throw "coercion";
        function shadow() {
            function local(n) { const date = new Date(n); return date.getTime(); }
            if (local(1) !== 1) throw "first date";
            eval("var Date = function () { this.getTime = () => 7; }");
            if (local(1) !== 7) throw "shadowed date";
        }
        shadow();
        Date.prototype.getTime = function () { events.push("replaced"); return 13; };
        if (readTime(0) !== 13 || events.join() !== "get,true,coerce,replaced") throw "date method";
        """)
    #expect(result.kind == "return")
}

@Test func callbacksPropagateThrowsAndInstructionLimits() throws {
    #expect(try evaluate("try { [1].map(()=>{throw 17}) } catch(e) { if(e!==17) throw e }").kind == "return")
    #expect(try evaluate("try { [1].map(()=>{while(true){}}) } catch(e) {}").kind == "limit")
    #expect(try evaluate("try { [1].map(()=>Atomics.wait(new Int32Array(new SharedArrayBuffer(4)),0,0)) } catch(e) {}").kind == "unsupported")
    #expect(try evaluate("function f(){return f()} try{f()}catch(e){if (!(e instanceof RangeError)) throw e}").kind == "return")
}

@Test func testShellRunsScriptsAndNestedEvaluationsInOneGlobal() throws {
    enum FixtureError: Error { case missingScript }
    let realm = JavaScriptRealm()
    var output: [String] = []
    realm.installTestShell(arguments: ["a"], readScript: { path, origin in
        switch (path, origin) {
        case ("first.js", "file:///app/start.js"):
            return ("file:///app/sub/first.js", "const loaded = load('second.js','caller relative'); loaded+1")
        case ("second.js", "file:///app/sub/first.js"):
            return ("file:///app/sub/second.js", "shared")
        default: throw FixtureError.missingScript
        }
    }, output: { output.append($0) })
    #expect(try realm.evaluate("let shared = 40;").kind == "return")
    #expect(try realm.evaluate("print($262.evalScript('shared + 2'),arguments[0])").kind == "return")
    #expect(try realm.evaluate("let runs=0; for(let i=0;i<testLoopCount;i++){runs++} print(runs,OSRExit(),isFinalTier())").kind == "return")
    #expect(try realm.evaluate("print(load('first.js','caller relative'),loaded)", origin: "file:///app/start.js").kind == "return")
    #expect(try realm.evaluate("load('missing.js')").name == "Error")
    #expect(output == ["42 a", "100 undefined false", "41 40"])
    #expect(try realm.evaluate("throw new TypeError('deliberate assertion failure')").name == "TypeError")
}

@Test func atomicWakeRunsInAHostTaskAfterMicrotasks() throws {
    let realm = JavaScriptRealm()
    #expect(try realm.evaluate("""
        const ints = new Int32Array(new SharedArrayBuffer(4));
        let state = "waiting";
        Atomics.waitAsync(ints, 0, 0).value.then(value => { state = value });
        if (Atomics.notify(ints, 0) !== 1) throw "missing waiter";
        """).kind == "return")
    try realm.drainJobs()
    #expect(try realm.evaluate("if (state !== 'waiting') throw state").kind == "return")
    try realm.runReadyTasks()
    #expect(try realm.evaluate("if (state !== 'ok') throw state").kind == "return")
}

@Test func htmlDDAInTheTestShellIsCallableAndFalsy() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments: [], output: { _ in })
    let result = try realm.evaluate("""
        const x = $262.IsHTMLDDA;
        if (typeof x !== 'undefined' || Boolean(x) || x !== x || x === undefined) throw 1;
        if (x != null || x != undefined || x() !== null) throw 2;
        if ((x ?? 1) !== x || Object.getPrototypeOf(x) !== Object.prototype) throw 3;
        """)
    #expect(result.kind == "return")
}

@Test func collectionPreservesCapturedScopesAndGeneratorContinuations() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments:[], compact:true, output:{ _ in })
    let result = try realm.evaluate("""
        let readers = [];
        function* values() { let x = 3; yield x; yield ++x; }
        let iter = values(); iter.next();
        function run() {
            for (let i = 0; i < 5000; ++i) {
                let local = i + 1;
                if (i % 1000 === 0) readers.push(() => [i, local]);
            }
        }
        run(); gc();
        if (readers.map(f => f().join('/')).join() !== '0/1,1000/1001,2000/2001,3000/3001,4000/4001') throw 1;
        if (iter.next().value !== 4) throw 2;
        """)
    #expect(result.kind == "return")
}

@Test func workerAtomicsShareBytesAndDeliverAsyncNotification() throws {
    guard #available(macOS 15, iOS 18, tvOS 18, watchOS 11, *) else { return }
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments:[],canBlock:false,output:{ _ in })
    let result = try realm.evaluate("""
        let a = new Int32Array(new SharedArrayBuffer(8)), response;
        try { Atomics.wait(a, 0, 1, 0); throw 1 } catch (e) { if (!(e instanceof TypeError)) throw e }
        let wait = Atomics.waitAsync(a, 0, 0);
        wait.value.then(v => response = v);
        $262.agent.start(`$262.agent.receiveBroadcast((b, id) => {
            let v = new Int32Array(b);
            if (id !== 11) throw 2;
            for (let i=0; i<1000; ++i) Atomics.add(v,1,1);
            $262.agent.report(Atomics.notify(v,0,1));
        }); $262.agent.leaving()`);
        $262.agent.broadcast(a.buffer,11);
        for (let i=0; i<1000; ++i) Atomics.add(a,1,1);
        let report;
        while ((report=$262.agent.getReport()) === null) $262.agent.sleep(1);
        if (report !== '1' || a[1] !== 2000) throw 3;
        """)
    #expect(result.kind == "return")
    try realm.runShellTasks()
    #expect(try realm.evaluate("if (response !== 'ok') throw response").kind == "return")
}

@Test func realmsHaveIndependentBindingsAndSharedObjectIdentity() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments:[],output:{ _ in })
    let result = try realm.evaluate("""
        let local = 1;
        const other = $262.createRealm(), foreign = other.global;
        other.evalScript("let local = 5; Array.prototype.extra = local");
        if (other.evalScript("local") !== 5 || local !== 1 || [].extra !== undefined) throw "bindings";
        if (Array === foreign.Array || foreign.Array.prototype.constructor !== foreign.Array) throw "intrinsics";
        if (Symbol.for('shared') !== foreign.Symbol.for('shared') || Symbol.iterator !== foreign.Symbol.iterator) throw "symbols";
        const buffer = new ArrayBuffer(4), view = new foreign.Uint8Array(buffer);
        view[0] = 7;
        if (new Uint8Array(buffer)[0] !== 7 || view.buffer !== buffer) throw "buffer identity";
        const mapped = Array.prototype.map.call(new foreign.Array(4), x => x);
        if (Object.getPrototypeOf(mapped) !== Array.prototype) throw "array species";
        const target = other.evalScript("(function F() {})"); target.prototype = null;
        if (Object.getPrototypeOf(Reflect.construct(Object, [], target)) !== foreign.Object.prototype) throw "prototype";
        const fail = other.evalScript("() => null.x");
        try { fail(); throw "no exception" } catch(e) { if (!(e instanceof foreign.TypeError)) throw "exception realm" }
        foreign.Promise.resolve().then(other.evalScript("() => globalThis.delivered = local"));
        """)
    #expect(result.kind == "return")
    try realm.drainJobs()
    #expect(try realm.evaluate("if (foreign.delivered !== 5 || 'delivered' in globalThis) throw 'job realm'").kind == "return")
}

@Test func heapCollectionPreservesReachableGuestState() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments:[],output:{ _ in })
    let result = try realm.evaluate("""
        function counter(x) { return () => ++x.value }
        const increment = counter({value:40});
        const prototype = {answer:12};
        const inherited = Object.create(prototype);
        const map = new Map([[inherited,{answer:18}]]);
        const view = new Uint8Array(3);
        view[1] = 23;
        function* saved() { let held={answer:17}; yield 1; yield held; }
        const iterator = saved();
        iterator.next();
        for (let i = 0; i < 2000; ++i) { let x = {}; x.cycle = x; }
        gc();
        if (increment() !== 41 || inherited.answer !== 12 || map.get(inherited).answer !== 18 ||
            view[1] !== 23 || iterator.next().value.answer !== 17) throw "lost object";
        """)
    #expect(result.kind == "return")
    #expect(realm.heap.count - realm.heap.liveCount >= 2000)
}

@Test func heapCollectionProtectsPendingPromiseCallbacks() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments:[],output:{ _ in })
    let result = try realm.evaluate("""
        let finish, observed;
        new Promise(resolve => {finish = resolve}).then(x => {observed = x.answer});
        gc();
        finish({answer:42});
        """)
    #expect(result.kind == "return")
    try realm.drainJobs()
    #expect(try realm.evaluate("if (observed !== 42) throw 'lost callback'").kind == "return")
}

@Test func collectionInsideArrayCallbackKeepsPartiallyBuiltResult() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments:[],output:{ _ in })
    let result = try realm.evaluate("""
        const built = [10,20].map(n => {
            for (let i = 0; i < 80; ++i) { let o = {}; o.self = o; }
            gc();
            return {n};
        });
        if (built[0].n + built[1].n !== 30) throw "lost intermediate result";
        """)
    #expect(result.kind == "return")
    #expect(realm.heap.count - realm.heap.liveCount >= 80)
}

@Test func collectionInsideEvalAndDefaultParametersPreservesOuterObjects() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments:[], output:{ _ in })
    let result = try realm.evaluate("""
        function build(first, second = eval("for (let i=0; i<300; ++i) ({i}); void 0; gc(); first")) {
            return first === second && second.value === 42;
        }
        if (!build({value:42})) throw 'lost parameter';
        const parts = [{value:1}, {value:2}].map(x => eval("gc(); ({value:x.value*3})"));
        if (parts[0].value !== 3 || parts[1].value !== 6) throw 'lost mapped element';
        """)
    #expect(result.kind == "return")
    let collected = realm.heap.count - realm.heap.liveCount
    #expect(collected >= 300)
}

@Test func weakReferencesAndFinalizersRespectJobBoundaries() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments:[],output:{ _ in })
    #expect(try realm.evaluate("""
        let count=0;
        const registry=new FinalizationRegistry(x => { count += x });
        const map=new WeakMap();
        let target={}, ref=new WeakRef(target);
        map.set(target,{key:target});
        registry.register(target,42);
        target=undefined;
        gc();
        if (!ref.deref()) throw "collected in its creating job";
        """).kind == "return")
    try realm.runShellTasks()
    #expect(try realm.evaluate("gc(); if (ref.deref() !== undefined || count !== 0) throw 'incorrect weak state'").kind == "return")
    try realm.runShellTasks()
    #expect(try realm.evaluate("if (count !== 42) throw 'cleanup was not delivered exactly once'").kind == "return")
}

@Test func typedArraySortingAndReversalRespectFloatingPointRepresentations() throws {
    let realm = JavaScriptRealm()
    let result = try realm.evaluate("""
        const bits = new Uint16Array([0xfc03, 0x8000, 0, 0x7c25, 0xbc00]);
        const values = new Float16Array(bits.buffer);
        function check(value, expected) {
            if (Array.from(new Uint16Array(value.buffer)).join() !== expected.join()) throw 'wrong bits';
        }
        check(values.toSorted(), [0xbc00, 0x8000, 0, 0x7e00, 0x7e00]);
        check(values.toSorted(() => 0), bits);
        check(values.toReversed(), [0xbc00, 0x7c25, 0, 0x8000, 0xfc03]);
        check(values.reverse(), [0xbc00, 0x7c25, 0, 0x8000, 0xfc03]);
        const signed = new Int8Array(400).fill(127);
        signed[0] = -128; signed[21] = -1; signed[199] = 0;
        signed.sort();
        if (signed.slice(0,4).join() !== '-128,-1,0,127') throw 'wrong signed order';
        """)
    #expect(result.kind == "return")
}

@Test func packedArrayPropertiesSurviveHolesAndLengthChanges() throws {
    let realm = JavaScriptRealm()
    let result = try realm.evaluate("""
        const a = JSON.parse('[10,20,30,40,50]');
        const sym = Symbol();
        delete a[1];
        a[8] = 80;
        a.label = 'kept';
        a[sym] = 1;
        Object.defineProperty(a, 2, {configurable:false});
        if (Reflect.set(a, 'length', 1) || a.length !== 3 || Object.hasOwn(a, 3)) throw 'truncate';
        if (1 in a || a[2] !== 30 || a[sym] !== 1) throw 'properties';
        a[1] = 15;
        Object.defineProperty(a, 0, {get() { return 9 }});
        if (a.join('/') !== '9/15/30' || Reflect.ownKeys(a).at(-1) !== sym) throw 'order';
        Object.freeze(a);
        if (!Object.isFrozen(a) || Reflect.deleteProperty(a, 1)) throw 'freeze';
        """)
    #expect(result.kind == "return")
}

@Test func labeledJumpsUnwindRetainedLexicalScopesAndFinally() throws {
    let realm = JavaScriptRealm()
    let result = try realm.evaluate("""
        const trace = [];
        let value = 'outer';
        outer: for (let i = 0; i < 3; i++) {
            { let value = i;
              try {
                for (let j = 0; j < 2; j++) {
                    { if (!j) continue; { trace.push(value); continue outer } }
                }
              } finally { trace.push(value + 10); }
            }
        }
        exit: { let value = 99; { try { break exit } finally { trace.push(value) } } }
        if (trace.join() !== '0,10,1,11,2,12,99' || value !== 'outer') throw 'scope';
        """)
    #expect(result.kind == "return")
}

@Test func globalReadsObserveDeletionsAccessorsAndLexicalBindings() throws {
    let realm = JavaScriptRealm()
    let first = try realm.evaluate("""
        globalThis.sample = 1;
        var item, reads = [];
        for (var i = 0; i < 5; i++) {
            if (i === 1) sample = 2;
            if (i === 2) {
                delete globalThis.sample;
                globalThis.different = 99;
                Object.defineProperty(globalThis, 'sample', {get() { return 7 }, configurable: true});
            }
            if (i === 3) Object.defineProperty(globalThis, 'sample', {value: 13, writable: false});
            if (i === 4) sample = -1;
            reads.push(sample);
        }
        if (reads.join() !== '1,2,7,13,13') throw 'stale global property';
        function lookup() { return sample }
        if (lookup() !== 13) throw 'global read';
        """)
    #expect(first.kind == "return")
    #expect(try realm.evaluate("let sample = 25; if (lookup() !== 25) throw 'stale lexical binding'").kind == "return")
}

@Test func scalarCallsKeepTheSignOfZeroAndObserveExternalReads() throws {
    let realm = JavaScriptRealm()
    let result = try realm.evaluate("""
        function reciprocal(x) { var one = 1; return one / x }
        function field(x) { var one = 1; return multiplier * x + one }
        var multiplier = 3;
        if (reciprocal(0) !== Infinity || reciprocal(-0) !== -Infinity) throw 'zero sign';
        if (field(2) !== 7) throw 'first read';
        multiplier = 8;
        if (field(2) !== 17) throw 'second read';
        """)
    #expect(result.kind == "return")
}

@Test func stringMatchingConsultsSymbolHooksOnObjects() throws {
    let result = try JavaScriptRealm().evaluate("""
        Object.defineProperty(Number.prototype, Symbol.match, {value() { return 42 }});
        if ('a1b'.match(1)[0] !== '1') throw 'primitive pattern';
        if ('a1b'.match(Object(1)) !== 42) throw 'boxed pattern';
        """)
    #expect(result.kind == "return")
}

@Test func datesKeepSubmillisecondsUntilClippingAndParseLocalForms() throws {
    let result = try JavaScriptRealm().evaluate("""
        if (!Object.is(Date.parse('1969-12-31T23:59:59.999515625Z'), 0)) throw 'clipping';
        if (Date.parse('275760-09-13T00:00:00Z') !== 8640000000000000) throw 'expanded year';
        if (Date.parse('1980-2-29') !== new Date(1980, 1, 29).valueOf()) throw 'local date';
        if (Date.parse('May8') !== new Date(2000, 4, 8).valueOf()) throw 'month name';
        if (Date.parse('80/2/30') !== new Date(1980, 2, 1).valueOf()) throw 'slash date';
        if (!isNaN(Date.parse('1980-2-29T00:00:00'))) throw 'ISO field width';
        """)
    #expect(result.kind == "return")
}

@Test func shadowRealmWrapsFunctionsAndCreatesErrorsInTheCaller() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments: [], shadowRealm: true, output: { _ in })
    let result = try realm.evaluate("""
        const r = new ShadowRealm();
        const other = new ShadowRealm();
        r.evaluate("var marker = 17");
        if (other.evaluate("typeof marker") !== "undefined") throw "shared global";
        const f = r.evaluate("function read(fn) { return fn(marker) }; read");
        if (f.name !== "read" || f.length !== 1 || f(x => x + 2) !== 19) throw "wrapper";
        if (Object.getPrototypeOf(f) !== Function.prototype) throw "prototype";
        for (const source of ["throw new SyntaxError('user')", "throw {get message(){throw 2}}", "({})"]) {
            try { r.evaluate(source); throw "missing failure" }
            catch (e) { if (Object.getPrototypeOf(e) !== TypeError.prototype) throw "foreign error" }
        }
        try { r.evaluate("let = ;"); throw "missing syntax failure" }
        catch (e) { if (!(e instanceof SyntaxError)) throw "syntax error realm" }
        try { f({}); throw "passed object" }
        catch (e) { if (!(e instanceof TypeError)) throw "argument error realm" }
        """)
    #expect(result.kind == "return")
}

@Test func temporalCalendarDatesRespectErasLeapMonthsAndYearBoundaries() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments: [], temporal: true, output: { _ in })
    let result = try realm.evaluate("""
        const japanese = Temporal.PlainDate.from({ calendar: "japanese", era: "showa", eraYear: 50, month: 1, day: 1 });
        if (japanese.year !== 1975 || japanese.era !== "showa") throw "era fields";
        const hebrew = new Temporal.PlainDate(2024, 3, 12, "hebrew");
        if (hebrew.month !== 7 || hebrew.monthCode !== "M06" || hebrew.monthsInYear !== 13) throw "leap year";
        const copied = Temporal.PlainDate.from({ calendar: "hebrew", year: hebrew.year, monthCode: hebrew.monthCode, day: hebrew.day });
        if (!copied.equals(hebrew)) throw "calendar conversion";
        const md = Temporal.PlainMonthDay.from({ calendar: "hebrew", monthCode: "M05L", day: 1 });
        if (md.monthCode !== "M05L" || md.day !== 1) throw "leap month";
        const jan = Temporal.PlainDate.from("2024-01-31"), feb = Temporal.PlainDate.from("2024-02-29");
        const diff = jan.until(feb, { largestUnit: "month" });
        if (diff.months !== 0 || diff.days !== 29) throw "whole months";
        """)
    #expect(result.kind == "return")
}

@Test func intlFormatsTemporalSlotsAndResolvesHistoricalLocalTime() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments: [], temporal: true, output: { _ in })
    let outcome = try realm.evaluate("""
        const date = new Temporal.PlainDate(2000, 3, 26);
        const format = new Intl.DateTimeFormat("en-US", { timeZone: "Pacific/Honolulu" });
        if (format.format(date) !== date.toLocaleString("en-US")) throw "wall date";
        try { format.formatRange(date, 0); throw "mixed inputs"; } catch (e) { if (!(e instanceof TypeError)) throw e; }
        const earlier = Temporal.ZonedDateTime.from("1919-03-31[America/Toronto]");
        const explicit = Temporal.ZonedDateTime.from("1919-03-31T00:00[America/Toronto]");
        if (explicit.epochNanoseconds - earlier.epochNanoseconds !== 1800000000000n) throw "start of day";
        const fuzzy = Temporal.ZonedDateTime.from("1952-10-15T23:59:59-11:20[Pacific/Niue]");
        const exact = Temporal.ZonedDateTime.from("1952-10-15T23:59:59-11:20:00[Pacific/Niue]");
        if (exact.epochNanoseconds - fuzzy.epochNanoseconds !== 20000000000n) throw "offset precision";
        """)
    #expect(outcome.kind == "return")
}

@Test func lunarCalendarMonthArithmeticBeforeTheJulianEpoch() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments: [], temporal: true, output: { _ in })
    let outcome = try realm.evaluate("""
        const date = Temporal.PlainDate.from({ year: -5738, calendar: "chinese", monthCode: "M09L", day: 30 });
        if (date.year !== -5738 || date.monthCode !== "M09" || date.day !== 29) throw "lunar fields";
        const next = date.add({ months: 1 });
        if (next.monthCode !== "M10" || date.until(next, { largestUnit: "months" }).toString() !== "P1M") throw "lunar arithmetic";
        """)
    #expect(outcome.kind == "return")
}

@Test func iteratorIncludesRetainsAMatchWhenClosingThrows() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments: [], iteratorMethods: .includes, output: { _ in })
    let result = try realm.evaluate("""
        let closed = 0;
        const iterator = {
            next() { return { value: NaN, done: false }; },
            return() { ++closed; throw new Error("close"); }
        };
        if (!Iterator.prototype.includes.call(iterator, NaN) || closed !== 1) throw "lost match";
        """)
    #expect(result.kind == "return")
}

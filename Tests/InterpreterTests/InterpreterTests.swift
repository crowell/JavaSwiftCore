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

@Test func charCodeAtUsesTheResolvedMethodAndUTF16Index() throws {
    let result = try evaluate(#"""
        const text = "A\uD800\uDC00\uDFFF";
        const original = String.prototype.charCodeAt;
        const proto = String.prototype;
        proto.readUnit = original;
        for (const [index, expected] of [[NaN,65], [-0.9,65], [1.9,0xD800],
                [2,0xDC00], [3,0xDFFF], [4,NaN], [Infinity,NaN], [-Infinity,NaN]]) {
            if (!Object.is(text.readUnit(index), expected)) throw "index";
        }
        function replace() { proto.readUnit = () => 17; return 0; }
        if (text.readUnit(replace()) !== 65 || text.readUnit(0) !== 17) throw "lookup order";
        if (!Number.isNaN("".charCodeAt(0)) || text.charCodeAt() !== 65) throw "empty";
        const events = [];
        const receiver = {toString() { events.push("receiver"); return text; }};
        const index = {valueOf() { events.push("index"); return 2; }};
        if (original.call(receiver,index) !== 0xDC00 || events.join() !== "receiver,index") throw "coercion";
        try { text.charCodeAt(1n); throw "bigint"; } catch (e) { if (!(e instanceof TypeError)) throw e; }
        try { new text.charCodeAt(0); throw "construct"; } catch (e) { if (!(e instanceof TypeError)) throw e; }
        """#)
    #expect(result.kind == "return")
}

@Test func numericLeafRegistersPreserveOperandValuesAndCoercion() throws {
    let source = "function f(x,y) { var original = x * y; x = x + 1; const bits = ~y; return (original - x) + bits; }"
    var parser = try Parser(Units(source.utf16))
    let fn = try #require(parser.parse().declarations.first)
    let layout = try #require(fn.body.activation)
    let numeric = try #require(NumericFunction(fn.body.code, parameters:fn.parameters, layout:layout))
    var registers = [Double]()
    #expect(numeric.call([.number(3), .number(4)], registers:&registers)?.same(.number(3)) == true)
    #expect(numeric.call([.number(3), .string([52])], registers:&registers) == nil)
    let result = try evaluate(source + """
        const calls = [];
        const boxed = {valueOf() { calls.push(1); return 4; }};
        if (f(3,boxed) !== 3 || calls.length !== 2) throw "coercion";
        if (!Number.isNaN(f(3))) throw "missing argument";
        function neg(x) { return -x; }
        if (!Object.is(neg(0), -0) || !Object.is(neg(-0), 0)) throw "zero";
        if (neg(1n) !== -1n) throw "BigInt";
        function erased(x) { x = 1; return x + 2; }
        if (erased(boxed) !== 3 || calls.length !== 2) throw "unused argument";
        function immutable(x) { const n = x + 1; n = 3; return n; }
        try { immutable(1); throw "const"; } catch (e) { if (!(e instanceof TypeError)) throw e; }
        """)
    #expect(result.kind == "return")
}

@Test func nestedNumericCallsTrackEachCalleeAndPreserveCoercionOrder() throws {
    let realm = JavaScriptRealm()
    let warm = try realm.evaluate("""
        globalThis.step = function(x) { return x + 1; };
        function mix(x, y) { return step(x) * step(y); }
        function top(x) { return mix(x, x + 1) - 1; }
        for (let i = 0; i < 80; ++i)
            if (top(i) !== (i + 1) * (i + 2) - 1) throw 'warm';
        """)
    #expect(warm.kind == "return")
    let target = try #require(realm.directDataProperty(realm.global, Units("top".utf16)))
    let id = try #require(realm.objectID(target))
    #expect(realm.heap[id].closure?.linkedNumeric != nil)
    let changed = try realm.evaluate("""
        step = x => x - 2;
        if (top(4) !== 5) throw 'replaced nested callee';
        const events = [];
        Object.defineProperty(globalThis, 'step', {configurable: true,
            get() { events.push('get'); return x => +x + 1; }});
        const boxed = {valueOf() { events.push('value'); return 3; }};
        if (mix(boxed, boxed) !== 16 || events.join() !== 'get,value,get,value') throw 'accessor order';
        Object.defineProperty(globalThis, 'step', {configurable: true, writable: true,
            value: new Proxy(x => x, {apply(_, receiver, args) { return -args[0]; }})});
        if (top(3) !== 11) throw 'proxy';
        step = function(x) { return this.base + x; }.bind({base: 5});
        if (top(3) !== 71) throw 'bound receiver';
        step = x => -x;
        for (let i = 0; i < 80; ++i) mix(i, i + 1);
        if (mix(2n, -3n) !== -6n || !Number.isNaN(mix(2))) throw 'argument type';
        """)
    #expect(changed.kind == "return")
}

@Test func nestedNumericCallsUseTheDefiningClosureAndObserveEvalShadowing() throws {
    let result = try evaluate("""
        function factory(step) {
            return function calc(x) { return step(step(x)); };
        }
        const plus = factory(x => x + 1), times = factory(x => x * 2);
        function step(x) { return x - 1; }
        function shadow() {
            function calc(x) { return step(step(x)); }
            for (let i = 0; i < 80; i++) {
                if (plus(i) !== i + 2 || times(i) !== i * 4 || calc(i) !== i - 2) throw 'closure';
            }
            eval("var step = x => x + 5");
            if (calc(1) !== 11) throw 'shadow';
        }
        shadow();
        """)
    #expect(result.kind == "return")
}

@Test func nestedGlobalReadsTrackTheResolvingEnvironmentAndPropertyLayout() throws {
    let result = try evaluate("""
        var value = 2;
        function run() {
            let total = 0;
            for (var i = 0; i < 4; i++) {
                if (i === 1) globalThis.value = 3;
                if (i === 2) eval("var value = 11");
                total += value;
            }
            return total;
        }
        if (run() !== 27 || run() !== 28) throw "shadow or new activation";
        globalThis.dynamicKey = 1;
        function repeat(change) {
            let first;
            for (var i = 0; i < 2; i++) {
                var live = dynamicKey;
                if (i) return [first, live];
                first = live;
                change();
            }
        }
        let calls = 0;
        const pair = repeat(() => {
            delete globalThis.dynamicKey;
            Object.defineProperty(globalThis, "dynamicKey", {get() { return ++calls + 7; }});
        });
        if (pair.join() !== "1,8" || calls !== 1) throw "accessor";
        function fromWith(o) { with(o) { return value; } }
        if (fromWith({}) !== 3 || fromWith({value:12}) !== 12) throw "with";
        """)
    #expect(result.kind == "return")
}

@Test func assignmentsKeepTheResolvedBindingAcrossCallbacksAndShadowing() throws {
    let result = try evaluate("""
        function run(x) {
            function change() { x = 40; return 3; }
            x += change();
            { let x = 7; x *= 2; if (x !== 14) throw "block"; }
            const obj = {x:10};
            with (obj) { x += 1; }
            if (x !== 5 || obj.x !== 11) throw "binding";
            try { uninitialized = 1; } catch (e) { if (e instanceof ReferenceError) return x; }
            let uninitialized;
        }
        function mapped(x) { x = 12; return arguments[0]; }
        if (run(2) !== 5 || mapped(3) !== 12) throw "assignment";
        """)
    #expect(result.kind == "return")
}

@Test func overwritingArrayElementsRespectsDescriptorsAndHoles() throws {
    let result = try evaluate("""
        "use strict";
        const a = [1, , 3];
        let receiver;
        const proto = Object.create(Array.prototype, {1:{set(v) { receiver = this; }}});
        Object.setPrototypeOf(a, proto);
        Object.defineProperty(a, "length", {writable:false});
        Object.seal(a);
        a[0] = 9;
        a[1] = 8;
        if (a[0] !== 9 || receiver !== a || Object.hasOwn(a, 1)) throw "element";
        Object.defineProperty(a, 2, {writable:false});
        for (const key of [2, 3, "length"]) {
            try { a[key] = 10; } catch (e) { if (e instanceof TypeError) continue; }
            throw key;
        }
        if (a.length !== 3 || a[2] !== 3) throw "descriptor";
        """)
    #expect(result.kind == "return")
}

@Test func numericArrayUpdatesRecheckTheReceiverAfterTheRightHandSide() throws {
    let result = try evaluate("""
        "use strict";
        const a = [];
        for (let i = 0; i < 128; ++i) a[i >> 2] |= 1 << (i % 4);
        if (a.length !== 32 || a.some(x => x !== 15)) throw "packed";
        const events = [];
        function replace() {
            Object.defineProperty(a, "0", {set(v) { events.push(v); }, configurable:true});
            return 2;
        }
        if ((a[-0] += replace()) !== 17 || events.join() !== "17") throw "setter after read";
        const proto = Object.create(Array.prototype, {
            32: {get() { events.push("get"); return 7; }, set(v) { events.push(v); }}
        });
        Object.setPrototypeOf(a, proto);
        if (++a[32] !== 8 || Object.hasOwn(a,32) || a.length !== 32) throw "inherited";
        if (events.join() !== "17,get,8") throw "events";
        const b = [9];
        function freezeLength() { b.length = 0; Object.defineProperty(b,"length",{writable:false}); return 2; }
        try { b[0] += freezeLength(); throw "write"; }
        catch (e) { if (!(e instanceof TypeError) || b.length !== 0) throw e; }
        const sparse = [];
        sparse[500] = 23;
        sparse[499] |= 6;
        sparse[4294967295] = 11;
        if (sparse[500]++ !== 23 || sparse[500] !== 24 || sparse[499] !== 6 ||
            ++sparse[4294967295] !== 12 || sparse.length !== 501) throw "sparse";
        """)
    #expect(result.kind == "return")
}

@Test func packedStoresInvalidateHeapReadWitnessesAndPreserveDescriptors() throws {
    let realm = JavaScriptRealm()
    let id = try #require(realm.objectID(realm.makeArray([.number(1)])))
    let beforeReplace = realm.heap.observe(id)
    #expect(realm.heap.setPackedArrayElement(id, at:0, to:.number(3)))
    #expect(!beforeReplace.valid)
    let beforeAppend = realm.heap.observe(id)
    #expect(realm.heap.setPackedArrayElement(id, at:1, to:.undefined))
    #expect(!beforeAppend.valid)
    #expect(realm.heap[id].arrayLength == 2)
    #expect(realm.heap[id].values["length"]?.same(.number(2)) == true)
    #expect(realm.heap[id].values["1"]?.same(.undefined) == true)
    #expect(realm.heap[id].permanent.contains(.string(Units("length".utf16))))
    #expect(!realm.heap.setPackedArrayElement(id, at:5, to:.null))
    let beforeGap = realm.heap.observe(id)
    #expect(realm.heap.setPackedArrayElement(id, at:5, to:.null, allowGaps:true))
    #expect(!beforeGap.valid)
    #expect(realm.heap[id].arrayLength == 6)
    #expect(realm.heap[id].values["4"] == nil)
    #expect(realm.heap[id].values["5"]?.same(.null) == true)
    #expect(!realm.heap.setPackedArrayElement(id, at:39, to:.null, allowGaps:true))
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

@Test func numericBlocksCommitInOrderAndResumeAtAnObservableRead() throws {
    let source = """
        function series(data, rounds) {
            var a=1, b=2, c=3;
            for (var i=0; i<rounds; i++) {
                a = add(a, data[i]);
                b = add(b, a);
                c = add(c, b);
            }
            return [a,b,c].join();
        }
        """
    var parser = try Parser(Units(source.utf16))
    let fn = try #require(parser.parse().declarations.first)
    #expect(fn.body.code.contains { if case .numericBlock = $0 { true } else { false } })
    let result = try evaluate(source + """
        let reads=0;
        function add(x,y) { return x+y; }
        if (series([2,3,4],3) !== "10,21,40") throw "numbers";
        const data=[2,3,4];
        Object.defineProperty(data,1,{get() { reads++; add=(x,y)=>x-y; return 3; }});
        // The target of the first call at i=1 is resolved before its argument.
        if (series(data,3) !== "2,-3,12" || reads !== 1) throw "lookup order";
        """)
    #expect(result.kind == "return")
}

@Test func numericIndexedLoopsResumeBeforeTheFirstObservableElement() throws {
    let source = """
        function accumulate(a, text, stride) {
            for (var i=0; i<text.length*stride; i+=stride)
                a[i/stride] |= text.charCodeAt(i/stride);
            return i;
        }
        """
    var parser = try Parser(Units(source.utf16))
    let fn = try #require(parser.parse().declarations.first)
    #expect(fn.body.code.contains { if case .indexedNumericLoop = $0 { true } else { false } })
    let result = try evaluate(source + """
        const a = [];
        if (accumulate(a,"abc",2)!==6 || a.join()!=="97,98,99") throw "packed";
        const log = [];
        const p = Object.create(Array.prototype);
        Object.defineProperty(p,2,{get(){ log.push("get"); return 8; },set(v){ log.push(v); }});
        const b = [1,2]; Object.setPrototypeOf(b,p);
        if (accumulate(b,"abc",3)!==9 || b.length!==2 || log.join()!=="get,107") throw "prototype";
        const c = [0, {valueOf(){ log.push("convert"); return 1; }}];
        if (accumulate(c,"abc",1)!==3 || c.join()!=="97,99,99" || log.join()!=="get,107,convert") throw "partial";
        const d = [0,0,0]; Object.defineProperty(d,1,{writable:false});
        if (accumulate(d,"abc",1)!==3 || d.join()!=="97,0,99") throw "descriptor";
        String.prototype.charCodeAt = function(i) { log.push(i); return 7; };
        const e=[]; accumulate(e,"xy",1);
        if (e.join()!=="7,7" || log.slice(-2).join()!=="0,1") throw "override";
        """)
    #expect(result.kind == "return")
}

@Test func splitWordAdditionKeepsConversionsAndOriginalCost() throws {
    let source = """
        function sum(x,y) {
            var lo=(x&255)+(y&255);
            var hi=(x>>8)+(y>>8)+(lo>>8);
            return (hi<<8)|(lo&255);
        }
        """
    var parser = try Parser(Units(source.utf16))
    let fn = try #require(parser.parse().declarations.first)
    let plan = try #require(fn.body.scalarFunction?.numeric)
    var registers: [Double] = []
    #expect(plan.call([.number(4294967295),.number(2)], registers:&registers)?.same(.number(1)) == true)
    #expect(registers.count == 3 && plan.cost > registers.count)
    let result = try evaluate(source + """
        const values=[0,-1,0xffffffff,2147483648,0.9,-1.8,1e22,Infinity,NaN];
        for (const a of values) for (const b of values)
            if (sum(a,b) !== (((a|0)+(b|0))|0)) throw "sum";
        let calls=0; const obj={valueOf(){return ++calls;}};
        if (sum(obj,4)!==5 || calls!==2) throw "coercion";
        """)
    #expect(result.kind == "return")
}

@Test func packedArrayGrowthCanScheduleCollectionBeforeTheObjectLimit() {
    let heap = HeapStorage()
    let size = 4*1024*1024 / MemoryLayout<Value>.stride
    heap.append(HeapObject(arrayLength:UInt32(size),values:PropertyStorage(packed:Array(repeating:.undefined,count:size))))
    #expect(heap.packedCollectionDue && heap.count < heap.nextCollection)
    heap.sweep(keeping:[0])
    #expect(!heap.packedCollectionDue)
    #expect(heap.indexedValue(0,at:size-1)?.same(.undefined) == true)
}

@Test func linkedNumericBlocksRecheckNestedHelperBindings() throws {
    let result = try evaluate("""
        function leaf(x) { return x+1; }
        function twice(x) { return leaf(leaf(x)); }
        function walk(x) {
            var y=0;
            for (var i=0;i<6;i++) {
                x=twice(x);
                y=y+x;
                if (i===2) leaf=function(x) { return x-1; };
            }
            return [x,y].join();
        }
        if (walk(0)!=="0,18") throw "cached helper";
        """)
    #expect(result.kind == "return")
}

@Test func numericStringReaderTracksLeafOffsetsInBothDirections() {
    let left = Units(Array(repeating:UInt16(0xD800),count:3000))
    let right: Units = [0xDFFF, 0x62, 0]
    let text = (left + right).repeated(to:15_016)
    var reader = Units.Reader(text)
    for i in Array(0..<text.count) + [4,5,3000,2999,3001,6003,0] {
        #expect(reader.codeUnit(at:Double(i)+0.25) == Double(text[i]))
    }
    #expect(reader.codeUnit(at:-0.9) == Double(text[0]))
    #expect(reader.codeUnit(at:.nan) == Double(text[0]))
    #expect(reader.codeUnit(at:Double(text.count)).isNaN)
}

@Test func stringAppendLoopsRespectBoundsCoercionAndMethodReplacement() throws {
    let source = """
        function transform(text, table) {
            var out = "", code = 0;
            for (var i = 0; i < text.length; i++) {
                code = text.charCodeAt(i);
                if (code === 95) continue;
                out += table[code & 7];
                out += String.fromCharCode(code + 1);
            }
            return out;
        }
        """
    var parser = try Parser(Units(source.utf16))
    let fn = try #require(parser.parse().declarations.first)
    #expect(fn.body.code.contains { if case .primitiveLoop = $0 { true } else { false } })
    let result = try evaluate(source + """
        if (transform("a_bc","ABCDEFGH") !== "BbCcDd") throw "output";
        if (transform("a","") !== "undefinedb") throw "missing property";
        let log = [];
        const table = new Proxy({}, {get(o,k) { log.push(k); return "x"; }});
        if (transform("a_b",table) !== "xbxc" || log.join() !== "1,2") throw "effects";
        const original = String.prototype.charCodeAt;
        String.prototype.charCodeAt = function(i) { return 65; };
        if (transform("a_b","ABCDEFGH") !== "BBBBBB") throw "override";
        String.prototype.charCodeAt = original;
        """)
    #expect(result.kind == "return")
}

@Test func numericArrayLoopsPreserveAliasesDescriptorsAndHelperEffects() throws {
    let program = """
        function choose(x, i) { return i < 2 ? x + 1 : -x; }
        function transform(dst, src, n) {
            var last = 0;
            for (var i = 0; i < n; i++) {
                dst[i] = choose(src[i], i);
                last = dst[i];
            }
            return last;
        }
        """
    var parser = try Parser(Units(program.utf16))
    let function = try #require(parser.parse().declarations.last)
    #expect(function.body.code.contains { if case .primitiveLoop = $0 { true } else { false } })
    let result = try evaluate(program + """
        let src = [1, 2, 3, 4], dst = [0, 0, 0, 0];
        if (transform(dst, src, 4) !== -4 || dst.join() !== "2,3,-3,-4") throw "dense";
        if (transform(dst, dst, 4) !== 4 || dst.join() !== "3,4,3,4") throw "aliased";
        Object.defineProperty(dst, 1, {writable:false});
        transform(dst, src, 4);
        if (dst.join() !== "2,4,-3,-4") throw "descriptor";
        let log = [];
        Object.defineProperty(src, 2, {get(){log.push(dst[0], dst[1]); return 8;}});
        transform(dst, src, 4);
        if (log.join() !== "2,4" || dst[2] !== -8) throw "getter";
        choose = function(x, i) { if (i === 2) throw i; return x + 10; };
        try { transform(dst, src, 4); throw "missing exception"; } catch (e) { if (e !== 2) throw e; }
        if (dst.join() !== "11,4,-8,-4") throw "partial writes";
        """)
    #expect(result.kind == "return")
}

@Test func packedPushUpdatesLengthAndRespectsInheritedSetters() throws {
    let source = """
        const a=[11], alias=a;
        if(a.push(12,13)!==3 || alias.join()!=="11,12,13")throw "multiple";
        const log=[], parent=Object.create(Array.prototype), b=[];
        Object.defineProperty(parent,0,{set(v){log.push(v);}});
        Object.setPrototypeOf(b,parent);
        if(b.push(7,8)!==2 || log.join()!=="7" || Object.hasOwn(b,0) || b[1]!==8)throw "setter";
        Object.defineProperty(a,"length",{writable:false});
        let caught=false;try{a.push(14);}catch(e){caught=e instanceof TypeError;}
        if(!caught || a.length!==3)throw "immutable";
        """
    #expect(try JavaScriptRealm().evaluate(source).kind == "return")
}

@Test func codeUnitAppendBatchesPreserveBranchesAndMethodLookups() throws {
    let fn = """
        function scan(s, out, n, remaining, carry) {
            var ch;
            for(var i=0;i<n;++i) {
                ch=s.charCodeAt(i);
                if(ch>127 && ch<200) { out.push(255); continue; }
                if(carry) out.push(33);
                carry=null;
                if(ch<128) { if((remaining-=1)<0) break; out.push(ch); }
                else out.push(254);
            }
            return [i, ch, remaining, carry];
        }
        """
    var parser = try Parser(Units(fn.utf16))
    let body = try parser.parse().declarations[0].body
    #expect(body.code.contains { if case .codeUnitAppendLoop = $0 { true } else { false } })
    let script = fn + """
        const a=[], text="a".repeat(700)+"éÌ"+"b".repeat(311)+"ñ";
        let r=scan(text,a,text.length,Infinity,null);
        if(r[0]!==1014 || r[1]!==241 || a.length!==1014 || a[699]!==97 || a[700]!==254 || a[702]!==98) throw "range";
        const limited=[];r=scan(text,limited,text.length,380,null);
        if(r[0]!==380 || r[2]!==-1 || limited.length!==380 || limited[379]!==97)throw "finite budget";
        let b=[];r=scan("abc",b,3,2,true);
        if(b.join()!=="33,97,98" || r[0]!==2 || r[1]!==99 || r[2]!==-1)throw "exit";
        const c=[];let gets=0,hits=0;
        Object.defineProperty(c,"push",{get(){gets++;return function(x){hits+=x}}});
        scan("ab",c,2,Infinity,null);
        if(gets!==2 || hits!==195 || c.length!==0)throw "accessor";
        const d=[], saved=String.prototype.charCodeAt;
        String.prototype.charCodeAt=function(){return 91;};
        scan("ab",d,2,Infinity,null);String.prototype.charCodeAt=saved;
        if(d.join()!=="91,91")throw "method";
        """
    #expect(try JavaScriptRealm().evaluate(script).kind == "return")
}

@Test func fusedWasmLocalArithmeticKeepsBranchesAndTraps() throws {
    let script = """
        function binary(body) {
            const mod=[0,97,115,109,1,0,0,0,1,6,1,96,1,127,1,127,3,2,1,0,
                       7,5,1,1,102,0,0,10,body.length+2,1,body.length,...body];
            return new WebAssembly.Instance(new WebAssembly.Module(new Uint8Array(mod))).exports.f;
        }
        const count=binary([1,1,127,3,64,32,1,32,0,106,33,1,32,0,65,1,107,34,0,
                            65,0,71,13,0,11,32,1,11]);
        if(count(1000)!==500500 || count(1)!==1)throw "sum";
        const divide=binary([0,65,12,32,0,65,1,107,109,11]);
        if(divide(5)!==3)throw "normal divide";
        let trapped=false;try{divide(1)}catch(e){trapped=e instanceof WebAssembly.RuntimeError;}
        if(!trapped)throw "missing trap";
        """
    #expect(try JavaScriptRealm().evaluate(script).kind == "return")
}

@Test func numericObjectLoopsForwardAliasedFieldsAndFallBackBeforeAccessors() throws {
    let declaration = """
        function move(scale) {
            var items=this.items,n=items.length;
            for (var i=0;i<n;++i) {
                var obj=items[i];
                obj.x += scale*Math.sqrt(obj.y);
                obj.y += obj.x;
            }
            return items[0].x;
        }
        """
    var parser = try Parser(Units(declaration.utf16))
    let program = try parser.parse()
    #expect(program.declarations.first?.body.numericObjectFunction != nil)
    let source = declaration + """
        const a={x:1,y:4}, group={items:[a,a],move};
        if(group.move(1)!==3+Math.sqrt(7) || a.y!==7+(3+Math.sqrt(7))) throw "alias";
        const seen=[], b={x:3,y:4}, c={x:2,get y(){seen.push(b.x);return 1;},set y(v){seen.push(v)}};
        group.items=[b,c];group.move(1);
        if(seen.join(",")!=="5,5,4" || b.y!==9) throw "getter";
        let d={x:1,y:4}, child=Object.create(d);
        group.items=[d,child];group.move(1);
        if(child.x!==3+Math.sqrt(7) || d.x!==3 || d.y!==7)throw "prototype";
        Math.sqrt=function(n){return n+1;};
        group.items=[d];group.move(2);if(d.x!==19)throw "changed intrinsic";
        """
    #expect(try JavaScriptRealm().evaluate(source).kind == "return")
}

@Test func recordedNumericFieldsReloadInputsAndInvalidateOnArrayOrDescriptorChanges() throws {
    let script = """
        const a={x:1,y:2}, b={x:4,y:3}, g={a:[a,b]};
        function advance(dt) {
            var list=this.a, n=list.length;
            for(var i=0;i<n;++i) { var v=list[i]; v.x+=dt*v.y; v.y+=1; }
            return list[0].x;
        }
        g.go=advance;
        if(g.go(1)!==3 || g.go(2)!==9 || g.go(-1)!==5 || b.x!==10)throw "changing arguments";
        a.y=7;if(g.go(0.5)!==8.5)throw "external numeric write";
        g.a[1]=a;if(g.go(1)!==25.5 || a.y!==10)throw "alias change";
        let reads=0,value=2;Object.defineProperty(a,"y",{get(){reads++;return value},set(x){value=x}});
        if(g.go(2)!==35.5 || reads!==4 || value!==4)throw "descriptor";
        g.a=[b];if(g.go(2)!==27 || b.y!==8)throw "new array";
        """
    #expect(try JavaScriptRealm().evaluate(script).kind == "return")
}

@Test func promotedNumericNamesKeepOrdinaryKeyOrderAndInvalidateDeletedOffsets() throws {
    var props = PropertyStorage()
    let x = Units("x".utf16), y = Units("y".utf16)
    props[x] = .number(1); props[y] = .number(3)
    let saved = props, offset = props.numericOffset(x)
    let i = try #require(offset)
    props[globalSlot:i] = .number(2)
    #expect(props[x]?.same(.number(2)) == true && saved[x]?.same(.number(1)) == true)
    props[x] = nil; props["z"] = .number(7); props[x] = .number(9)
    #expect(props.keys == [.string(y),.string(Units("z".utf16)),.string(x)])
    let js = """
        const record={x:1,y:2}, obj={rows:[record]};
        function next(dt){var a=this.rows;for(var i=0;i<a.length;++i){var b=a[i];b.x+=b.y*dt;}return a[0].x;}
        obj.next=next;if(obj.next(2)!==5 || obj.next(1)!==7)throw "first";
        delete record.y;record.z=100;record.y=4;
        if(obj.next(2)!==15 || record.z!==100 || Object.keys(record).join()!=="x,z,y")throw "slot reuse";
        """
    #expect(try JavaScriptRealm().evaluate(js).kind == "return")
}

@Test func reverseFilledArrayPrefixesKeepKeysHolesAndDescriptors() throws {
    var props = PropertyStorage(packed:[])
    props["tag"] = .number(1)
    props["9"] = .number(9)
    for i in (0..<5).reversed() { props[indexedKey(i)] = .number(Double(i)) }
    #expect(props.packedCount == 5 && props.hasSparseIndices)
    props.truncate(to:5)
    #expect(props.denseValues(length:5)?.count == 5)
    let js = """
        const a=[];a.tag=1;const key=Symbol("key");a[key]=2;
        a[5]=5;Object.defineProperty(a,"3",{value:3,writable:false,enumerable:false,configurable:true});
        a[2]=2;a[1]=1;a[0]=0;
        if(a.length!==6 || 4 in a || Object.getOwnPropertyNames(a).join()!=="0,1,2,3,5,length,tag")throw "order";
        if(Reflect.set(a,3,8) || a[3]!==3 || Object.keys(a).join()!=="0,1,2,5,tag")throw "descriptors";
        delete a[1];a.length=3;if(1 in a || 3 in a || a[key]!==2 || a[2]!==2)throw "truncate";
        """
    #expect(try JavaScriptRealm().evaluate(js).kind == "return")
}

@Test func typedDotChecksAffineIndexBoundsAndAccumulatorOrder() throws {
    let source = """
        function dot(a,b,j,k,n) {
            var total=-0, i=0;
            do {
                total=total + +a[(j+(i<<2))>>2] * +b[(k+i*8|0)>>2];
                i=i+1|0;
            } while ((i|0)!==n);
            return total;
        }
        const buf=new ArrayBuffer(64);
        const a=new Float32Array(buf,4,8), b=new Float32Array(buf,8,8);
        a.set([1,2,3,4,5,6,7,8]);
        if(dot(a,b,0,0,3)!==28) throw "strides";
        if(!Number.isNaN(dot(a,b,2147483644,0,3))) throw "wrapped index";
        let calls=0;
        const obj={valueOf(){++calls;return 2;}};
        if(dot([obj],[3],0,0,1)!==6 || calls!==1) throw "coercion";
        """
    var parser = try Parser(Units(source.utf16))
    let program = try parser.parse()
    #expect(program.declarations.first?.body.code.contains {
        if case .typedDotLoop = $0 { return true }; return false
    } == true)
    #expect(try JavaScriptRealm().evaluate(source).kind == "return")
}


@Test func sparseDotStreamsCrossPagesInBothDirectionsAndReadZeros() throws {
    let realm = JavaScriptRealm()
    // The standalone realm pages a two-MiB buffer. The last word in the
    // first page and the first in its neighbor use distinct backing arrays.
    let store = try ByteStore(size:2_097_152,maximum:nil,shared:false,owner:realm)
    #expect(store.isPaged)
    let js = """
        function dot(a,b,j,k,n){
            var sum=0,i=0;
            do{sum=sum+ +a[(j+(i<<2))>>2]*+b[(k-(i<<2))>>2];i=i+1|0;}while((i|0)!==n);
            return sum;
        }
        const ab=new ArrayBuffer(2097152);
        const v=new Float32Array(ab,4);
        v[1022]=2;v[1023]=-3;v[1024]=4;
        v[2046]=10;v[2047]=5;v[2048]=-1;
        if(dot(v,v,4088,8192,3)!==23)throw 'cross-page dot';
        if(dot(v,v,4088,32764,3)!==0)throw 'unallocated page';
        v[2047]=6;
        if(dot(v,v,4088,8192,3)!==20)throw 'stale snapshot';
        """
    var parser = try Parser(Units(js.utf16))
    let code = try parser.parse().declarations[0].body.code
    #expect(code.contains { if case .typedDotLoop = $0 { true } else { false } })
    #expect(try realm.evaluate(js).kind == "return")
}

@Test func batchedRecordOffsetsPreserveCopiesAndRegisterOrder() throws {
    var props = PropertyStorage()
    props["x"] = .number(2)
    props["y"] = .number(3)
    let first = props.numericOffset(Units("x".utf16)), second = props.numericOffset(Units("y".utf16))
    let x = try #require(first), y = try #require(second)
    let slots = [NumericFieldSlot(offset:x,register:1),NumericFieldSlot(offset:y,register:0)]
    let saved = props
    var registers = [0.0,0.0]
    #expect(props.loadNumericSlots(slots,into:&registers))
    #expect(registers == [3,2])
    props.storeNumericSlots(slots,from:[7.0,8.0])
    #expect(props["x"]?.same(.number(8)) == true && props["y"]?.same(.number(7)) == true)
    #expect(saved["x"]?.same(.number(2)) == true && saved["y"]?.same(.number(3)) == true)
}

@Test func collectionCallsPreserveLiveMethodsAndReceiverBrands() throws {
    let source = """
        const k={}, m=new Map([[k,3]]), s=new Set([k]), weak=new WeakMap([[k,9]]);
        if(m.get(k)!==3 || !s.has(k) || weak.get(k)!==9 || m.size!==1) throw "lookup";
        if(Set.prototype.keys!==Set.prototype.values) throw "key alias";
        let caught=false;
        try { Map.prototype.get.call(s,k); } catch(e) { caught=e instanceof TypeError; }
        if(!caught) throw "brand";
        const get=m.get; m.get=()=>99;
        if(m.get(k)!==99 || get.call(m,k)!==3) throw "overridden method";
        """
    #expect(try JavaScriptRealm().evaluate(source).kind == "return")
}

@Test func postTestedNumericStoresRespectBoundsAndSparsePages() throws {
    let source = """
        function fill(a, start, count, value) {
            var i = 0;
            do { a[start + i] = +value + i; i = i + 1; } while (i < count);
            return i;
        }
        let a = new Uint8ClampedArray(4);
        if (fill(a,-1,4,1.5) !== 4 || a.join() !== '2,4,4,0') throw 'bounds or rounding';
        let ab = new ArrayBuffer(2097152), view = new Float32Array(ab,4);
        fill(view,1021,4,1.25);
        if (view[1021] !== 1.25 || view[1024] !== 4.25) throw 'first page allocation';
        fill(view,1021,4,-2.5);
        if (view[1021] !== -2.5 || view[1024] !== 0.5) throw 'resident pages';
        let effects = [];
        fill(new Proxy({}, {set(o,k,v){effects.push(k,v);return true;}}),0,2,
             {valueOf(){effects.push('coerce');return 4;}});
        if (effects.join() !== 'coerce,0,4,coerce,1,5') throw 'coercion order';
        let z = new Float64Array(3);
        if (fill(z,0,0,7) !== 1 || z.join() !== '7,0,0') throw 'post-test';
        """
    var parser = try Parser(Units(source.utf16))
    let function = try #require(parser.parse().declarations.first)
    #expect(function.body.code.contains { if case .primitiveLoop = $0 { true } else { false } })
    #expect(try JavaScriptRealm().evaluate(source).kind == "return")
}

@Test func stridedArrayWritesObserveOverlapAndNonNumericElements() throws {
    var parser = try Parser(Units("""
        function copy(dst,src) {
            var offset=1;
            for(var i=0;i<width;i++) { dst[offset]=src[offset]; ++offset; }
        }
        """.utf16))
    let fn = try #require(parser.parse().declarations.first)
    #expect(fn.body.code.contains { if case .primitiveLoop = $0 { true } else { false } })

    let result = try JavaScriptRealm().evaluate("""
        const n=12;
        function solve(x,y,start,back,front,mix,scale) {
            var last=2, i=0;
            for(i=1;i<=n;i++)
                last = x[start] = (y[start]+mix*(last+x[++start]+x[++back]+x[++front]))*scale;
            return [last,start,back,front,i].join(",");
        }
        function slow(x,y,start,back,front,mix,scale) {
            var last=2,i=0;
            while(i++<n) {
                const dest=start;
                const value=(y[start]+mix*(last+x[++start]+x[++back]+x[++front]))*scale;
                x[dest]=value; last=value;
            }
            return [last,start,back,front,i].join(",");
        }
        function run(extra) {
            const a=Array.from({length:50},(_,i)=>i), b=a.slice(), y=a.slice();
            if(extra) a[18]=b[18]={valueOf(){return 1.25;}};
            if(solve(a,y,10,8,12,0.75,0.5)!==slow(b,y,10,8,12,0.75,0.5) || a.join()!==b.join()) throw "stencil";
        }
        run(false); run(true);
        function skip(a,b,n) { for(var i=0;i<n;i++){a[i]=b[i];i=i+1;} }
        const a=Array(6).fill(0);skip(a,[1,2,3,4,5,6],6);
        if(a.join()!=="1,0,3,0,5,0") throw "changed counter";
        """)
    #expect(result.kind == "return")
}

@Test func nestedDotBatchesReadTheCurrentTypedArrayOnOverlap() throws {
    let source = """
        function row(a,base) {
            var c=0,i=0,sum=0,offset=0;
            do {
                offset=base+(c<<2)|0;
                a[offset>>2]=0;
                sum=0;i=0;
                do {
                    sum=sum+ +a[i<<2>>2]*+a[(16+(i<<2)|0)>>2];
                    i=i+1|0;
                } while((i|0)!==4);
                a[offset>>2]=sum;
                c=c+1|0;
            } while((c|0)!==4);
        }
        """
    var parser = try Parser(Units(source.utf16),nestingLimit:64)
    let fn = try #require(parser.parse().declarations.first)
    #expect(fn.body.code.contains { if case .primitiveLoop = $0 { true } else { false } })
    let script = """
        function reference(a,base) {
            for (let c=0;c<4;c++) {
                const out=(base>>2)+c; a[out]=0;
                let sum=0;
                for(let i=0;i<4;i++) sum+=a[i]*a[4+i];
                a[out]=sum;
            }
        }
        for (const type of [Float32Array,Int8Array]) {
            for (const base of [0,4,16,32,60]) {
                const left=type.from([2,-3,4,7,1.25,12,-2,7,11,12,13,14,15,16,17,18]);
                const right=new type(left);
                row(left,base);reference(right,base);
                if(left.join()!==right.join()) throw 'typed values at '+base;
            }
        }
        """
    let realm = JavaScriptRealm()
    realm.parserNestingLimit = 64
    #expect(try realm.evaluate(source+script).kind == "return")
}

@Test func denseNumberStoragePreservesHolesDescriptorsAndDetachedCopies() throws {
    var a = PackedElements((0..<128).map { .number(Double($0)) })
    let b = a
    a[3] = .number(-0.0)
    #expect(a.numbers?[3].bitPattern == (-0.0 as Double).bitPattern && b.numbers?[3] == 3)
    a[4] = .string([65])
    #expect(a.numbers == nil && a[4].same(.string([65])) && b[4].same(.number(4)))
    let source = """
        let a=[]; for (let i=0;i<200;i++) a.push(i);
        delete a[12]; if (12 in a || a.length!==200) throw "hole";
        a[48]={n:4}; Object.defineProperty(a,33,{get(){return 91;}});
        a.length=90; if(a[33]!==91 || a[48].n!==4 || a.pop()!==89 || a.length!==89) throw "array";
        """
    #expect(try JavaScriptRealm().evaluate(source).kind == "return")
}

@Test func chainedPackedStoresKeepCapturedIndicesAndFeedAllDestinations() throws {
    let source = """
        const a=Array(180).fill(1), b=Array(180).fill(2), c=Array(180).fill(3);
        function fill(a,b,c,n){for(var i=0;i<n;++i) a[i]=b[i+1]=c[i+2]=i;}
        fill(a,b,c,150);
        if(a[72]!==72 || b[73]!==72 || c[74]!==72 || b[0]!==2 || c[1]!==3)throw "chained";
        fill(a,a,a,140);if(a[100]!==100 || a[140]!==139 || a[141]!==139)throw "alias";
        function side(a,b,n){var j=0;for(var i=0;i<n;++i) a[j]=b[i]=(j=i+1);}
        side(a,b,125);if(a[87]!==88 || b[124]!==125)throw "index";
        """
    #expect(try JavaScriptRealm().evaluate(source).kind == "return")
}

@Test func shortCircuitArrayBoundsRespectAliasesAndLengthGetters() throws {
    let fn = """
        function copy(a,b,k,n){for(var i=0;i<n;++i) {
            if(i+k>=b.length || i>=a.length) break;
            b[i+k]=a[i];
        }return i;}
        """
    var parser = try Parser(Units(fn.utf16))
    #expect(try parser.parse().declarations[0].body.code.contains { if case .primitiveLoop = $0 { true } else { false } })
    let script = fn + """
        const a=[1,2,3], b=new Uint8Array(5);
        if(copy(a,b,1,8)!==3 || b.join()!=="0,1,2,3,0")throw "copy";
        let log=[];Object.defineProperty(a,2,{get(){log.push(2);return 4;}});
        Object.defineProperty(b,"length",{get(){log.push(1);return 3;}});
        if(copy(a,b,1,8)!==2 || log.join()!=="1,1,1")throw "short circuit";
        function growing(a){for(var i=0;i<5;++i){if(i>=a.length)break;a[i+1]=i;}return i;}
        let c=[0];if(growing(c)!==5 || c.join()!=="0,0,1,2,3,4")throw "alias";
        """
    #expect(try JavaScriptRealm().evaluate(script).kind == "return")
}

@Test func countedArrayLoopsGuardUndefinedInputsAndTypedConversions() throws {
    let source = """
        function fill(a) {
            var late, copy, previous=0, untouched;
            for(var i=0;i<32;++i) {
                i<16 ? a[i]=i+257 : (late=a[i-16]+1, a[i]=late);
                copy=a[i]; previous=copy+previous;
                if(i<0) untouched=i;
            }
            return [previous,late,typeof untouched];
        }
        let packed=Array(700).fill(0), typed=new Uint8Array(700);
        if(fill(packed).join()!=="8480,273,undefined" || packed[31]!==273 || packed[32]!==0)throw "packed";
        if(fill(typed).join()!=="288,17,undefined" || typed[31]!==17 || typed[32]!==0)throw "typed";
        function readBeforeWrite(a) {var y;for(var i=0;i<16;i++){a[i]=y+1;if(i===7)y=10;}return y;}
        let a=Array(16).fill(0);
        if(readBeforeWrite(a)!==10 || !a.slice(0,8).every(Number.isNaN) || a[8]!==11)throw "undefined read";
        """
    #expect(try JavaScriptRealm().evaluate(source).kind == "return")
}

@Test func countedTypedStoresForwardNarrowedElementsAndKeepAssignmentValues() throws {
    let result = try JavaScriptRealm().evaluate("""
        function accumulate(table,base) {
            var sum=0,early,assigned=0,previous=0;
            for(var i=0;i<32;i++){
                if(i>=8) early=table[(i-1)&3];
                assigned=table[i&3]=base+i+0.5;
                previous=table[i&3];
                sum+=previous;
            }
            return [sum,early,assigned,previous].join();
        }
        for (const pair of [[Uint8Array,251],[Int8Array,122],[Uint8ClampedArray,239],
                           [Uint32Array,-50],[Float32Array,16777216],[Float64Array,2]]) {
            const C=pair[0],base=pair[1],table=new C(4),want=new C(1);
            let sum=0,last=0,before=0;
            for(let j=0;j<32;j++){before=last;want[0]=base+j+0.5;last=want[0];sum+=last;}
            if(accumulate(table,base)!==[sum,before,base+31.5,last].join())throw C.name;
        }
        """)
    #expect(result.kind == "return")
}

@Test func preSizedArrayStoresRespectHolesAndInheritedDescriptors() throws {
    let result = try evaluate("""
        function put(a, i, v) { "use strict"; a[i] = v; }
        const a = new Array(5);
        for (let i = 0; i < 3; ++i) put(a, i, i + 10);
        put(a, 1, 99);
        if (a.length !== 5 || a[0] !== 10 || a[1] !== 99 || a[2] !== 12 || 3 in a) throw 'prefix';
        const proto = Object.create(Array.prototype);
        let receiver, value;
        Object.defineProperty(proto, "0", {set(v) { receiver = this; value = v; }});
        Object.defineProperty(proto, "1", {value: 8});
        const inherited = new Array(4);
        Object.setPrototypeOf(inherited, proto);
        put(inherited, 0, 21);
        if (receiver !== inherited || value !== 21 || Object.hasOwn(inherited, 0)) throw 'inherited setter';
        function rejects(a, i) {
            try { put(a, i, 1); } catch (e) { if (e instanceof TypeError) return; throw e; }
            throw 'write unexpectedly succeeded';
        }
        rejects(inherited, 1);
        const sealed = Object.seal(new Array(3));
        rejects(sealed, 0);
        const closed = new Array(3);
        put(closed, 0, 2);
        Object.preventExtensions(closed);
        rejects(closed, 1);
        put(closed, 0, 4);
        if (closed[0] !== 4 || closed.length !== 3) throw 'existing element';
        const sparse = new Array(9);
        Object.defineProperty(sparse, 4, {value: 41});
        for (let i = 0; i < 4; ++i) put(sparse, i, i);
        rejects(sparse, 4);
        if (sparse[4] !== 41 || sparse.length !== 9 || 5 in sparse) throw 'sparse descriptor';
        """)
    #expect(result.kind == "return")
}

@Test func batchedPrefixFillsPreserveChainedStoreOrderAndHoles() throws {
    let result = try evaluate("""
        function fill(a, b, n) {
            "use strict";
            for (var i = 0; i < n; i++) a[i] = b[i] = -0;
        }
        const a = new Array(602), b = new Array(700);
        fill(a, b, 600);
        if (a.length !== 602 || b.length !== 700 || 600 in a || 600 in b) throw "length";
        for (let i = 0; i < 600; i++) if (!Object.is(a[i], -0) || !Object.is(b[i], -0)) throw "fill";
        const same = new Array(20);
        fill(same, same, 12);
        if (12 in same || !Object.is(same[11], -0)) throw "aliased destinations";
        const first = new Array(602), second = new Array(602);
        const proto = Object.create(Array.prototype);
        Object.defineProperty(proto, 270, {set(v) {
            if (this !== second || !Object.is(v, -0) || 270 in first || !Object.is(first[269], -0)) throw "order";
            Object.defineProperty(first, 270, {value: 12});
        }});
        Object.setPrototypeOf(second, proto);
        let caught = false;
        try { fill(first, second, 600); } catch (e) { if (!(e instanceof TypeError)) throw e; caught = true; }
        if (!caught || first[270] !== 12 || 271 in first || Object.hasOwn(second, 270)) throw "partial writes";
        const sealed = Object.preventExtensions(new Array(300)), right = new Array(300);
        caught = false;
        try { fill(sealed, right, 300); } catch (e) { if (!(e instanceof TypeError)) throw e; caught = true; }
        if (!caught || 0 in sealed || !Object.is(right[0], -0) || 1 in right) throw "extensibility";
        """)
    #expect(result.kind == "return")
}

@Test func numericClosuresPublishTheFinalCapturedValueAndPreserveCoercion() throws {
    let source = "function advance() { n = (n * 3 + 2) | 0; n = n ^ 13; return (n >>> 1) / 4; }"
    var parser = try Parser(Units(source.utf16))
    let fn = try #require(parser.parse().declarations.first)
    #expect(fn.body.capturedNumberFunction?.key == Units("n".utf16))
    let result = try evaluate("""
        function make(n) {
            const alias = arguments;
            return {step: function() { n = (n * 3 + 2) | 0; n = n ^ 13; return (n >>> 1) / 4; },
                    read: () => n, set(v) { alias[0] = v; }};
        }
        function oracle(n) { return ((n * 3 + 2) | 0) ^ 13; }
        const a = make(2), b = make(-3);
        for (let i = 0, x = 2, y = -3; i < 200; ++i) {
            x = oracle(x); y = oracle(y);
            if (a.step() !== (x >>> 1) / 4 || a.read() !== x ||
                b.step() !== (y >>> 1) / 4 || b.read() !== y) throw "owner";
        }
        let calls = 0;
        a.set({valueOf() { ++calls; return 19; }});
        a.step();
        if (calls !== 1 || a.read() !== oracle(19)) throw "coercion";
        const bad = {valueOf() { throw 11; }};
        a.set(bad);
        try { a.step(); throw "missing exception"; } catch (e) { if (e !== 11) throw e; }
        if (a.read() !== bad) throw "partial state";
        const n = 9;
        function locked() { n = n + 4; return n; }
        try { locked(); throw "assignment"; } catch (e) { if (!(e instanceof TypeError)) throw e; }
        """)
    #expect(result.kind == "return")
}

@Test func switchTablesRespectCaseEvaluationAndFallthrough() throws {
    let result = try JavaScriptRealm().evaluate("""
        const A = Symbol(), B = Symbol(), C = Symbol(), D = A;
        function dispatch(k) {
            let n = 0;
            switch (k) {
            case A: n += 1;
            default: n += 2; break;
            case B: return 4;
            case C: return 5;
            case D: return 6;
            }
            return n;
        }
        if (dispatch(A) !== 3 || dispatch(B) !== 4 || dispatch(C) !== 5 || dispatch(3) !== 2) throw "case order";
        function factory(label) {
            const a = label, b = 2, c = 3, d = 4;
            return x => { switch (x) { case a: return 1; case b: return 2; case c: return 3; case d: return 4; } };
        }
        const f = factory(8), g = factory(9);
        if (f(8) !== 1 || g(8) !== undefined || f(8) !== 1) throw "scope";
        let effect = 0;
        function dynamic(k) { switch(k) {
            case 0: return 0; case ++effect: return 1; case 2: return 2; case 3: return 3;
        } }
        if (dynamic(0) !== 0 || dynamic(1) !== 1 || effect !== 1) throw "evaluation";
        """)
    #expect(result.kind == "return")
}


@Test func switchDispatchReadsAReinitializedInteractiveConstant() throws {
    let realm = JavaScriptRealm()
    let first = try realm.evaluate("""
        const A=1, B=2, C=3, D=4;
        function pick(k) {
            switch(k) { case A:return 11; case B:return 22; case C:return 33; case D:return 44; }
            return 0;
        }
        if (pick(1)!==11) throw "initial";
        """)
    #expect(first.kind == "return")
    var output: [String] = []
    _ = try realm.runInteractiveScript("const A = pick(1) + 9;",origin:"repl",allowContinuation:false) {
        output.append($0)
    }
    #expect(!output.contains { $0.hasPrefix("Exception:") })
    let later = try realm.evaluate("if (pick(20)!==11 || pick(1)!==0 || pick(2)!==22) throw 'stale';")
    #expect(later.kind == "return")
}

@Test func decodingLexerRangesPreservesExactUTF16() throws {
    let pattern: Units = [65, 0xd83d, 0xde00, 0xd800, 66, 0xdc00]
    let prefix = Units(repeating: 120, count: 2050)
    let repeated = pattern.repeated(to: 6011)
    let source = prefix + pattern + repeated
    let joined = source.sliced(2048..<source.count)
    for units in [pattern, repeated, joined] {
        for start in [0, 1, 2, 4, 5, 7, units.count - 4, units.count] where start <= units.count {
            for width in [0, 1, 2, 5, 17] {
                let bounds = start..<min(start + width, units.count)
                let expected = String(decoding: Array(units[bounds]), as: UTF16.self)
                #expect(Array(units.decodedString(in: bounds).utf8) == Array(expected.utf8))
            }
        }
    }
    var lexer = Lexer(Units("var alpha".utf16) + Units(repeating: 120, count: 4096) + Units("π123=0".utf16))
    #expect(try lexer.next().token == .word("var"))
    #expect(try lexer.next().token == .word("alpha" + String(repeating: "x", count: 4096) + "π123"))
}

@Test func indexedByteAppendBatchesOnlyProvenIterations() throws {
    let source = """
        function copy(buf,start,end,dst) {
            var i=start, value, n;
            while(i<end) {
                value=buf[i]; n=value>127 ? 2 : 1;
                if(i+n<=end) {
                    switch(n) {case 1: break; case 3: value=301; break; case 4: value=302; break; case 5: value=303; break; default: value=300}
                }
                dst.push(value); i+=n;
            }
            return [i,value,n];
        }
        """
    var parser = try Parser(Units(source.utf16))
    let fn = try #require(parser.parse().declarations.first)
    #expect(fn.body.code.contains { if case .codeUnitAppendLoop = $0 { true } else { false } })
    let result = try JavaScriptRealm().evaluate(source + """
        const src=new Uint8Array([92,65,66,201,18,67,68]);
        const out=[];
        if(copy(src.subarray(1),0,6,out).join()!=="6,68,1" || out.join()!=="65,66,300,67,68") throw "bytes";
        const calls=[],custom={push(v){calls.push(v)}};
        if(copy(new Uint8ClampedArray([19,255]),0,2,custom).join()!=="3,255,2" || calls.join()!=="19,255") throw "custom push";
        let reads=0; const a={get 0(){reads++;return 1},get 1(){reads++;return 2}};
        if(copy(a,0,2,[])[0]!==2 || reads!==2)throw "getters";
        const short=[]; copy(src.subarray(2,3),0,2,short);
        if(short.length!==2 || short[0]!==66 || short[1]!==undefined)throw "bounds";
        const z=[]; const proto=Object.create(Array.prototype);
        let set=0; Object.defineProperty(proto,0,{set(v){set+=v}});
        Object.setPrototypeOf(z,proto);copy(src,1,3,z);
        if(set!==65||Object.hasOwn(z,0)||z[1]!==66)throw "inherited setter";
        """)
    #expect(result.kind == "return")
}

@Test func switchDispatchKeepsInstructionAndTerminationPolls() throws {
    let labels = (0..<128).map { "case \($0): return \($0);" }.joined()
    let script = """
        var finished = 0;
        function lookup(key) { switch (key) { \(labels) } }
        for (var i = 0; i < 6000; ++i) {
            if (lookup(127) !== 127) throw "case";
            ++finished;
        }
        """
    func progress(_ poll: (() -> Bool)?) throws -> (Int, String?) {
        let realm = JavaScriptRealm()
        realm.browserTerminationRequested = poll
        let result = try realm.evaluate(script)
        #expect(result.kind == "limit")
        realm.browserTerminationRequested = nil
        var count = -1
        _ = try realm.runScriptWithCompletion("finished") { value in
            if case .number(let n) = value { count = Int(n) }
        }
        return (count, result.detail)
    }
    let idle = try progress(nil)
    let polling = try progress { false }
    #expect(idle.1 == "instruction budget")
    #expect(idle.0 > 0 && idle.0 < 6000)
    #expect(polling.0 == idle.0 && polling.1 == idle.1)
    var polls = 0
    let stopped = try progress { polls += 1; return polls == 3 }
    #expect(stopped.1 == "worker terminated")
    #expect(stopped.0 > 0 && stopped.0 < idle.0)
}

@Test func guardedEarlyReturnsPreserveAccessorOrderAndFallbackWrites() throws {
    let fn = """
        function lookup(x,y,memo){
            if(!memo){memo=[[5]];}
            if(!memo[x.length]||!memo[x.length][y.index]){memo[x.length][y.index]=7;}
            return memo[x.length][y.index];
        }
        """
    var parser = try Parser(Units(fn.utf16))
    #expect(try parser.parse().declarations[0].body.guardedReturn != nil)
    let js = """
        const a=[[11],[17]];
        if(lookup("a",{index:0},a)!==17 || lookup("",{index:1},a)!==7 || a[0][1]!==7 ||
           lookup("",{index:0})!==5)throw "return";
        let g=0,reads=0;const r={get index(){g++;return 0}};
        Object.defineProperty(a[1],0,{get(){reads++;return 21}});
        if(lookup("x",r,a)!==21||g!==2||reads!==2)throw "getters";
        """
    #expect(try JavaScriptRealm().evaluate(fn+js).kind == "return")
}

@Test func namedRestParametersHaveFreshArraysAndUnmappedValues() throws {
    let result = try JavaScriptRealm().evaluate("""
        function f(a, ...rest) { var rest; return [a, rest]; }
        let first = f(2, 3, 4), second = f(5), empty = f();
        first[1][0] = 7;
        if (first.join() !== "2,7,4" || second[1].length || empty[0] !== undefined || empty[1] === second[1]) throw "rest";
        function args(a,...xs) { a = 8; return [eval('arguments[0]'),xs.length]; }
        if (args(2,4).join() !== "2,1") throw "unmapped";
        """)
    #expect(result.kind == "return")
}

@Test func numericLoopsKeepObservableTypedLengthReads() throws {
    let result = try evaluate("""
        function copy(src, dst, offset, length) {
            for (var i=0; i<length; ++i) {
                if (i+offset >= dst.length || i>=src.length) break;
                dst[i+offset] = src[i];
            }
            return i;
        }
        const src=Array.from({length:128}, (_,i)=>i+1);
        const a = new Uint8Array(100);
        if (copy(src,a,3,500)!==97 || a[99]!==97 || a[0]!==0) throw "builtin";
        let reads=0;
        Object.defineProperty(a,"length",{configurable:true,get(){
            ++reads; return reads===9 ? 4 : 100;
        }});
        if (copy(src,a,3,500)!==8 || reads!==9) throw "own getter";
        delete a.length;
        const parent=Object.create(Object.getPrototypeOf(a));
        Object.defineProperty(parent,"length",{configurable:true,value:6});
        Object.setPrototypeOf(a,parent);
        if(copy(src,a,3,500)!==3) throw "inherited shadow";
        delete parent.length;
        let traps=0;
        Object.setPrototypeOf(a,new Proxy(parent,{get(o,k,r){
            if(k==="length") ++traps;
            return Reflect.get(o,k,r);
        }}));
        if(copy(src,a,0,19)!==19 || traps!==19) throw "prototype proxy";
        """)
    #expect(result.kind == "return")
}

@Test func forwardingRestMaterializesOneArrayForObservableIteration() throws {
    let source = """
        "use strict";
        function twice(fn, ...items) { fn(1,...items); return fn(2,...items) }
        function captures(fn,...items) { const read=()=>items; fn(read()); return fn(...items) }
        function usesEval(fn,...items) { eval("items[0]=17"); return fn(...items) }
        """
    var parser = try Parser(Units(source.utf16))
    let program = try parser.parse()
    #expect(program.declarations.first { $0.name == "twice" }?.body.forwardsRest == true)
    #expect(program.declarations.first { $0.name == "captures" }?.body.forwardsRest == false)
    #expect(program.declarations.first { $0.name == "usesEval" }?.body.forwardsRest == false)
    JavaScriptRealm.runOnCommandLine { realm in
        let result=try? realm.evaluate(source + """
            let seen="";
            function sum(a,b,c){seen+=a;return a+b+c}
            if(twice(sum,3,4)!==9 || seen!=="12")throw "ordinary";
            const iter=Array.prototype[Symbol.iterator], nextProto=Object.getPrototypeOf([][Symbol.iterator]());
            let receiver,reads=0;
            Array.prototype[Symbol.iterator]=function() {
                ++reads; receiver=this; this[0]=8;
                Array.prototype[Symbol.iterator]=iter;
                return iter.call(this);
            };
            let turn=0;
            if(twice(function(k,x){if(turn++===0){receiver[0]=11;return x}return x},5)!==11 || reads!==1)throw "escaped rest";
            const next=nextProto.next;
            nextProto.next=function(){++reads;return next.call(this)};
            if(twice(sum,3,4)!==9 || reads!==7)throw "iterator next";
            nextProto.next=next;
            if(usesEval(x=>x,0)!==17)throw "eval";
            let saved;
            if(captures(v=>{if(Array.isArray(v)){saved=v;v[0]=13}return v},1)!==13 || saved[0]!==13)throw "capture";
            """)
        #expect(result?.kind == "return")
    }
}

@Test func numericStringSliceUsesPreparedReceiverAndUTF16Bounds() throws {
    let result = try evaluate("""
        const s=String.fromCharCode(97,0xd801,0xdc03,98,0xdc00);
        if(s.slice(-4,-2)!==String.fromCharCode(0xd801,0xdc03) || s.slice(1.9,2.9).charCodeAt(0)!==0xd801)throw "utf16";
        if(s.slice(-Infinity,Infinity)!==s || s.slice(Infinity)!=="" || s.slice(NaN,-0)!=="")throw "limits";
        if(s.slice(-0.9,1)!=="a" || s.slice(2,undefined)!==s.substring(2) || s.slice(-1).charCodeAt(0)!==0xdc00)throw "indices";
        const saved=String.prototype.slice;
        const start={valueOf(){String.prototype.slice=()=>99; return 3}};
        if(s.slice(start,4)!=="b" || s.slice(0,1)!==99)throw "prepared";
        String.prototype.slice=saved;
        const events=[];
        const base={toString(){events.push("base");return s}};
        const lo={valueOf(){events.push("start");return 1}};
        const hi={valueOf(){events.push("end");throw 17}};
        try { saved.call(base,lo,hi);throw "missing"; } catch(e){if(e!==17)throw e}
        if(events.join()!=="base,start,end")throw "order";
        """)
    #expect(result.kind == "return")
}

@Test func specializedInternalSlotsPreserveValueAndObjectIdentity() throws {
    let field = PropertyKey.string([120])
    var original = HeapObject(slots:.init(virtualGetter:(field,.number(1)), childNodeList:.object(4)))
    var copy = original
    original.virtualGetter?.getter = .number(9)
    copy.childNodeList = nil
    #expect(copy.virtualGetter?.getter.same(.number(1)) == true)
    #expect(original.virtualGetter?.getter.same(.number(9)) == true)
    #expect(original.childNodeList?.same(.object(4)) == true)
    #expect(copy.childNodeList == nil)
    var ordinary = HeapObject()
    ordinary.rawJSON = nil
    #expect(ordinary.specializedStorage == nil)
    ordinary.rawJSON = [55]
    #expect(ordinary.rawJSON == [55])
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments:[], dollarVM:true, output:{_ in})
    let result = try realm.evaluate("""
        const target={}, weak=new WeakRef(target), bound=(function(x){return this.v+x}).bind({v:6},9);
        const tag=new Intl.Locale("sr-Latn-RS"), iter=new Map([[1,2],[3,4]]).entries();
        const mem=new WebAssembly.Memory({initial:1});
        new Uint8Array(mem.buffer)[9]=23;
        if(iter.next().value.join()!=="1,2")throw "start";
        gc();
        if(weak.deref()!==target || bound()!==15 || tag.region!=="RS") throw "internal slots";
        if(iter.next().value.join()!=="3,4" || new Uint8Array(mem.buffer)[9]!==23) throw "live slots";
        """)
    #expect(result.kind == "return")
}

@Test func packedSlicePreservesSpeciesOrderDescriptorsAndHoles() throws {
    let result = try evaluate("""
        const token = {};
        const a = [4, undefined, token, -0];
        const b = a.slice(1);
        if (!Object.hasOwn(b,0) || b[1]!==token || !Object.is(b[2],-0)) throw "values";
        a[2]=7;
        if (b[1]!==token) throw "sharing";
        const seen=[];
        class K extends Array {
            static get [Symbol.species]() {
                seen.push("species");
                return function(n) {
                    seen.push(n);
                    Object.defineProperty(k,1,{get(){seen.push("read");return 23}});
                    return new Array(n);
                };
            }
        }
        const k = new K(17,19,21);
        const result=k.slice({valueOf(){seen.push("start");return 1}},3);
        if(result.join()!=="23,21" || seen.join()!=="start,species,2,read") throw "order";
        const sparse=[,9,,]; const proto=Object.create(Array.prototype);
        Object.defineProperty(proto,2,{get(){return 12}}); Object.setPrototypeOf(sparse,proto);
        const sliced=sparse.slice();
        if(0 in sliced || sliced[1]!==9 || sliced[2]!==12) throw "holes";
        const dest=[];
        class Custom extends Array {
            static get [Symbol.species](){return function(){return dest}}
        }
        Object.defineProperty(dest,"1",{value:88, configurable:false});
        try {new Custom(4,5,6).slice(); throw "no throw"} catch(e){if(!(e instanceof TypeError)) throw e}
        if(dest[0]!==4 || dest[1]!==88 || (2 in dest)) throw "partial";
        """)
    #expect(result.kind == "return")
}

@Test func forwardedCallsKeepReceiversLookupOrderAndTailPositions() throws {
    var parser = try Parser(Units("""
        "use strict"; function method(o,a,b) {return o.run(a,b)}
        function target(fn,a,b) {return fn(a,b)}
        function observer(o,fn){ const x=o.x;return fn(x) }
        """.utf16))
    let functions = try parser.parse().declarations
    for function in functions {
        if case .forwardingCall = function.body.code.first {
            #expect(function.name != "observer")
        } else { #expect(function.name == "observer") }
    }
    JavaScriptRealm.runOnCommandLine { realm in
        let result = try? realm.evaluate("""
            "use strict";
            function relay(o,a){return o.method(a.x)}
            let reads=[];
            const x={get x(){reads.push("x"); return 3}};
            const proto={get method(){reads.push("method");return function(a){return a+this.k}}};
            const o=Object.create(proto);o.k=8;
            if(relay(o,x)!==11 || reads.join()!=="method,x")throw "order";
            Object.defineProperty(o,"method",{value:function(a){return a+this.k}});
            if(relay(o,{x:7})!==15)throw "receiver";
            function forward(fn,x){return fn(x)}
            function arms(n){return n>0?forward(arms,n-1):73}
            if(arms(2500)!==73)throw "tail";
            let fn=x=>x+1;function capture(x){return fn(x)}
            if(capture(2)!==3)throw "capture";fn=x=>x+5;if(capture(2)!==7)throw "write";
            let thrown=false;
            try{relay(null,x)}catch(e){thrown=e instanceof TypeError}
            if(!thrown || reads.join()!=="method,x")throw "failure";
            """)
        #expect(result?.kind == "return")
    }
}

@Test func denseArgumentSnapshotsObserveLengthHolesAndEntryMutation() throws {
    let result = try evaluate("""
        const token={}, src=[token,undefined,-0,NaN];
        function inspect(){src[0]=0;src.length=0;
            if(arguments.length!==4 || arguments[0]!==token || arguments[1]!==undefined ||
               !Object.is(arguments[2],-0) || !Number.isNaN(arguments[3]))throw "snapshot";
        }
        Reflect.apply(inspect,null,src);
        const events=[];
        let sparse=[,1,];
        const proto=Object.create(Array.prototype);
        Object.defineProperty(proto,0,{get(){events.push(0);sparse[1]=7;return 3}});
        Object.setPrototypeOf(sparse,proto);
        function pair(x,y){return x+":"+y}
        if(pair.apply(null,sparse)!=="3:7" || events.join()!=="0")throw "inherited";
        const array=[1,2,3];Object.defineProperty(array,1,{get(){events.push(1);array[2]=9;return 6}});
        function list(...a){return a.join()}
        if(Reflect.apply(list,null,array)!=="1,6,9" || events.join()!=="0,1")throw "getter";
        const proxy=new Proxy({0:8,1:3,length:2},{get(t,k){events.push(k);return t[k]}});
        if(pair.apply(null,proxy)!=="8:3" || events.slice(-3).join()!=="length,0,1")throw "proxy";
        const codes=Array.from({length:4096},(_,i)=>i+0xd7ff);
        const text=String.fromCharCode.apply(null,codes);
        if(text.length!==4096 || text.charCodeAt(4095)!==codes[4095])throw "packed";
        """)
    #expect(result.kind == "return")
}

@Test func cachedRestIteratorsObserveReplacementsAfterWarmup() throws {
    let result = try evaluate("""
        "use strict";
        function relay(fn,...values){return fn(...values)}
        function sub(x,y){return x-y}
        function warm(){for(let i=0;i<12;i++)if(relay(sub,5,3)!==2)throw "values"}
        warm();
        const iterator=Array.prototype[Symbol.iterator], proto=Object.getPrototypeOf(iterator.call([]));
        const next=Object.getOwnPropertyDescriptor(proto,"next");
        let reads=0;
        Object.defineProperty(proto,"next",{configurable:true,get(){
            ++reads;
            return function(){return {done:true}};
        }});
        if(!Number.isNaN(relay(sub,5,3)) || reads!==1)throw "replaced next";
        Object.defineProperty(proto,"next",next);
        warm();
        Object.defineProperty(Array.prototype,Symbol.iterator,{configurable:true,get(){++reads;throw 42}});
        try {relay(sub,5,3);throw "missing throw"}catch(e){if(e!==42)throw e}
        Object.defineProperty(Array.prototype,Symbol.iterator,{configurable:true,writable:true,value:iterator});
        warm();
        if(reads!==2)throw "revalidation";
        """)
    #expect(result.kind == "return")
}

@Test func arrowCapturesCreateArgumentsOnlyForLexicalUses() throws {
    var parser = try Parser(Units("""
        function mapped(x){return [x].map(v=>v+x)}
        function deep(x){return ()=>()=>arguments[0]}
        function dynamic(x){return ()=>eval("arguments[0]")}
        function defaults(x){return (v=arguments[0])=>v}
        """.utf16))
    let declarations = try parser.parse().declarations
    for f in declarations {
        #expect(f.body.needsArgumentsObject == (f.name != "mapped"))
    }
    let result = try evaluate("""
        function mapped(x){let f=()=>x; x++;return f}
        if(mapped(4)()!==5)throw "escaping activation";
        function sloppy(x){const read=()=>()=>arguments[0];x++;return read}
        if(sloppy(9)()()!==10)throw "mapped";
        function strict(x){"use strict";let read=()=>arguments[0];x++;return read}
        if(strict(9)()!==9)throw "unmapped";
        function dynamic(x){return ()=>eval("arguments[0]")}
        if(dynamic(12)()!==12)throw "eval";
        function defaults(x){return (v=arguments[0])=>v}
        if(defaults(16)()!==16)throw "initializer";
        function replace(x){(()=>{[arguments]=[[37]]})();return eval("arguments[0]")}
        if(replace(1)!==37)throw "destructuring";
        function writeOnly(){return a=>{[arguments]=[a]}}
        delete globalThis.arguments;
        writeOnly()("owned");
        if(Object.hasOwn(globalThis,"arguments"))throw "lexical assignment";
        function legacy(x){const read=()=>legacy.arguments[0];x++;return read()}
        if(legacy(21)!==21)throw "legacy snapshot";
        """)
    #expect(result.kind == "return")
}

@Test func countedShiftXorsPreserveWordConversionsAndOverlappingBits() throws {
    func plan(_ shifts: [(NumericOperation, Double, Int)]) -> CountedTrace? {
        var ops: [PrimitiveLoop.Operation] = [.branch(1)]
        var constants: [(Int,Double)] = []
        var result = 0
        for (i,term) in shifts.enumerated() {
            let shift = 3+i, value = 12+i, combined = 20+i
            constants.append((shift,term.1))
            ops.append(.binary(value,term.0,term.2,shift))
            if i == 0 { result = value } else {
                ops.append(.binary(combined,.bitXor,result,value))
                result = combined
            }
        }
        ops += [.completeNumber(result),.increment(2,1),.charge(20),.branch(0)]
        return CountedTrace(ops:ops,body:1,constants:constants,registers:32,writes:[2],counter:2,limit:1)
    }
    let terms: [(NumericOperation,Double,Int)] = [
        (.unsignedRight,38.5,0),(.unsignedRight,11,0),(.unsignedRight,-7,0),
        (.left,26,0),(.left,21,0),(.left,7,0)
    ]
    func usesMix(_ terms: [(NumericOperation,Double,Int)]) throws -> Bool {
        try #require(plan(terms)).ops.contains { if case .rotationMix = $0 { true } else { false } }
    }
    #expect(try usesMix(terms))
    #expect(try usesMix(Array(terms.dropLast())))
    // Order the other-source term first so a five-shift subtree cannot match.
    #expect(try !usesMix([(.unsignedRight,6,1)] + Array(terms.dropFirst())))
    #expect(try !usesMix([(.right,6,0)] + Array(terms.dropFirst())))
    #expect(try !usesMix([(.unsignedRight,0,0),(.unsignedRight,11,0),(.unsignedRight,25,0),(.left,32,0),(.left,21,0)]))
    let result = try evaluate("""
        function run(out,x) {
            for(var i=0;i<8;++i) {
                out[i]=(x>>>38.5^x>>>11^x>>>-7^x<<26^x<<21^x<<7);
                x=(x>>>7^x>>>18^x>>>3^x<<25^x<<14)+i;
            }
        }
        function rotate(w,i) { return (w>>>i)|(w<<(32-i)); }
        for (const x of [NaN,Infinity,-0,-1,2147483648,-4294967391.75]) {
            const out=Array(8); run(out,x);
            let v=x;
            for(let i=0;i<8;++i) {
                if(out[i] !== (rotate(v,6)^rotate(v,11)^rotate(v,25))) throw i;
                v=(rotate(v,7)^rotate(v,18)^(v>>>3))+i;
            }
        }
        """)
    #expect(result.kind == "return")
}

@Test func tailForwardedActivationsPreserveExceptionsCaptureAndCaller() {
    JavaScriptRealm.runOnCommandLine { realm in
        let result=try? realm.evaluate("""
            "use strict";
            const log=[];
            function relay(o,a,b) {return o.f(a,b)}
            function prepared(a,b) {log.push(this.k,...arguments);if(a===-1)throw b;return this.k+a+b}
            const o={k:6,f:prepared};
            if(relay(o,1,2)!==9 || relay(o,7,9)!==22 || log.join()!=="6,1,2,6,7,9")throw "call";
            function target(a,b){log.push(this.k,a,b);if(a===-1)throw b;return this.k+a+b}
            o.f=target;if(relay(o,2,3)!==11 || relay(o,3,4)!==13)throw "activation";
            try{relay(o,-1,17);throw "missing"}catch(e){if(e!==17)throw e}
            const err={};Object.defineProperty(o,"f",{get(){throw err}});
            try{relay(o,1,2);throw "missing getter"}catch(e){if(e!==err)throw e}
            function bounce(f,n){return f(f,n)}
            function again(f,n){if(n===0)return 21;return bounce(f,n-1)}
            if(bounce(again,3000)!==21)throw "recursive tail";
            let get;class Base{}class Derived extends Base{
                constructor(){get=()=>relay(this,1,2);try{get();throw 13}catch(e){if(!(e instanceof ReferenceError))throw e}
                super();this.k=3;this.f=target}
            }new Derived();if(get()!==6)throw "captured this";
            """)
        #expect(result?.kind == "return")
    }
}

@Test func binaryViewDescriptionsShareBytesAndFollowBackingStoreChanges() throws {
    let realm = JavaScriptRealm()
    realm.installTestShell(arguments:[],output:{ _ in })
    let result = try realm.evaluate("""
        const buffer=new ArrayBuffer(32,{maxByteLength:96});
        const track=new Uint8Array(buffer,8), fixed=new Uint8Array(buffer,8,12);
        const data=new DataView(buffer,8,12), alias=track.subarray(0,12);
        fixed[0]=42;gc();
        if(data.getUint8(0)!==42||track[0]!==42||alias[0]!==42)throw "alias";
        buffer.resize(10);
        if(track.length!==2||fixed.length!==0||alias.length!==0)throw "shorten";
        try{data.getUint8(0);throw "invalid"}catch(e){if(!(e instanceof TypeError))throw e}
        buffer.resize(48);
        if(track.length!==40||fixed.length!==12||alias.length!==12||data.byteLength!==12)throw "extend";
        if(data.getUint8(0)!==42||fixed[2]!==0)throw "contents";
        const keep=(()=>{const arr=new Uint16Array(3);arr[2]=1025;return arr.subarray(1)})();
        gc();if(keep[1]!==1025||keep.buffer.byteLength!==6)throw "buffer root";
        const moved=buffer.transfer();
        if(track.byteLength!==0||fixed.length!==0||alias.length!==0||new Uint8Array(moved)[8]!==42)throw "detach";
        """)
    #expect(result.kind == "return")
}

@Test func argumentCountReadsKeepShadowingCaptureAndLegacySemantics() throws {
    var parser = try Parser(Units("""
        function count(o,key,value){var flags=o.flags||(o.flags=Object.create(null));if(arguments.length===3){flags[key]=value}else{return flags[key]}}
        function alias(x){let a=arguments;return [arguments.length,a]}
        function nested(x){return ()=>arguments.length}
        function dynamic(x){eval("arguments.length=9");return arguments.length}
        function shadow(arguments){return arguments.length}
        function block(){if(true){let arguments=[2];return arguments.length}}
        """.utf16))
    let decls = try parser.parse().declarations
    for f in decls {
        let compiled = f.body.code.contains { if case .argumentCount = $0 { true } else { false } }
        #expect(compiled == (f.name == "count"))
    }
    let result=try evaluate("""
        function count(x){return arguments.length}
        if(count()!==0 || count(1,2,3)!==3 || new count() instanceof count !== true)throw "count";
        function original(x){x=19;original.arguments.length=2;return arguments.length}
        if(original(8)!==1)throw "legacy snapshot";
        function read(x){arguments.length=7;x=13;return [arguments.length,arguments[0]]}
        if(read(2).join()!=="7,13")throw "mapped";
        function lexical(x){return (...a)=>arguments.length}
        if(lexical(1,2,3)()!==3 || lexical()(9,8)!==0)throw "arrow";
        function dynamic(){eval('arguments.length=9');return arguments.length}
        function scope(){with({arguments:"hello"})return arguments.length}
        if(dynamic()!==9 || scope(1,2)!==5)throw "dynamic";
        function shadow(){ {let arguments="string";return arguments.length} }
        function caught(){try{throw {length:13}}catch(arguments){return arguments.length}}
        if(shadow()!==6 || caught()!==13)throw "shadow";
        function join(c,o){return (c ? o : arguments).length}
        if(join(true,{length:12})!==12 || join(false)!==1)throw "branch";
        """)
    #expect(result.kind == "return")
}

@Test func guardedGetterReturnsTrackDescriptorChangesAndCoercionOrder() throws {
    let function = "function run(item,slow){if(!item.accepted)return;return slow(item)}"
    var parser = try Parser(Units(function.utf16))
    let body = try parser.parse().declarations[0].body
    #expect(body.guardedReturn?.fieldCondition?.requiredTruth == false)
    let result = try evaluate(function + """

        let Tags={x:Symbol()}, count=0, log=[];
        class Sample {get accepted(){return this.value == Tags.x}}
        const item=new Sample(), yes=()=>++count;
        item.value=Symbol();for(let i=0;i<100;i++)if(run(item,yes)!==undefined)throw 1;
        Tags={x:item.value};if(run(item,yes)!==1)throw 2;
        const child=Object.create(item);child.value=Symbol();
        if(run(child,yes)!==undefined)throw 3;
        Object.defineProperty(item,"value",{configurable:true,get(){log.push("left");return {valueOf(){log.push("coerce");return 8}}}});
        Object.defineProperty(Tags,"x",{get(){log.push("right");return 8}});
        if(run(item,yes)!==2 || log.join()!=="left,right,coerce")throw 4;
        const token={},p=new Proxy(item,{get(t,k,r){if(k==="accepted")throw token;return Reflect.get(t,k,r)}});
        try{run(p,yes);throw 5}catch(e){if(e!==token)throw e}
        Object.defineProperty(child,"accepted",{get(){return count++===2}});
        if(run(child,yes)!==4 || run(child,yes)!==undefined || count!==5)throw 6;
        """)
    #expect(result.kind == "return")
}

@Test func shiftingDenseArraysPreservesDescriptorsHolesAndProxyOrder() throws {
    let result = try JavaScriptRealm().evaluate("""
        const big=Array.from({length:90},(_,i)=>i);
        if(big.shift()!==0 || big.length!==89 || big[0]!==1 || big[88]!==89)throw 'numbers';
        const x={},mixed=[x,undefined,-0];
        if(mixed.shift()!==x || mixed.shift()!==undefined || !Object.is(mixed.shift(),-0))throw 'values';
        const proto={1:21};const a=[10,,30];Object.setPrototypeOf(a,proto);
        if(Array.prototype.shift.call(a)!==10 || a[0]!==21 || a[1]!==30 || a.length!==2)throw 'inherited index';
        const log=[],b=[1,2,3];
        Object.defineProperty(b,1,{get(){log.push('get');return 7},set(v){log.push(v)},configurable:true});
        if(b.shift()!==1||b[0]!==7||log.join()!=='get,3')throw 'accessors';
        const c=[1,2,3];Object.defineProperty(c,2,{configurable:false});
        let threw=false;try{c.shift()}catch(e){threw=e instanceof TypeError}
        if(!threw || c.join()!=='2,3,3')throw 'partial failure';
        const d=[1,2];Object.defineProperty(d,'length',{writable:false});
        threw=false;try{d.shift()}catch(e){threw=e instanceof TypeError}
        if(!threw || d[0]!==2 || 1 in d || d.length!==2)throw 'readonly length';
        const steps=[],proxy=new Proxy([5,6],{get(t,k){steps.push('g'+k);return t[k]},
            has(t,k){steps.push('h'+k);return k in t},set(t,k,v){steps.push('s'+k);t[k]=v;return true},
            deleteProperty(t,k){steps.push('d'+k);return delete t[k]}});
        if(Array.prototype.shift.call(proxy)!==5 || steps.join()!=='glength,g0,h1,g1,s0,d1,slength')throw steps.join();
        """)
    #expect(result.kind == "return")
}

@Test func receiverFieldGettersPreserveTrapsAccessorsAndCallOrder() throws {
    var parser = try Parser(Units("function getter() { return this.field; }".utf16))
    let function = try #require(parser.parse().declarations.first)
    #expect(function.body.returnedReceiverField == Units("field".utf16))
    let result = try evaluate("""
        class Box { get data() { return this.field; } }
        const box = new Box();
        for (let i = 0; i < 20; ++i) { box.field = i; if (box.data !== i) throw "stale"; }
        if (Reflect.get(Box.prototype, "data", {field: 21}) !== 21) throw "receiver";
        let calls = 0;
        Object.defineProperty(box, "field", {configurable: true, get() { return ++calls; }});
        if (box.data !== 1 || box.data !== 2) throw "inner getter";
        const proxy = new Proxy(box, {get(o,k,r) {
            if (k === "field") return ++calls;
            return Reflect.get(o,k,r);
        }});
        if (proxy.data !== 3) throw "trap";
        delete box.field;
        Box.prototype.field = 4;
        if (box.data !== 4) throw "prototype";
        const get = Object.getOwnPropertyDescriptor(Box.prototype, "data").get;
        let threw = false;
        try { get.call(null); } catch (e) { threw = e instanceof TypeError; }
        if (!threw) throw "null receiver";
        Object.defineProperty(box, "data", {get() { ++calls; return this.field; }});
        if (box.data !== 4 || calls !== 4) throw "side effect";
        """)
    #expect(result.kind == "return")
}

@Test func callbacksThatSkipAConditionalBodyPreserveObservableReadsAndCalls() throws {
    let wrapper = "function visit(index, callback, ...args){ const r=callback(this.items[index],...args); if(r)this.items[index]=r }"
    var parser = try Parser(Units(("\"use strict\";"+wrapper).utf16))
    #expect(try parser.parse().declarations.first?.body.callbackPredicate != nil)
    let result = try evaluate("""
        "use strict";
        let tag={accepted:Symbol()}, count=0, log=[];
        class Item {get accepted(){return this.kind===tag.accepted}}
        function check(o,v){if(!o.accepted)return;count++;return v}
        \(wrapper)
        function consume(a,b,callback){if(callback(a,b))throw 'unexpected'}
        const item=new Item(), obj={items:[item],visit}; item.kind=Symbol();
        for(let i=0;i<16;++i)obj.visit(0,check,17);
        if(count || obj.items[0]!==item)throw 'early';
        item.kind=tag.accepted;obj.visit(0,check,17);
        if(count!==1 || obj.items[0]!==17)throw 'body';
        let descriptor={configurable:true,get(){log.push('get');return false}};
        Object.defineProperty(item,'accepted',descriptor);obj.items[0]=item;obj.visit(0,check,8);
        const prox=new Proxy(check,{apply(f,t,args){log.push('proxy');return Reflect.apply(f,t,args)}});
        obj.visit(0,prox,0);
        if(log.join()!=='get,proxy,get')throw 'getter/proxy order';
        const boom={}, extras={get next(){throw boom}};
        function more(a,b,callback){if(callback(a,b.next))throw 'unexpected'}
        try{more(item,extras,check);throw 'missing'}catch(e){if(e!==boom)throw e}
        const iterator=Array.prototype[Symbol.iterator];
        Array.prototype[Symbol.iterator]=function(){Array.prototype[Symbol.iterator]=iterator;log.push('iter');return iterator.call(this)};
        obj.visit(0,check,7);
        if(log.slice(-2).join()!=='iter,get')throw 'iterator order';
        consume(item,0,check);if(log.pop()!=='get')throw 'condition';
        """)
    #expect(result.kind == "return")
}

@Test func forwardedCallbackGuardsRespectReceiversReplacementsAndExceptions() throws {
    let result = try evaluate("""
        "use strict";
        const tags={on:Symbol()}, calls=[];
        class Item{get enabled(){return this.kind===tags.on}}
        class Handler{dispatch(o,f){return f(o,this)}}
        const handler=new Handler(), owner={values:[new Item()],visit(i,f,...tail){
            const v=f(this.values[i],...tail);if(v)this.values[i]=v
        }};
        function check(o,h){if(!o.enabled)return;calls.push(h);return 27}
        function forward(o,h){return h.dispatch(o,check)}
        for(let i=0;i<32;++i)owner.visit(0,forward,handler);
        if(calls.length||!(owner.values[0] instanceof Item))throw 'false';
        owner.values[0].kind=tags.on;owner.visit(0,forward,handler);
        if(owner.values[0]!==27 || calls[0]!==handler)throw 'receiver';
        const error={};
        handler.dispatch=function(){calls.push(9);throw error};
        try{owner.visit(0,forward,handler);throw 'missing'}catch(e){if(e!==error||calls[1]!==9)throw e}
        let argsSeen=0;Object.defineProperty(handler,'dispatch',{get(){++argsSeen;return ()=>0}});
        owner.visit(0,forward,handler);if(argsSeen!==1 || owner.values[0]!==27)throw 'lookup';
        """)
    #expect(result.kind == "return")
}

@Test func registerFunctionsResumeWithLiveLocalsReceiversAndTheOriginalEffectSite() throws {
    let text = """
        "use strict";
        function compute(x,y,o){let total=x*y;total+=o.left;return total+o.right}
        function call(target,n){let value=n+4;return 1+target.method(value,target.count)}
        function loop(n,callback){var i=0,sum=0;while(i<n){sum+=i++;}return callback(sum)}
        """
    var parser = try Parser(Units(text.utf16))
    let functions = try parser.parse().declarations
    #expect(functions.contains { RegisterFunction($0) != nil })
    let r = try evaluate(text + """
        const log=[], o={left:4,get right(){log.push("right");return 3}};
        if(compute(2,5,o)!==17 || log.join()!=="right")throw "accessor";
        let owner={count:3, get method(){log.push("method");return function(n,c){if(this!==owner)throw "receiver";return n+c}}};
        if(call(owner,3)!==11 || log.join()!=="right,method")throw "call";
        const err={};Object.defineProperty(owner,"count",{get(){throw err}});
        try{call(owner,3);throw "missing"}catch(e){if(e!==err || log.join()!=="right,method,method")throw e}
        if(loop(100,x=>x)!==4950)throw "resume";
        function factory(v){return function(n){let a=n+3;return a+v.value}}
        const first=factory({value:9}),second=factory({value:15});
        if(first(2)!==14 || second(2)!==20)throw "closure";
        function tdz(n){if(n)return x;let x=5;return x}
        try{tdz(1);throw "missing"}catch(e){if(!(e instanceof ReferenceError))throw e}
        if(tdz(0)!==5)throw "tdz init";
        """)
    #expect(r.kind == "return")
}

@Test func registerContinuationsReloadLocalsAfterObservableGettersAndCalls() throws {
    let result = try evaluate("""
        "use strict";
        function calculate(obj,fn,n){
            let v=n+2;
            let set=x=>v=x;
            fn(set);
            let y=v+obj.a;
            return y+obj.b+v;
        }
        let events=[],mutate;
        const obj={get a(){events.push('a');mutate(11);return 7},get b(){events.push('b');return 3}};
        for(let i=0;i<4;i++){
            let r=calculate(obj,s=>{events.push('call');mutate=s;s(4)},1);
            if(r!==25)throw r;
        }
        if(events.join()!==Array(4).fill('call,a,b').join())throw "order";
        const token={};
        try{calculate({get a(){throw token}},s=>s(7),6);throw 'missing'}catch(e){if(e!==token)throw e}
        function nested(obj,n){let k=n+1;return obj.run(k)+obj.run(k+1)}
        const child={v:2,run(n){if(this!==child)throw 'receiver';return n*this.v}};
        if(nested(child,2)!==14)throw 'calls';
        """)
    #expect(result.kind == "return")
}

@Test func uncapturedLoopBindingsPreserveInitializationAndShadowing() throws {
    let text = """
        "use strict";
        function walk(obj,visit) {
            for(let i=0;i<obj.length;++i) {
                let {left,right}=obj[i];
                visit(i,left,right);
            }
        }
        """
    var parser = try Parser(Units(text.utf16))
    let walk = try #require(parser.parse().declarations.first)
    #expect(walk.body.code.contains { if case .resetBlockLocals = $0 { true } else { false } })
    let result = try evaluate(text + """
        const log=[], input=[{left:2,right:3},{left:7,right:9}];
        walk(input,(i,a,b)=>log.push(i+a+b));
        if(log.join()!=="5,17")throw "visit";
        function tdz(callback){for(let i=0;i<2;++i){let saved=i?later:3;let later=4;callback(saved,later)}}
        try{tdz(x=>log.push(x));throw "missing"}catch(e){if(!(e instanceof ReferenceError)||log.pop()!==3)throw e}
        function readonly(f){for(let i=0;i<2;++i){const x=1;f(x);x=2}}
        try{readonly(()=>0);throw "missing"}catch(e){if(!(e instanceof TypeError))throw e}
        let outer=11;
        function shadow(f){let before=outer;for(let i=0;i<2;++i){let outer=i;f(outer)}return before+outer}
        if(shadow(()=>0)!==22)throw "outer";
        function capture(f){const saved=[];for(let i=0;i<2;++i){f();saved.push(()=>i)}return saved}
        if(capture(()=>0).map(f=>f()).join()!=="0,1")throw "capture";
        function dynamic(f){for(let i=0;i<2;++i){let k=5;f(eval("()=>i+k"))}}
        const saved=[];dynamic(f=>saved.push(f));if(saved.map(f=>f()).join()!=="5,6")throw "eval";
        """)
    #expect(result.kind == "return")
}

@Test func registerPatternReadsResumeAtTheCorrectKeyAndRestoreExclusions() throws {
    let r = try evaluate("""
        "use strict";
        let events=[],key=Symbol(),token={};
        function visit(o,f){let v=1;let {a:x,b:y,...tail}=o;f(x,y,tail);return v+x+y}
        const object={get a(){events.push('a');return 2},get b(){events.push('b');return 4},c:7,[key]:9};
        let got;for(let i=0;i<3;++i)if(visit(object,(x,y,rest)=>got=rest)!==7)throw 'sum';
        if(events.join()!=='a,b,a,b,a,b'||'a' in got||'b' in got||got[key]!==9||got.c!==7)throw 'rest';
        const plain={a:4,get b(){throw token}};
        try{visit(plain,()=>{});throw 'missing'}catch(e){if(e!==token)throw e}
        function each(items,f){for(let i=0;i<items.length;++i){let {a,b}=items[i];f(a,b)}}
        events=[];each([object,{a:5,b:6}],(a,b)=>events.push(a+b));
        if(events.join()!=='a,b,6,11')throw 'loop';
        """)
    #expect(r.kind == "return")
}

@Test func nestedRegisterCallsFallBackBeforeVisibleEffectsAndUseLiveCapturedLocals() throws {
    let r = try evaluate("""
        "use strict";
        const events=[], token={};
        const obj={factor:4,run(x){return this.factor*x},get value(){return this.factor+2}};
        function call(o,x){let n=x+1;return o.run(n)+o.value}
        for(let i=0;i<30;++i)if(call(obj,2)!==18)throw 'pure';
        Object.defineProperty(obj,'value',{get(){events.push(this);return 3},configurable:true});
        if(call(obj,2)!==15||events.pop()!==obj)throw 'accessor';
        obj.run=function(n){events.push(n);throw token};
        try{call(obj,7);throw 'missing'}catch(e){if(e!==token||events.join()!=='8')throw e}
        function capture(n){let k=n;let read=()=>k;k+=2;return 1+read()}
        if(capture(4)!==7)throw 'captured write';
        function recurse(n){return n ? 1+recurse(n-1) : 4}
        if(recurse(30)!==34)throw 'depth';
        """)
    #expect(r.kind == "return")
}

@Test func registerChildrenSeeWritesToTheParentsPreviouslyExposedEnvironment() throws {
    let r=try evaluate("""
        "use strict";
        function expr(o,n) {
            let value=n, read=()=>value;
            Object.defineProperty(o,"x",{get:read,configurable:true});
            value+=3;let a=o.x;
            value*=2;let b=read();return a+b+value;
        }
        for(let i=0;i<20;++i)if(expr({},i)!==(i+3)*5)throw "captured";
        function run(n) {
            let current=n, read=()=>current, call=f=>1+f();
            current+=3;let a=call(read);current+=4;return a+call(read);
        }
        if(run(2)!==16)throw "nested capture";
        """)
    #expect(r.kind == "return")
}

@Test func registersAndOrdinaryFramesTransferTheLiveOperandsAcrossCallbacks() throws {
    let result = try evaluate("""
        "use strict";
        const log=[],token={};
        function collect(a,b,c){return [a,b,c].join(",")}
        function run(receiver,fn,n) {
            let local=n, set=x=>local=x, old=local;
            return collect(old, receiver.method(fn(set)), local);
        }
        const receiver={get method(){log.push("get");return function(v){
            if(this!==receiver)throw "receiver";log.push(v);return 2*v}}};
        for(let n=0;n<20;++n)if(run(receiver,s=>{s(9);return n+1},n)!==[n,2*(n+1),9].join())throw "live";
        function patterns(o,f){let {a,b,...rest}=o;return [a,f(),b,...Object.keys(rest)].join()}
        if(patterns({a:1,get b(){log.push("b");return 2},c:3},()=>4)!=="1,4,2,c")throw "pattern";
        try{run(receiver,()=>{throw token},3);throw "missing"}catch(e){if(e!==token)throw e}
        if(log.length!==42)throw "replayed effect";
        """)
    #expect(result.kind == "return")
}

@Test func pendingCallerRegistersTraceOnlyLiveOperandsThroughCollectionAndReentry() {
    JavaScriptRealm.runOnCommandLine { realm in
        realm.installTestShell(arguments:[],dollarVM:true,output:{_ in})
        let result = try? realm.evaluate("""
            "use strict";
            let count=0,expected={},weak;
            function make(){let x={v:19};weak=new WeakRef(x);return x}
            function f(o,fn){let n=4;return o.check(make(),fn(n),o.method(fn(n+1)))}
            const o={check(a,b,c){if(this!==o||a!==weak.deref())throw "root";return a.v+b+c},
                get method(){gc();count++;return function(x){if(this!==o)throw expected;return x+2}}};
            for(let i=0;i<10;i++)if(f(o,x=>{gc();return x})!==30)throw "result";
            if(count!==10)throw "count";
            try{f(o,()=>{gc();throw expected});throw "missing"}catch(e){if(e!==expected)throw e}
            function outer(o,callback){let saved=2;function change(x){saved=x}
                return o.check(make(),callback(change),saved);}
            if(outer(o,f=>{f(7);gc();return 5})!==31)throw "captured";
            """)
        #expect(result?.kind == "return")
    }
}

@Test func switchScopesKeepLexicalDeclarationsAndUnwindOuterBranches() throws {
    let cases = (0..<64).map { "case \($0): total+=\($0); break;" }.joined(separator:"\n")
    let js = """
        function dispatch(value,total){ switch(value){ \(cases) default:total--; } return total; }
        if(dispatch(54,2)!==56 || dispatch(70,0)!==-1) throw 'case';
        let history=[];
        outer: for(let i=0;i<4;i++){
            switch(i){
            case 0: { let x=i; history.push(()=>x); continue outer; }
            case 1: try { continue outer; } finally { history.push(()=>i); }
            case 2: switch(i){case 2:break outer;}
            }
        }
        if(history.map(f=>f()).join()!=='0,1') throw 'branch unwind';
        let x=9;
        function lexical(k){ switch(k){case 1:return x; default:let x=3;return ()=>x;} }
        let tdz=false; try { lexical(1); } catch(e) { tdz=e instanceof ReferenceError; }
        if(!tdz || lexical(0)()!==3 || x!==9) throw 'switch lexical binding';
        """
    var parser = try Parser(Units(js.utf16),nestingLimit:64)
    let functions = try parser.parse().declarations
    let dispatch = try #require(functions.first { $0.name == "dispatch" })
    #expect(!dispatch.body.code.contains { if case .enterBlock = $0 { true } else { false } })
    let lexical = try #require(functions.first { $0.name == "lexical" })
    #expect(lexical.body.code.contains { if case .enterBlock = $0 { true } else { false } })
    let realm = JavaScriptRealm()
    realm.parserNestingLimit = 64
    #expect(try realm.evaluate(js).kind == "return")
}

@Test func registerSwitchRegionsRespectScopeReceiverAndFallthrough() throws {
    let cases = (0..<115).map { "case \($0): s+=o.read(\($0));break;" }.joined()
    let js = """
        "use strict";
        let hits=0, o={n:2,read(x){if(this!==o)throw "receiver";++hits;return this.n+x}};
        function dispatch(k,o){let s=3;switch(k){\(cases) default:s+=5;}return s}
        for(let i=0;i<150;++i)if(dispatch(i,o)!==(i<115?i+5:8))throw "destination";
        if(hits!==115)throw "calls";
        const token={};Object.defineProperty(o,"read",{get(){throw token}});
        try{dispatch(70,o);throw "missing"}catch(e){if(e!==token)throw e}
        """
    var parser=try Parser(Units(js.utf16))
    let fn=try #require(parser.parse().declarations.first { $0.name=="dispatch" })
    #expect(fn.body.code.count>1024)
    let registers=try #require(RegisterFunction(fn))
    var prepared=false
    for (pc,op) in fn.body.code.enumerated() {
        if case .dispatchSwitch(let table)=op {
            table.visitDestinations { if registers.hasEmptyEntry(at:pc+$0) { prepared=true } }
        }
    }
    #expect(prepared)
    #expect(try evaluate(js).kind == "return")
}

@Test func registerCallABIResolvesTheTargetOnceAndDeliversEveryArgumentToTheVM() {
    JavaScriptRealm.runOnCommandLine { realm in
        realm.installTestShell(arguments:[],dollarVM:true,output:{_ in})
        let result=try? realm.evaluate("""
            "use strict";
            let calls=0, token={}, obj={n:3}, log=[];
            let f=new Proxy(function(){},{apply(fn,base,args){
                calls++;gc();if(base!==obj)throw token;return args.join(":")+":"+base.n}});
            Object.defineProperty(obj,"method",{get(){log.push(1);return f}});
            function invoke(o,x,y){let n=x+1;return [x,o.method(n,y),n].join("|")}
            for(let i=0;i<12;i++)if(invoke(obj,i,7)!==[i,[i+1,7,3].join(":"),i+1].join("|"))throw "args";
            f=function(){throw token};try{invoke(obj,9,8);throw "missing"}catch(e){if(e!==token)throw e}
            if(log.length!==13||calls!==12)throw "order";
            let foreign=$vm.createGlobalObject();f=foreign.Function("x","return this.n+x");
            if(invoke(obj,1,2)!=="1|5|2")throw "realm";
            f=function(x,y){return this.n+x+y}.bind({n:4},2);
            if(invoke(obj,1,2)!=="1|8|2")throw "bound";
            """)
        #expect(result?.kind=="return")
    }
}

@Test func registerCallbacksObserveReplacedGettersAndRestIteration() throws {
    let r=try evaluate("""
        "use strict";
        const state={};let calls=0,replaced=0;const marker={},other={};
        class Item{constructor(tag){this.tag=tag}get selected(){return this.tag===state.want}}
        state.want=marker;
        function use(item,place){if(!item.selected)return;calls++;return place}
        function pass(i,f,...args){const replacement=f(this.items[i],...args);if(replacement)this.items[i]=replacement}
        const box={items:[new Item(other),new Item(marker)],pass};
        function walk(o,f,i,to){let n=i+0;o.pass(n,f,to);return n+1}
        for(let i=0;i<30;i++)if(walk(box,use,0,6)!==1)throw "return";
        if(calls!==0)throw "falsy";
        state.want=other;const replacement=new Item(marker);walk(box,use,0,replacement);
        if(calls!==1||box.items[0]!==replacement)throw "mutation";
        Object.defineProperty(Item.prototype,"selected",{get(){replaced++;return true},configurable:true});
        const token={};try{walk(box,(x)=>{if(x.selected)throw token},1,0);throw "missing"}catch(e){if(e!==token)throw e}
        if(replaced!==1)throw "getter replay";
        const iter=Array.prototype[Symbol.iterator];let observed=0;
        Array.prototype[Symbol.iterator]=function(){observed++;return iter.call(this)};
        try{walk(box,use,0,replacement)}finally{Array.prototype[Symbol.iterator]=iter}
        if(!observed||replaced!==2)throw "iterator";
        """)
    #expect(r.kind=="return")
}

@Test func registerClosureCreationPreservesIdentityCapturedWritesAndCollectorRoots() {
    JavaScriptRealm.runOnCommandLine { realm in
        realm.installTestShell(arguments:[],dollarVM:true,output:{_ in})
        let r=try? realm.evaluate("""
            "use strict";
            const receiver={value:7, run(x,observe){
                let live=x;observe(()=>live);live+=3;
                const next=()=>this.value+live;observe(next);live++;
                return next;
            }};
            const kept=[];function observe(f){gc();kept.push(f)}
            for(let n=0;n<14;n++){
                let f=receiver.run(n,observe), first=kept[2*n];
                if(f!==kept[2*n+1]||f===first||first()!==n+4||f()!==n+11)throw "captures";
            }
            gc();if(new Set(kept).size!==kept.length||kept[0]()!==4)throw "identity";
            function build(n){let x=n+2;return function(){return x++}}
            const a=build(4),b=build(4);if(a()!==6||a()!==7||b()!==6)throw "separate";
            """)
        #expect(r?.kind=="return")
    }
}

@Test func registerMemberSitesReadLiveFieldsAndInvalidateInheritedAccessors() {
    JavaScriptRealm.runOnCommandLine { realm in
        realm.installTestShell(arguments:[], dollarVM:true, output:{ _ in })
        let result = try? realm.evaluate("""
            "use strict";
            class Box { constructor(value){this.data=value} get item(){return this.data} read(){return this.item} }
            function read(box){let value=box.item;return value+box.read()}
            const first=new Box(3), second=new Box(7), token={};
            for(let i=0;i<40;i++)if(read(i%2?first:second)!==(i%2?6:14))throw "receiver";
            first.data=13;if(read(first)!==26)throw "stale";
            Object.defineProperty(first,"data",{get(){throw token},configurable:true});
            try{read(first);throw "missing"}catch(e){if(e!==token)throw e}
            let calls=0;Object.defineProperty(Box.prototype,"item",{get(){calls++;return this.data+1},configurable:true});
            if(read(second)!==16||calls!==2)throw "invalidation";
            const alt={item:14,read(){return this.data}};Object.setPrototypeOf(second,alt);
            if(read(second)!==21)throw "prototype";
            second.item=1;if(read(second)!==8)throw "shadow";
            delete second.item;second.extra=0;second.item=6;
            const symbol=Symbol("s");second[symbol]={};second[3]=0;second[1]=0;
            if(Reflect.ownKeys(second).map(String).join()!=="1,3,data,extra,item,Symbol(s)"||read(second)!==13)throw "order";
            const holder=new Box({}), weak=new WeakRef(holder.data);gc();if(weak.deref()!==holder.data)throw "gc";
            const proxy=new Proxy(second,{get(o,k,r){return k==="item"?100:Reflect.get(o,k,r)}});
            if(read(proxy)!==107)throw "proxy";
            """)
        #expect(result?.kind == "return")
    }
}

@Test func compactRegisterInstructionsKeepLongBranchesAndSeparateValuePools() throws {
    let cases=(0..<105).map { "case \($0): return o.m('key\($0)',\($0));" }.joined()
    let r=try evaluate("""
        "use strict";function pick(k,o){switch(k){\(cases) default:return -1}}
        const o={m(s,n){return this===o&&s==="key"+n?n:-3}};
        for(let i=0;i<120;i++)if(pick(i,o)!==(i<=104?i:-1))throw "pool";
        const marker=Symbol();function keep(arg){let n=5;const f=()=>arg;n--;return [f(),n]}
        if(keep(marker)[0]!==marker||keep(null)[1]!==4)throw "capture";
        """)
    #expect(r.kind=="return")
}

@Test func registerDispatchGuardsCapturedLabelsAndFreshActivations() throws {
    let result = try evaluate("""
        "use strict";
        const A=Symbol(), B=Symbol(), C=Symbol(), D=Symbol();
        function make(label, n) {
            const first=label;
            function f(x) {
                switch(x) {
                case first: return n;
                case B: return 2;
                case C: return 3;
                case D: return 4;
                default: return -1;
                }
            }
            return [f, x=>n=x];
        }
        const [f, set]=make(A,7), [g]=make(B,9);
        function local(A,x){switch(x){case A:return 1;case B:return 2;case C:return 3;case D:return 4;}return 0}
        for (let i=0;i<40;++i) {
            set(i);
            if (f(A)!==i || f(B)!==2 || g(A)!==-1 || g(B)!==9 || f(C)!==3) throw 'capture';
            if (local(C,A)!==0 || local(D,D)!==1 || local(C,D)!==4) throw 'shadow';
        }
        let seen=0;
        function observe(x){switch(x){case A: seen++; case B: seen++;break; case C: break; case D: throw x;}}
        observe(A); observe(B); try {observe(D)} catch(e){if(e!==D)throw e}
        if (seen!==3) throw 'replayed effect';
        """)
    #expect(result.kind == "return")
}

@Test func closuresSeparateInitialMetadataOnDescriptorChanges() throws {
    let result = try evaluate("""
        function make(n) { const add = (x,y=4)=>x+y+n; return add; }
        const a=make(1), b=make(2), c=make(3);
        delete a.length;
        Object.defineProperty(b,'name',{get(){return 'other'}});
        if(a===b || a(2)!==7 || b(2)!==8 || c(2)!==9) throw 'capture';
        if(Object.hasOwn(a,'length') || b.name!=='other' || c.length!==1 || c.name!=='add') throw 'metadata';
        if(Reflect.ownKeys(c).join()!=='length,name') throw 'order';
        for(const k of ['length','name']){
            const d=Object.getOwnPropertyDescriptor(c,k);
            if(d.writable || d.enumerable || !d.configurable) throw 'attributes';
        }
        function method(key) { return {[key](x){return x}}[key]; }
        if(method(Symbol('s')).name!=='[s]' || method('x').name!=='x') throw 'name';
        """)
    #expect(result.kind == "return")
}

@Test func nestedRegisterTransfersKeepLiveReferencesAndExceptionSites() {
    JavaScriptRealm.runOnCommandLine { realm in
        realm.installTestShell(arguments:[],dollarVM:true,output:{ _ in })
        let result = try? realm.evaluate("""
            "use strict";
            let hits=0;
            const boom={}, obj={n:5, get value(){++hits; gc(); if(hits%3===0)throw boom; return this.n;}};
            function leaf(o,v){let result=v; result+=o.value; return result}
            function mid(o,x){let saved=x+1; saved+=leaf(o,x+2); return saved}
            function top(o,i){return i+mid(o,i)*2}
            for(let i=0;i<90;++i){
                try { if(top(obj,i)!==5*i+16 || i%3===2)throw 'result' }
                catch(e){if(e!==boom || i%3!==2)throw e}
                if(hits!==i+1)throw 'repeated getter';
            }
            function recurse(n,x){if(n===0)return x;return n+recurse(n-1,x+1)}
            for(let i=0;i<30;++i) if(recurse(i,1)!==1+i+(i*(i+1))/2)throw 'depth';
            """)
        #expect(result?.kind == "return")
    }
}

@Test func materializedRegisterClosuresKeepSharedLocalsAndLexicalThis() {
    JavaScriptRealm.runOnCommandLine { realm in
        realm.installTestShell(arguments:[],dollarVM:true,output:{ _ in })
        let result = try? realm.evaluate("""
            'use strict';
            const owner={tag:13, run(x,pass){
                let n=x+1;
                let read=()=>this.tag+n;
                n+=2;
                pass(read, v=>n=v);
                n+=1;
                return read;
            }};
            function tunnel(o,v,f){let a=o.run(v,f);return a}
            function unbox(v){let n=v;let read=()=>n;n+=4;return read}
            const kept=[];
            function observe(read,set){gc();kept.push(read);set(read()+2)}
            for(let i=0;i<20;i++){
                let read=tunnel(owner,i,observe);
                if(read!==kept[i] || read()!==i+32 || unbox(i)()!==i+4)throw 'closure';
            }
            gc(); owner.tag=10;
            if(kept[0]()!==29 || kept[19]()!==48)throw 'live';
            """)
        #expect(result?.kind == "return")
    }
}

@Test func registerStoresHonorPrototypeChangesAndNeverReplayEffects() throws {
    let r = try evaluate("""
        'use strict';
        const proto={}, events=[];
        function write(o,v){o.x=v;return o.x}
        function pass(o,v){return 1+write(o,v)}
        for(let i=0;i<50;++i)if(pass(Object.create(proto),i)!==i+1)throw 'initial';
        const token={};
        Object.defineProperty(proto,'x',{configurable:true,set(x){events.push(x);throw token}});
        const x=Object.create(proto);
        try{pass(x,51);throw 'missing'}catch(e){if(e!==token || events.join()!=='51')throw 'setter'}
        delete proto.x;
        Object.defineProperty(proto,'x',{value:0,writable:false,configurable:true});
        try{pass(x,52);throw 'writable'}catch(e){if(!(e instanceof TypeError))throw e}
        delete proto.x;
        if(pass(x,53)!==54)throw 'restored';
        function rhs(o,fn){return o.y=fn()}
        if(rhs(x,()=>{Object.defineProperty(x,'y',{set(v){events.push(v)}});return 54})!==54)throw 'rhs';
        function change(o){o.z=1;return o.effect}
        function chain(o){return 1+change(o)}
        const obj={get effect(){events.push(this.z);delete this.z;throw token}};
        for(let i=0;i<4;++i){try{chain(obj)}catch(e){if(e!==token)throw e}}
        if(events.join()!=='51,54,1,1,1,1' || 'z' in obj)throw 'replay';
        const side={n:0,get test(){this.n=this.n+1;events.push(this.n);return this.n}};
        function use(o){return o.test+1}
        for(let i=0;i<10;++i)if(use(side)!==i+2)throw 'speculative write';
        """)
    #expect(r.kind == "return")
}

@Test func registerConstructionPreservesReceiverOnLateSetterAndAlternateTargets() throws {
    let result = try evaluate("""
        'use strict';
        const events=[];
        class Pair { constructor(a,b){this.a=a;this.b=b;this.sum=a+b} }
        for(let i=0;i<30;++i){const p=new Pair(i,3);if(p.sum!==i+3||!(p instanceof Pair))throw 'pair'}
        Object.defineProperty(Pair.prototype,'b',{set(v){events.push(this);this.y=this.a+v},configurable:true});
        let p=new Pair(2,6);
        if(events.length!==1 || events[0]!==p || p.y!==8 || p.sum!==8 || Object.hasOwn(p,'b'))throw 'setter';
        delete Pair.prototype.b;
        let n=0;const target=new Proxy(function(){},{get(t,k){if(k==='prototype'){++n;return null}return t[k]}});
        let q=Reflect.construct(Pair,[4,5],target);
        if(n!==1||q.sum!==9||Object.getPrototypeOf(q)!==Object.prototype)throw 'target';
        class Fields{z=7;constructor(){this.x=this.z}}
        class Child extends Pair {constructor(){super(8,2);this.x=4}}
        function Other(x){this.value=x;return x}
        const special={}; if(new Fields().x!==7||new Child().sum!==10||new Other(special)!==special||new Other(3).value!==3)throw 'construction';
        """)
    #expect(result.kind == "return")
}

@Test func arrowInstancesKeepDistinctDescriptorsAndLexicalBindings() throws {
    let result = try evaluate("""
        'use strict';
        function factory(n) {
            const add = value => this.base + n + value;
            return add;
        }
        const obj = {base: 20, factory};
        const first = obj.factory(1), second = obj.factory(2);
        if (first === second || first(4) !== 25 || second(4) !== 26) throw 'binding';
        Object.defineProperty(first, 'name', {value: 'changed'});
        delete first.length;
        Object.setPrototypeOf(first, null);
        if (Object.hasOwn(first,'length') || first.name !== 'changed' || first(5) !== 26) throw 'mutation';
        for (const fn of [second, obj.factory(3)]) {
            const d = Object.getOwnPropertyDescriptor(fn,'length');
            if (!d.configurable || d.enumerable || d.writable || d.value !== 1) throw 'descriptor';
            if (fn.name !== 'add' || Object.getPrototypeOf(fn) !== Function.prototype) throw 'template';
            if (Object.getOwnPropertyNames(fn).join() !== 'length,name') throw 'order';
        }
        """)
    #expect(result.kind == "return")
}

@Test func resumedReturnsPublishCapturedLocalsAndRestoreTheParent() throws {
    let result = try evaluate("""
        'use strict';
        const getters = [];
        function explicit(n) {
            getters.push(() => n);
            n += 3;
            return n;
        }
        function implicit(n) {
            getters.push(() => n);
            n += 4;
        }
        function outer(n) { return 2 * explicit(n) + (implicit(n) === undefined); }
        for (let i = 0; i < 50; ++i) {
            if (outer(i) !== 2 * (i + 3) + 1) throw 'parent';
        }
        for (let i = 0; i < 50; ++i) {
            if (getters[i*2]() !== i+3 || getters[i*2+1]() !== i+4) throw 'locals';
        }
        """)
    #expect(result.kind == "return")
}

@Test func builtinPayloadsAreIndependentOfDescriptorCopiesAndHostSlots() {
    var original = HeapObject(dateValue:12,prototype:nil)
    original.rawJSON = [120]
    var copy = original
    copy.dateValue = 30
    copy.rawJSON = [121]
    #expect(original.dateValue == 12)
    #expect(original.rawJSON == [120])
    #expect(copy.dateValue == 30)
    #expect(copy.rawJSON == [121])
    copy.dateValue = nil
    #expect(copy.dateValue == nil)
    #expect(original.dateValue == 12)
}

@Test func callbackEntryMaterializesDeclarationsOnlyOnObservablePaths() throws {
    let result = try evaluate("""
        'use strict';
        const tags = {use:1, save:2};
        function visit(x, f, ...args) {
            const v = f(x, ...args);
            if (v) saved.push(v);
        }
        const saved = [];
        function choose(item, n) {
            function capture() { return n; }
            switch (item.tag) {
            case tags.use: return capture();
            case tags.save: return capture;
            default: break;
            }
        }
        class Item { constructor(n) { this.n=n } get tag() { return this.n } }
        for (let i = 0; i < 60; ++i) visit(new Item(0), choose, i);
        visit(new Item(2),choose,42);
        visit(new Item(2),choose,43);
        tags.use = 0;
        visit(new Item(0),choose,44);
        if (saved.length !== 3 || saved[0] === saved[1] || saved[0]() !== 42 ||
            saved[1]() !== 43 || saved[2] !== 44) throw 'declaration';
        const token = {};
        let effects = 0;
        Object.defineProperty(Item.prototype, 'tag', {get(){ ++effects; throw token }});
        try { visit(new Item(0),choose,45); throw 'missing' } catch(e) { if (e !== token) throw e }
        if (effects !== 1) throw 'replayed getter';
        function shadow(item, hidden) { function hidden(){ return item; } return hidden; }
        visit(5, shadow, null);
        if (saved[3]() !== 5) throw 'shadow';
        """)
    #expect(result.kind == "return")
}

@Test func forwardedArrowsPreserveIdentityWhenTheyEscapeTheRegisterChain() throws {
    let result = try evaluate("""
        'use strict';
        const events = [], saved = [];
        class Entry {
            constructor(active) { this.active = active; }
            get selected() { return this.active; }
            forward(context, value) { return context.accept(this,value); }
        }
        const context = {accept(entry, value) {
            if (!entry.selected) return;
            events.push(value);
            return value;
        }};
        function pass(o, callback) {
            o.visit(0,callback);
            o.visit(1,callback);
        }
        const target = {
            rows:[new Entry(false),new Entry(false)],
            visit(i,callback) { const answer=callback(this.rows[i]); if(answer) events.push('write'); },
            relay(callback) { pass(this,callback); },
            run(context,value) { this.relay(x => x.forward(context,value)); }
        };
        for(let i=0;i<80;++i) target.run(context,i);
        target.rows[1].active = true;
        target.run(context,37);
        if(events.join() !== '37,write') throw 'effect';
        target.relay = function(f) { saved.push(f); };
        target.run(context,41); target.run(context,42);
        if(saved[0] === saved[1] || saved[0](target.rows[1]) !== 41 || saved[1](target.rows[1]) !== 42) throw 'capture';
        const token = {};
        let reads = 0;
        Object.defineProperty(target,'relay',{get(){ ++reads; throw token }});
        try{target.run(context,43);throw 'missing'}catch(e){if(e!==token) throw e}
        if(reads !== 1) throw 'replay';
        """)
    #expect(result.kind == "return")
}

@Test func registerCallersAvoidAllocatingForwardedArrowsAcrossNestedMethods() throws {
    let realm = JavaScriptRealm()
    let setup = try realm.evaluate("""
        'use strict';
        function pass(box, callback) { box.visit(0, callback); }
        const item = {ready:false, send(sink,value) { return sink.receive(this,value); }};
        const sink = {receive(item,value) { if (!item.ready) return; return value; }};
        const box = {
            data:[item],
            total:0,
            visit(i,callback) { const v=callback(this.data[i]); if(v) this.total+=v; },
            relay(callback) { pass(this,callback); },
            send(sink,n) { this.relay(item => item.send(sink,n)); }
        };
        function loop(n) {
            for(let i=0;i<n;i++) box.send(sink,i+1);
        }
        loop(20);
        """)
    #expect(setup.kind == "return")
    let start = realm.heap.count
    #expect(try realm.evaluate("'use strict'; loop(200)").kind == "return")
    // A polling boundary may still need the ordinary continuation.
    let allocated = realm.heap.count - start
    #expect(allocated < 20)
    #expect(try realm.evaluate("""
        'use strict';
        item.ready = true;
        loop(5);
        if (box.total !== 15) throw 'late write';
        box.relay = function(callback) { callback = () => 4; pass(this,callback); };
        loop(2);
        if (box.total !== 23) throw 'reassigned parameter';
        """).kind == "return")
}

@Test func cachedOuterReadsTrackShadowingReplacementAndFreshClosures() throws {
    let result = try evaluate("""
        var counter = 1, calls = 0;
        function factory(value) {
            return function read(n) { 'use strict'; return value + counter + n; };
        }
        const left = factory(2), right = factory(7);
        for (let i = 0; i < 40; i++) {
            counter = i;
            if (left(1) !== i+3 || right(1) !== i+8) throw 'location';
        }
        function shadow(n) {
            if (n) eval("var counter = 900");
            return counter;
        }
        if (shadow(0) !== 39 || shadow(1) !== 900 || shadow(0) !== 39) throw 'eval';
        globalThis.switchable = 17;
        function read(x) { 'use strict'; return switchable + x; }
        for (let i = 0; i < 40; ++i) if (read(i) !== i+17) throw 'data';
        Object.defineProperty(globalThis, 'switchable', {get(){calls++;return 40}, configurable:true});
        if (read(1) !== 41 || calls !== 1) throw 'getter';
        delete globalThis.switchable;
        try { read(0); throw 'missing'; } catch(e) { if (!(e instanceof ReferenceError)) throw e; }
        """)
    #expect(result.kind == "return")
}

@Test func freshConstructionPreservesFieldOrderAndObservesChanges() throws {
    var parser = try Parser(Units("""
        'use strict';
        function Pair(a) { this.key = Class.tag; this.x = a; }
        function make(n) { let obj = new Pair(n); obj.key = Class.next; obj.y = n; return obj; }
        """.utf16))
    let declarations = try parser.parse().declarations
    #expect(declarations.count == 2)
    for f in declarations { #expect(f.body.construction != nil) }
    let result = try evaluate("""
        'use strict';
        const Class = {tag:1,next:2};
        class Pair { constructor(a) { this.key = Class.tag; this.x = a; } }
        let Kind = Pair;
        function make(n) { let obj = new Kind(n); obj.key = Class.next; obj.y = n; return obj; }
        let last;
        for (let i=0; i<100; ++i) {
            Class.next = i + 3;
            const obj = make(i);
            if (!(obj instanceof Pair) || obj === last || obj.x !== i || obj.key !== i+3 ||
                obj.y !== i || Object.keys(obj).join() !== 'key,x,y') throw 'order';
            last = obj;
        }
        let events = [];
        Object.defineProperty(Pair.prototype,'x',{set(n){events.push(this.key,n);},configurable:true});
        if (make(4).x !== undefined || events.join() !== '1,4') throw 'setter';
        delete Pair.prototype.x;
        if (make(5).x !== 5) throw 'deletion';
        Object.defineProperty(Class,'next',{get(){ events.push(7); throw 42; }});
        try { make(1); throw 'missing'; } catch (e) { if(e!==42) throw e; }
        if (events.join() !== '1,4,7') throw 'replayed';
        Kind = new Proxy(Pair,{ construct(){ events.push(9); return {}; } });
        try { make(2); } catch(e) { if(e!==42) throw e; }
        if (events.join() !== '1,4,7,9,7') throw 'proxy';
        """)
    #expect(result.kind == "return")
}

@Test func directConstructionGuardsNewTargetAndInstanceElements() throws {
    let result = try evaluate("""
        'use strict';
        function Box(x) { this.x = x; }
        function Other() {}
        const a = new Box(-0), b = new Box(), c = Reflect.construct(Box,[7],Other);
        if (!Object.is(a.x,-0) || !('x' in b) || b.x !== undefined || !(c instanceof Other) || c.x !== 7) throw 1;
        Box.prototype = {set x(v) { this.z = v; }};
        if (new Box(9).z !== 9) throw 2;
        class WithPrivate { #v=10; constructor(n){ this.n=n; } read(){return this.#v+this.n;} }
        if (new WithPrivate(3).read() !== 13) throw 3;
        class Derived extends WithPrivate { constructor(n) { this.n=n; } }
        try { new Derived(2); throw 4; } catch(e) { if (!(e instanceof ReferenceError)) throw e; }
        """)
    #expect(result.kind == "return")
}

@Test func arrayLoopsObserveLiveElementsAndCloseWithTheOriginalCursor() throws {
    let result = try evaluate("""
        'use strict';
        const a = [1,2,3], seen = [];
        const proto = Object.getPrototypeOf(a.values());
        const next = proto.next;
        let closed, reads=0;
        for (const item of a) {
            seen.push(item);
            if (item === 1) {
                proto.next = () => {throw 'late next'};
                Object.defineProperty(a,1,{get(){ reads++; a.push(4); return 20; }});
            }
            if (item === 3) {
                Object.defineProperty(proto,'return',{get(){
                    closed = this;
                    return function(){ if(this !== closed) throw 'wrong receiver'; return {}; };
                }, configurable:true});
                break;
            }
        }
        proto.next = next;
        if (seen.join() !== '1,20,3' || reads!==1 || next.call(closed).value !== 4 || !closed.next().done) throw 'close';
        delete proto.return;
        let hits = 0;
        const b = [4,5];
        b[Symbol.iterator] = function*(){ hits++; yield 99; };
        for (const x of b) if (x!==99) throw 'override';
        if(hits!==1) throw 'count';
        const c=[7,,9], captured=[];
        for(let n of c) { captured.push(()=>n); if(n===7)c.length=2; }
        if(captured.length!==2 || captured[0]()!==7 || captured[1]()!==undefined) throw 'bindings';
        """)
    #expect(result.kind == "return")
}

@Test func uncapturedArrayLoopsReuseSlotsWithoutLeakingBindings() throws {
    let realm = JavaScriptRealm()
    let setup = try realm.evaluate("""
        'use strict';
        function id(x){return x;}
        function sum(items) {
            let total=0;
            for(const x of items) { let v = id(x); total += v; }
            return total;
        }
        const items=[1,2,3,4];
        if(sum(items)!==10) throw 'setup';
        """)
    #expect(setup.kind == "return")
    let start = realm.heap.count
    #expect(try realm.evaluate("'use strict'; for(let i=0;i<100;i++) if(sum(items)!==10) throw i;").kind == "return")
    #expect(realm.heap.count-start < 10)
    let result = try realm.evaluate("""
        'use strict';
        function tdz() { for(let x of id(x)) {} }
        try { tdz(); throw 'missing'; } catch(e) { if (!(e instanceof ReferenceError)) throw e; }
        const rows = [[1,2],[3,4]];
        function nested(rows) {
            let total=0;
            for(const row of rows) for(const val of row) total+=id(val);
            return total;
        }
        if(nested(rows)!==10) throw 'nested';
        """)
    #expect(result.kind == "return")
}

@Test func ordinaryFactoriesAvoidPerInstanceScopeAllocation() throws {
    let realm = JavaScriptRealm()
    let setup = try realm.evaluate("""
        'use strict';
        class Record {
            constructor() { this.type = Record.empty; }
            static make(x) {
                const obj = new Record();
                obj.type = Record.ready;
                obj.payload = x;
                return obj;
            }
        }
        Record.empty = Symbol(); Record.ready = Symbol();
        Record.make(1);
        """)
    #expect(setup.kind == "return")
    let start = realm.scopes.nextAllocation
    let result = try realm.evaluate("""
        'use strict';
        var i=0, last;
        while (i<200) {
            last = Record.make(i);
            if (last.type !== Record.ready || last.payload !== i) throw 'bad fields';
            i++;
        }
        """)
    #expect(result.kind == "return")
    // A poll near the end of a budget may still take the full VM path.
    #expect(realm.scopes.nextAllocation-start < 20)
}

@Test func denseRegistersKeepNestedMethodReceiversAndRootsAcrossVMReturns() {
    JavaScriptRealm.runOnCommandLine { realm in
        realm.installTestShell(arguments:[],dollarVM:true,output:{_ in})
        let result = try? realm.evaluate("""
            'use strict';
            const token = Symbol('local'), log = [];
            const inner = {
                get middle() { log.push('get'); return this.add; },
                add(a,b,c) { if(this!==inner || a!==token) throw 'receiver'; return b+c; }
            };
            const outer = {
                join(a,b,c,d) {
                    if(this!==outer || a.tag!==token || b!==11 || c!==17 || d!==-1) throw 'arguments';
                    return a;
                }
            };
            function bounce(n) { gc(); log.push(n); return n; }
            function compute(a,b,c) {
                let n=1;
                n+=a.join(c,b.middle(token,bounce(4),7),b.add(token,9,bounce(8)),-1).x;
                return n;
            }
            for(let i=0;i<100;i++) {
                const before=log.length;
                if(compute(outer,inner,{tag:token,x:i})!==i+1 || log.slice(before).join()!=='get,4,8')
                    throw 'resume';
            }
            const failure = {};
            inner.add = function(){ gc(); throw failure; };
            try {compute(outer,inner,{}); throw 'missed';} catch(e) {if(e!==failure)throw e;}
            """)
        #expect(result?.kind == "return")
    }
}

@Test func compactPayloadsPreserveIdentityAndNumericBitsOnReentry() throws {
    let result = try evaluate("""
        'use strict';
        const values=[undefined,null,true,false,NaN,-0,Infinity,-Infinity,Number.MIN_VALUE,
            123456789012345678901234n,Symbol(),Symbol.for('x'),Symbol.iterator,
            String.fromCharCode(0xd800),{},Math.abs,Array];
        function through(a,f) { const old=a; let v=f(a); return Object.is(old,v); }
        const fn=new Proxy(x=>x,{apply(t,r,args){return args[0];}});
        for(let i=0;i<12000;i++) if(!through(values[i%values.length],fn)) throw i;
        """)
    #expect(result.kind == "return")
}

@Test func indexedRecursionPreservesReceiversAndPreparedBuiltins() throws {
    let result = try evaluate("""
        function weave(out, s, n) {
            if (this !== globalThis) throw 'receiver';
            if (!n) return 0;
            out[n-1] = Math.max(weave(out,s.slice(1),n-1),s.charCodeAt(0));
            return out[n-1];
        }
        function receiver(row) { return row[0] && this; }
        function indirect(row) { return [receiver(row)][0]; }
        function write(row,x) { row[0] = Math.min(x,row[1]); return row[0]; }
        const original = String.prototype.slice;
        for (let i=0; i<60; ++i) {
            let data=[];
            if (weave(data,'cab',3)!==99 || data.join()!=='98,98,99') throw 'values';
            if (indirect([true])!==globalThis || receiver.call(null,[true])!==globalThis ||
                typeof receiver.call(42,[true])!=='object') throw 'boxing';
            if (!Object.is(write([0,0],-0),-0) || !Number.isNaN(write([0,5],NaN))) throw 'math';
        }
        let calls=0;
        String.prototype.slice=function(i){ ++calls; return original.call(this,i); };
        const a=[];
        weave(a,'cab',3);
        if (calls!==3 || a.join()!=='98,98,99') throw 'replaced';
        const b=[1,2];
        let log=[];
        Object.defineProperty(b,1,{get(){log.push('rhs');Math.min=()=>33;return 4;}});
        if(write(b,5)!==4 || write(b,5)!==33 || log.join()!=='rhs,rhs') throw 'prepared';
        """)
    #expect(result.kind == "return")
}

@Test func indexedStoresRespectReentryAndSpeculativeGetters() {
    JavaScriptRealm.runOnCommandLine { realm in
        realm.installTestShell(arguments:[],dollarVM:true,output:{_ in})
        let result = try? realm.evaluate("""
            'use strict';
            function apply(row,k,f) { return 7 + (row[k] = f(row)); }
            function mutate(row) { row[0] = row[0] + 1; return row[0]; }
            const row=[0], events=[];
            const getter={get x(){mutate(row); events.push('seen'); return row[0];}};
            function read(o){return o.x+1;}
            for (let i=1;i<=200;i++) if (read(getter)!==i+1 || events.length!==i) throw 'replayed';
            const target=[];
            function rhs(a) {
                gc();
                Object.defineProperty(a,'1',{set(x){events.push(x);},configurable:true});
                return 8;
            }
            if (apply(target,1,rhs)!==15 || events.pop()!==8) throw 'descriptor';
            let key = {toString(){events.push('key');return '1';}};
            let proxy = new Proxy(target,{set(t,k,v){events.push(k,v);return true;}});
            if (apply(proxy,key,()=>{events.push('rhs');return 3;})!==10 ||
                events.slice(-4).join()!=='rhs,key,1,3') throw 'order';
            try { apply(Object.freeze([0]),0,()=>9); throw 'missing'; }
            catch(e){if(!(e instanceof TypeError))throw e;}
            """)
        #expect(result?.kind == "return")
    }
}

@Test func shortIndexGapsPreserveHolesAndInheritedSetters() throws {
    let result = try evaluate("""
        'use strict';
        function fill(a,k,v) { a[k]=v; return a[k]; }
        const a=[];
        fill(a,4,undefined);
        if (a.length!==5 || 0 in a || !(4 in a) || Object.keys(a).join()!=='4') throw 'holes';
        let seen=[];
        const parent=Object.create(Array.prototype,{
            2:{set(v){ seen.push(v); },get(){return 42;}},
            3:{value:7,writable:false}
        });
        Object.setPrototypeOf(a,parent);
        if (fill(a,2,9)!==42 || seen.join()!=='9' || Object.hasOwn(a,2)) throw 'inherited';
        try { fill(a,3,6); throw 'missing'; } catch(e){ if(!(e instanceof TypeError))throw e; }
        Object.setPrototypeOf(a,Array.prototype);
        fill(a,0,2); fill(a,1,3); fill(a,3,5);
        if (a.join()!=='2,3,,5,' || Object.keys(a).join()!=='0,1,3,4') throw 'fill';
        a.length=2;
        if (2 in a || 3 in a || a.join()!=='2,3') throw 'truncate';
        fill(a,35,8); fill(a,134,7);
        if (a.length!==135 || 34 in a || a[35]!==8 || a[134]!==7) throw 'sparse';
        """)
    #expect(result.kind == "return")
}

@Test func registerArrayIterationRestoresTheLiveCursorOnBailout() {
    JavaScriptRealm.runOnCommandLine { realm in
        realm.installTestShell(arguments:[],dollarVM:true,output:{_ in})
        let result = try? realm.evaluate("""
            'use strict';
            function reduce(list) {
                let sum=0;
                for (let item of list) { sum+=item.read(); sum|=0; }
                return sum;
            }
            function value() { return this.n; }
            const a={n:1,read:value}, b={n:2,read:value}, c={n:4,read:value};
            for (let i=0; i<100; ++i) if (reduce([a,b,c])!==7) throw 'warm';
            const log=[], items=[a,b];
            function mutate() {
                log.push('body'); items.push(c); gc();
                Object.defineProperty(items,1,{get(){log.push('get');return b;}});
                return 1;
            }
            items[0]={read:mutate};
            if (reduce(items)!==7 || log.join()!=='body,get') throw 'cursor';
            const proto=Object.getPrototypeOf([][Symbol.iterator]());
            const failed={read(){gc();throw 12;}};
            proto.return=function(){log.push(this.next().value.n);return {};};
            try { reduce([a,failed,c]); throw 'missed'; } catch(e){if(e!==12)throw e;}
            if (log.join()!=='body,get,4') throw 'close';
            const own=[a];
            own[Symbol.iterator]=function(){return [b,c][Symbol.iterator]();};
            if (reduce(own)!==6) throw 'custom';
            const sparse=[a,,c];
            Object.defineProperty(Array.prototype,1,{value:b,writable:true,configurable:true});
            if (reduce(sparse)!==7) throw 'hole';
            delete Array.prototype[1];
            """)
        #expect(result?.kind == "return")
    }
}

@Test func deferredVisitorPreservesEffectsBindingsAndExceptions() {
    JavaScriptRealm.runOnCommandLine { realm in
        realm.installTestShell(arguments:[],dollarVM:true,output:{_ in})
        let result = try? realm.evaluate("""
            'use strict';
            const seen=[];
            class List {
                constructor(){this.items=[1];}
                visit(i,fn,...extra){
                    let result=fn(this.items[i],...extra);
                    if(result) this.items[i]=result;
                }
            }
            const a=new List(), old=a.items;
            const forward=(v,o,k)=>o.receive(v,k);
            const obj={
                receive(v,k){
                    if(this!==obj) throw 'receiver';
                    seen.push(v,k);
                    if(k===5) {a.items=[19];gc();return 7;}
                    if(k===9) throw 42;
                    return false;
                }
            };
            for(let i=0;i<20;i++){
                try { if(a.visit(0,forward,obj,i)!==undefined)throw 'completion'; }
                catch(e){if(i!==9 || e!==42)throw e;}
            }
            if(old[0]!==1 || a.items[0]!==7 || seen.length!==40 || seen[12]!==7)throw 'binding';
            let n=0;
            Object.defineProperty(obj,'receive',{get(){++n;return (v,k)=>v+k;}});
            a.visit(0,forward,obj,3);
            if (a.items[0]!==10 || n!==1) throw 'lookup';
            const original=Array.prototype[Symbol.iterator];
            Array.prototype[Symbol.iterator]=function(){return original.call([obj,21]);};
            a.visit(0,forward,obj,1);
            Array.prototype[Symbol.iterator]=original;
            if (a.items[0]!==31 || n!==2) throw 'spread';
            """)
        #expect(result?.kind == "return")
    }
}

@Test func switchMemberLabelsTrackBindingsDescriptorsAndOrder() throws {
    let js = """
        'use strict';
        const tok = Symbol();
        let T = {a:tok,b:2,c:3,d:tok}, count = 0;
        function choose(v) {
            switch(v) {
            case T.a: return 1;
            default: return -1;
            case T.b: return 2;
            case T.c: return 3;
            case T.d: return 4;
            }
        }
        for (let i=0;i<100;i++) if (choose(tok)!==1 || choose(3)!==3 || choose(9)!==-1) throw 'order';
        T.a=7;
        if (choose(tok)!==4 || choose(7)!==1) throw 'write';
        delete T.a;
        if (choose(undefined)!==1) throw 'missing property';
        const proto={};
        Object.setPrototypeOf(T,proto);
        if (choose(undefined)!==1) throw 'missing inherited property';
        proto.a=tok;
        if (choose(tok)!==1 || choose(undefined)!==-1) throw 'inherit';
        proto.a=8;
        if (choose(tok)!==4 || choose(8)!==1) throw 'prototype write';
        T={a:1,b:tok,c:3,d:4};
        if (choose(tok)!==2) throw 'rebind';
        Object.defineProperty(T,'c',{get(){++count;throw tok}});
        if (choose(tok)!==2 || count) throw 'eager';
        try { choose(4); throw 'missing' } catch(e) { if (e!==tok || count!==1) throw e }
        T=new Proxy({a:1,b:2,c:3,d:4},{get(o,k){++count;return o[k]}});
        if (choose(3)!==3 || count!==4) throw 'proxy';
        """
    var parser = try Parser(Units(js.utf16))
    let fn = try #require(parser.parse().declarations.first { $0.name == "choose" })
    #expect(fn.body.code.contains { if case .dispatchSwitch = $0 { return true }; return false })
    #expect(try JavaScriptRealm().evaluate(js).kind == "return")
}

@Test func memberCachesPreserveShadowingAndBackingFieldOffsets() throws {
    let result = try JavaScriptRealm().evaluate("""
        'use strict';
        class Box {
            constructor(i) {
                if (i&1) this.a=-1;
                if (i&2) this.b=-2;
                this.x=i;
                if (i&4) this.c=-3;
            }
            get value(){return this.x}
            read(){return this.value}
        }
        class Other extends Box { read(){return this.x+7} }
        const boxes=Array.from({length:8},(_,i)=>new Box(i));
        function read(b){return b.read()+b.x}
        for (let n=0;n<100;++n) for (let i=0;i<8;++i)
            if (read(boxes[i])!==2*i) throw 'slot';
        Object.defineProperty(boxes[2],'value',{value:40});
        if (read(boxes[2])!==42 || read(new Other(2))!==11) throw 'shadow';
        Object.defineProperty(Box.prototype,'value',{get(){return this.x+1}});
        for (let i=0;i<8;++i) if (read(boxes[i])!==(i===2?42:2*i+1)) throw 'getter';
        Box.prototype.read=function(){return 9};
        for (let i=0;i<8;++i) if (read(boxes[i])!==i+9) throw 'method';
        """)
    #expect(result.kind == "return")
}

@Test func sharedFunctionCodeKeepsComputedNamesAndEnvironmentsSeparate() throws {
    let result = try JavaScriptRealm().evaluate("""
        function make(k,n) {
            const o = { [k]: () => ++n };
            class C { [k] = function() { return n } }
            return [o[k],new C()[k], function self(){return self}];
        }
        const a=make('first',1), b=make('second',10);
        if (a[0].name!=='first' || b[0].name!=='second' ||
            a[1].name!=='first' || b[1].name!=='second') throw 'name';
        if (a[0]()!==2 || b[0]()!==11 || a[1]()!==2 || b[1]()!==11) throw 'binding';
        if (a[2]()!==a[2] || b[2]()!==b[2] || a[2]===b[2]) throw 'identity';
        """)
    #expect(result.kind == "return")
}

@Test func indirectEvalSharesOnlyValidatedStandaloneBodies() throws {
    let cache = EvalDeclarationCache()
    func declaration(_ text: String) throws -> FunctionCode {
        var parser = try Parser(Units(text.utf16))
        return try #require(parser.parseIndirectEval(using:cache).declarations.first)
    }
    let a = try declaration("function aa(x){return x+1}")
    let b = try declaration("function bb(x){return x+1}")
    #expect(a !== b && a.executable === b.executable)
    #expect(String(decoding:b.source,as:UTF16.self) == "function bb(x){return x+1}")
    let c = try declaration("function cc(x){return x+2}")
    #expect(b.executable !== c.executable)
    let d = try declaration("function dd(x){return x+1};")
    #expect(b.executable !== d.executable)
    let t = try declaration("function tt(x){return ()=>x`value`}")
    let u = try declaration("function uu(x){return ()=>x`value`}")
    #expect(t.executable !== u.executable)
}

@Test func indirectEvalKeepsNamesBindingsAndTemplateSitesFresh() throws {
    let result = try JavaScriptRealm().evaluate("""
        const indirect=eval, pad=" ".repeat(5000);
        function define(name, body){indirect("function "+name+"(){"+pad+body+"}")}
        define("aaaa","return ()=>aaaa");
        const old=aaaa;
        define("bbbb","return ()=>aaaa");
        if(old===bbbb || old.prototype===bbbb.prototype || bbbb.name!=="bbbb" ||
           !bbbb.toString().startsWith("function bbbb") || bbbb()()!==old) throw "name";
        define("aaaa","return ()=>aaaa");
        if(old===aaaa || old()()!==aaaa || bbbb()()!==aaaa) throw "capture";
        define("cccc","'use strict';return 2");
        try {define("eval","'use strict';return 2");throw "accepted"} catch(e){if(!(e instanceof SyntaxError))throw e}
        define("dddd","return (x=>x)`x`");
        define("eeee","return (x=>x)`x`");
        if(dddd()!==dddd() || dddd()===eeee()) throw "template";
        define("ffff","return 1");
        define("gggg","return 2");
        if(ffff()!==1 || gggg()!==2)throw "source";
        """)
    #expect(result.kind == "return")
}

@Test func evalSourceSpansCompareUTF16AcrossRopeBoundaries() {
    let first = Units([0xD800,1,2,3,4,5]).repeated(to:6000)
    let second = Units(Array(first))
    #expect(first.matches(second,in:1..<first.count))
    let split = second.sliced(0..<1001) + second.sliced(1001..<second.count)
    #expect(split.matches(first,in:997..<5999))
    var changed = split
    changed[5000] = 0xDFFF
    #expect(!changed.matches(first,in:4..<first.count))
    #expect(changed.matches(first,in:5001..<first.count))
    #expect(!changed.matches(first,in:0..<(first.count+1)))
}

@Test func generatorRegisterLoopKeepsSuspensionAndAbruptCompletions() throws {
    let source = """
        "use strict";
        function* scan(state, map, emit) {
            let total = 0;
            while (state.i != null) {
                let item = map.get(state.i++);
                if (item == null) continue;
                total += item;
                if (total > 10) return total;
                yield* emit(total);
            }
            return total;
        }
        """
    var parser = try Parser(Units(source.utf16))
    let fn = try #require(parser.parse().declarations.first)
    #expect(fn.body.generatorLoopEligible)
    #expect(RegisterFunction(fn,generatorLoop:true) != nil)
    let result = try JavaScriptRealm().evaluate(source + """
        const state = {i:0}, map = new Map([[3,4],[9,8]]);
        const it = scan(state,map,x=>[x]);
        if(state.i !== 0 || it.next().value !== 4 || state.i !== 4) throw "start";
        let reads = 0, writes = 0, n = 4;
        Object.defineProperty(state,"i",{get(){ ++reads; return n },set(v){ ++writes; n=v }});
        const end = it.next();
        if(!end.done || end.value !== 12 || reads !== 12 || writes !== 6 || n !== 10) throw "update";
        const frozen = Object.freeze({i:1});
        try { scan(frozen,map).next(); throw "write" } catch(e) { if(!(e instanceof TypeError)) throw e }
        const other = scan({i:0},map,x=>[x]);
        other.next();
        map.get = function(k){ if (k===6) throw k; return undefined };
        try { other.next(); throw "method" } catch(e) { if(e!==6) throw e }
        if(!other.next().done) throw "closed";
        """)
    #expect(result.kind == "return")
}

@Test func generatorLoopRetainsLexicalBindingsAndMapBrands() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        function* closures() {
            let i=0;
            while(i<8) { let j=i++; yield ()=>j }
        }
        const a=[...closures()];
        if(a[1]()!==1 || a[7]()!==7) throw "captured";
        function* tdz() {
            let i=0;
            while(i++<4) { if(i===3) yield local; let local=Math.abs(i); if(i===2)continue; yield local }
        }
        let t=tdz();
        if(t.next().value!==1) throw "first";
        try {t.next();throw "TDZ"} catch(e){ if(!(e instanceof ReferenceError))throw e }
        function probe(map,k) {return map.has(k) && map.get(k)}
        const map = new Map([[NaN,1],[0,2]]);
        for(let i=0;i<40;++i) if(probe(map,NaN)!==1 || probe(map,-0)!==2)throw "key";
        try { probe({has:Map.prototype.has},0);throw "brand" } catch(e){ if(!(e instanceof TypeError))throw e }
        """)
    #expect(result.kind == "return")
}

@Test func mapPreservesHolesAndRechecksElementDescriptorsAfterCallbacks() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        let hits=0;
        const a=[1,2,3,4];
        const b=a.map((x,i)=>{
            if (i===0) {
                delete a[1];
                Object.defineProperty(a,"2",{get(){ ++hits; return 9 }});
                a.push(5);
            }
            return x+1;
        });
        if(hits!==1 || b.length!==4 || 1 in b || b.join()!=="2,,10,5")throw "mutation";
        const sparse=Array(90);
        sparse[65]=1;
        const c=sparse.map(x=>x+1);
        if(c.length!==90 || c[65]!==2 || Object.keys(c).join()!=="65")throw "sparse";
        const frozen=Object.freeze([1,2]);
        const d=frozen.map(x=>x);
        if(!Object.isExtensible(d) || d.join()!=="1,2")throw "frozen";
        """)
    #expect(result.kind == "return")
}

@Test func mapGuardsSpeciesAndConstructorBeforeAllocatingResults() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        let hits="";
        const a=[1,2];
        for(let i=0;i<12;i++)a.map(x=>x);
        function Out(n){ hits+="o"+n; this.size=n }
        Object.defineProperty(Array,Symbol.species,{configurable:true,get(){hits+="s";return Out}});
        const r=a.map(x=>x+1);
        if(!(r instanceof Out) || r.size!==2 || r[1]!==3 || hits!=="so2")throw "species";
        Object.defineProperty(a,"constructor",{get(){hits+="g"; a[0]=7;return Array}});
        const q=a.map(x=>x);
        if(q[0]!==7 || hits!=="so2gso2")throw "constructor";
        const proxy=new Proxy([3],{get(t,k){hits+=":"+String(k);return t[k]}});
        const v=Array.prototype.map.call(proxy,x=>2*x);
        if(v[0]!==6 || !hits.endsWith(":length:constructorso1:0"))throw "proxy";
        """)
    #expect(result.kind == "return")
}

@Test func shellHeapBudgetsAreBoundedPerRealmAndEnforcedAfterCollection() throws {
    let embedded = JavaScriptRealm(), mini = JavaScriptRealm(), full = JavaScriptRealm()
    mini.installTestShell(arguments:[], compact:true, output:{ _ in })
    full.installTestShell(arguments:[], output:{ _ in })
    #expect(embedded.heap.maximumLiveObjects == 250_000)
    #expect(mini.heap.maximumLiveObjects == embedded.heap.maximumLiveObjects)
    #expect(full.heap.maximumLiveObjects == 1_000_000)
    #expect(mini.shellFeatures.compact && !full.shellFeatures.compact)
    full.heap.maximumLiveObjects = full.heap.liveCount + 16
    let limited = try full.evaluate("let keep=[];for(let i=0;i<1024;i++){keep.push({i})}")
    #expect(limited.kind == "limit")
    #expect(embedded.heap.maximumLiveObjects == 250_000)
}

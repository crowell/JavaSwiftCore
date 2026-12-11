import Testing
@testable import Interpreter

@Test func registerWindowsKeepNumericBitsAndSpilledValuesDistinct() throws {
    var bank = RegisterBank()
    let bits: [UInt64] = [0, 1 << 63, 0x7ff0_0000_0000_0000, 0xfff0_0000_0000_0000,
                          0x7ff8_0000_0000_0001, 0xfff8_0000_0000_0000, 0xfff9_0000_0000_0001,
                          0xfffa_0000_0000_0000, UInt64.max]
    let values: [Value] = [.undefined, .null, .bool(true), .bool(false), .object(0), .object(1 << 48),
                           .string([65,0xd800]), .constructor("Array",17), .symbol(.wellKnown("iterator"))]
    let n = bits.count + values.count
    bank.open(at:0,size:n)
    for (i, pattern) in bits.enumerated() { bank[i] = .number(Double(bitPattern:pattern)) }
    for (i, v) in values.enumerated() { bank[i + bits.count] = v }
    bank.open(at:n,size:256)
    for i in 0..<n { bank.pass(from:i,to:i) }
    for (i, pattern) in bits.enumerated() {
        guard case .number(let v) = bank[i] else { Issue.record("Number decoded as a tag"); return }
        #expect(v.bitPattern == pattern)
    }
    for (i, v) in values.enumerated() { #expect(bank[i + bits.count]?.same(v) == true) }
    bank[0] = .null
    bank.base = 0
    #expect(bank[0]?.same(.number(0)) == true)
    bank.reset()
    bank.open(at:0,size:n*2)
    for i in 0..<(n*2) { #expect(bank[i] == nil) }
}

@Test func registerChainResumesAfterEffectsAndRebinding() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        function leaf(o, i) { o.hits++; return o.x + i; }
        function tail(o, i) { return o.leaf(o, i); }
        function middle(o, i) { return i * 7 + o.tail(o, i); }
        function run(o, i) { return o.middle(o, i) + o.hits; }
        let o = { hits: 0, x: 2, leaf, tail, middle };
        for (let i=0; i<50; ++i) if (run(o, i) !== 9*i+3) throw "warmup";
        let reads = 0;
        Object.defineProperty(o, "x", { get() {
            ++reads;
            if (reads === 2) throw 17;
            return o.hits;
        }});
        if (run(o, 50) !== 502) throw "prefix";
        try { run(o, 51); throw "missing throw"; } catch (e) { if (e !== 17) throw e; }
        if (reads !== 2 || o.hits !== 52) throw "replay";
        o.leaf = (obj, i) => obj.hits + i;
        if (run(o, 1) !== 112 || reads !== 2) throw "stale call target";
        """)
    #expect(result.kind == "return")
}

@Test func delegatedReturnHonorsIteratorProtocolChanges() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        function* leaf(o, i) { o.calls++; return o.factor * i; }
        function* loop(o, count) {
            let i=0, sum=0;
            while (i<count) {
                let value = yield* o.leaf(o, ++i);
                sum += value;
            }
            return sum;
        }
        let o = {leaf, factor: 2, calls: 0};
        for (let j=0; j<10; ++j) {
            let r = loop(o, 30).next();
            if (!r.done || r.value !== 930) throw "normal";
        }
        let next = leaf.prototype.next, seen = 0;
        leaf.prototype.next = function (...args) { ++seen; return next.apply(this, args); };
        if (loop(o, 20).next().value !== 420 || seen !== 20 || o.calls !== 320) throw "next";
        delete leaf.prototype.next;
        Object.defineProperty(leaf.prototype, Symbol.iterator, {
            get() { ++seen; return function () { return {next() { return {done:true,value:4}; }}; }; }
        });
        if (loop(o, 10).next().value !== 40 || seen !== 30 || o.calls !== 320) throw "iterator";
        """)
    #expect(result.kind == "return")
}

@Test func registerBuiltinGuardsPreserveObservableCalls() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        function fold(s, m, k, x) {
            if (!m.has(k)) return -1;
            if (s.toLowerCase() !== m.get(k)) return -2;
            return Math.sign(Math.floor(x));
        }
        let key = {}, wm = new WeakMap([[key, "abc"]]);
        for (let i=0; i<50; ++i) if (!Object.is(fold("ABC", wm, key, -0), -0)) throw "zero";
        wm.set(key, "é");
        if (fold("É", wm, key, -1) !== -1 || fold("É", wm, key, 2) !== 1) throw "unicode";
        let seen=0;
        wm.has = function(k) { ++seen; return false; };
        if (fold("É", wm, key, 2) !== -1 || seen !== 1) throw "replacement";
        function empty(a) { return a.map(x => x+1); }
        for (let i=0; i<30; ++i) if (empty([]).length) throw "empty";
        let a = [];
        Object.defineProperty(a, "constructor", { get() { a.push(9); ++seen; return Array; }});
        if (empty(a).length || a.length !== 1 || seen !== 2) throw "species";
        if (empty([3])[0] !== 4) throw "nonempty";
        """)
    #expect(result.kind == "return")
}

@Test func argumentExitOnlySkipsTheProvenPath() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        class Checks {
            validate(flag, obj) { if (!flag) obj.errors++; }
            pick(flag) { if (!!flag) return 3; return 4; }
            run(flag, obj) {
                this.validate(flag, obj);
                return this.pick(flag);
            }
        }
        const checks = new Checks(), counters = {errors:0};
        for (let i=0; i<80; ++i) {
            const flag = i%2 ? {} : null;
            if (checks.run(flag, counters) !== (flag ? 3 : 4)) throw "branch";
        }
        if (counters.errors !== 40) throw "skipped effect";
        let n=0;
        try { checks.run(false, {get errors(){ ++n; throw 17; }}); throw "missed"; }
        catch(e) { if (e !== 17 || n !== 1) throw "abrupt"; }
        """)
    #expect(result.kind == "return")
}

@Test func registerMapChecksEachMethodAndNeverReplaysSideEffects() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        function project(items, extra) { return items.map(item => item.read(extra)); }
        function invoke(o, v) { return o.project(o.items, v); }
        const a = {n:2, read(v){ return this.n+v; }}, b = {n:5, read:a.read};
        let o = {project, items:[a,b]};
        for (let j=0; j<25; j++) {
            const values = invoke(o, j);
            if (values[0] !== 2+j || values[1] !== 5+j) throw "values";
        }
        let seen=0;
        Object.defineProperty(b, "read", {get(){ seen++; return function(v){ return v*3; }; }});
        if (invoke(o, 7)[1] !== 21 || seen !== 1) throw "getter";
        a.read = function(v){ this.n++; o.items[1]=a; return this.n; };
        if (invoke(o, 5).join() !== "3,4" || seen !== 1 || a.n !== 4) throw "source mutation";
        a.read = function(){ a.n++; throw 23; };
        try { invoke(o, 0); throw "no throw"; } catch(e) { if (e !== 23 || a.n !== 5) throw e; }
        """)
    #expect(result.kind == "return")
}

@Test func cachedRegisterWritesRecheckDescriptorsAndPropertyKeys() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        function update(o, key) { let old = o[key]++; return old + o[key]; }
        function store(o, key, value) { o[key] = value; return o[key]; }
        const obj = {a:1, b:100};
        for (let i=0; i<30; ++i) {
            if (update(obj, "a") !== 2*i+3 || store(obj, "b", i) !== i) throw "warmup";
        }
        if (update(obj,"b") !== 59 || store(obj,"a",7) !== 7) throw "wrong offset";
        Object.defineProperty(obj, "b", {writable:false});
        for (const f of [update, store]) {
            try { f(obj,"b",2); throw "read only"; } catch (e) { if (!(e instanceof TypeError)) throw e; }
        }
        if (obj.b !== 30) throw "descriptor";
        """)
    #expect(result.kind == "return")
}

@Test func intrinsicMethodLinksInvalidateOnPrototypeAndReceiverChanges() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        function lookup(m, a) { return m.get(a.length); }
        let map = new Map([[0,12],[1,17]]), a = [];
        for (let i=0; i<30; i++) if (lookup(map,a) !== 12) throw "warmup";
        a.push(9);
        if (lookup(map,a) !== 17) throw "array length";
        let original = Map.prototype.get;
        Map.prototype.get = function(n) { return n+30; };
        if (lookup(map,a) !== 31) throw "prototype";
        map.get = function(n){return n+80};
        if (lookup(map,a) !== 81) throw "own";
        delete map.get;
        Map.prototype.get = original;
        a.length = 0;
        if (lookup(map,a) !== 12) throw "restored";
        let observed = 0;
        let proxy = new Proxy(a,{get(t,k) { ++observed; return 1; }});
        if (lookup(map,proxy) !== 17 || observed !== 1) throw "proxy";
        """)
    #expect(result.kind == "return")
}

@Test func deferredLastArrowIsMaterializedAtTheFirstObservableUse() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        const seen = [];
        let calls = 0, saved;
        class Box {
            constructor(value) { this.bits = [value]; }
            visit(index, f, ...tail) {
                let answer = f(this.bits[index], ...tail);
                if (answer) this.bits[index] = answer;
            }
            each(f) { this.visit(0, f, 15); }
            apply(mode, f) { this.each((item, n) => item.test(mode, n, f)); }
        }
        class Item {
            constructor(enabled) { this.enabled = enabled; }
            test(mode, n, f) { return mode.test(this, n, f); }
        }
        class Mode {
            static test(item, n, f) {
                if (!item.enabled) return;
                seen.push(f);
                return f(n);
            }
        }
        function probe(box, a) {
            box.apply(Mode, n => { saved = a + n; ++calls; });
            return a;
        }
        let value = new Item(true), box = new Box(value);
        probe(box, 1);
        value.enabled = false;
        for (let i=0; i<300; ++i) if (probe(box, i) !== i) throw "bad return";
        if (calls !== 1 || saved !== 16) throw "unwanted call";
        value.enabled = true;
        probe(box, 30);
        if (saved !== 45 || calls !== 2 || seen[0] === seen[1]) throw "identity";
        seen[0](2);
        if (saved !== 3 || calls !== 3) throw "wrong parent";
        Mode.test = (item, n, f) => f(n+1);
        probe(box, 8);
        if (saved !== 24 || calls !== 4) throw "target replacement";
        Object.defineProperty(value, "enabled", { get() { ++calls; throw 91; } });
        Mode.test = class { static check(item, n, f) {
            if (!item.enabled) return;
            return f(n);
        }}.check;
        try { probe(box, 17); throw "did not throw"; } catch (e) { if (e !== 91) throw e; }
        if (calls !== 5) throw "replayed getter";
        """)
    #expect(result.kind == "return")
}

@Test func registerTypeQueriesPreserveUnresolvedNamesAndLexicalBindings() throws {
    let result = try JavaScriptRealm().evaluate("""
        function kind(x) { var result = typeof x; return result; }
        function captured() { return typeof input; }
        function nested(x) { return kind(x) + "/" + captured(); }
        function absent() { return typeof missingTypeQuery; }
        function lexical() { return typeof shadow; let shadow = 1; }
        function viaEval(x) { eval("var shadow = x"); return typeof shadow; }
        const revoked = Proxy.revocable(function(){}, {});
        revoked.revoke();
        let input = {};
        let values = [undefined, null, false, -0, "", Symbol(), 17n, {}, Date, revoked.proxy, Function.prototype];
        let names = ["undefined","object","boolean","number","string","symbol","bigint","object","function","function","function"];
        for (let n=0; n<60; ++n) {
            let i = n % values.length;
            input = values[i];
            if (nested(input) !== names[i]+"/"+names[i]) throw "wrong type";
            if (absent() !== "undefined") throw "unresolved";
            try { lexical(); throw "missing TDZ"; } catch(e) { if (!(e instanceof ReferenceError)) throw e; }
        }
        let count = 0;
        Object.defineProperty(globalThis, "missingTypeQuery", {get() { ++count; return 1; }});
        if (absent() !== "number" || count !== 1 || viaEval(null) !== "object") throw "dynamic";
        """)
    #expect(result.kind == "return")
}

@Test func registerPropertyTablesHonorDescriptorsAndStringKeys() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        function store(o, key, value) { o[key] = value; return o[key]; }
        function read(o, key) { return o[key]; }
        let o = {gone:1, x:1};
        delete o.gone;
        for (let i=0; i<100; ++i) if (store(o, "x", i) !== i) throw "ordinary";
        let seen = [];
        const proto = {set y(v) {seen.push(v)}, get y() {seen.push(8);return 9}};
        Object.setPrototypeOf(o, proto);
        if (store(o, "y", 7) !== 9 || seen.join() !== "7,8") throw "accessor";
        Object.defineProperty(o, "x", {writable:false});
        try { store(o, "x", 11); throw "not read only"; } catch(e) { if (!(e instanceof TypeError)) throw e; }
        let count = 0;
        const p = new Proxy(o, { get(t,k) { ++count;return t[k]; } });
        if (read(p, "x") !== 99 || count !== 1) throw "proxy";
        if (read(new Uint16Array([33]), "0") !== 33 || read([73], "0") !== 73) throw "index";
        const key = {toString() {++count;return "x";}};
        if (read(o, key) !== 99 || count !== 2) throw "key";
        const s = {};
        if (store(s, "__proto__", proto) !== proto || Object.getPrototypeOf(s) !== proto) throw "proto";
        """)
    #expect(result.kind == "return")
}

@Test func registerArgumentCountsFollowTheActiveWindow() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        function measure(o, value) {
            const before = arguments.length;
            const k = o.value;
            return 10 * before + arguments.length + k;
        }
        function middle(o) { return arguments.length + measure(o,2,3,4); }
        function outer(o,a) { return arguments.length + middle(o) + measure(o); }
        const o={ value:1 };
        for (let i=0; i<100; ++i) if (outer(o,0) !== 60) throw "wrong window";
        let reads = 0;
        Object.defineProperty(o,"value",{get(){++reads;return 4;}});
        if (outer(o,0) !== 66 || reads !== 2) throw "resume";
        function alias(a) { arguments.length = 12; return arguments.length; }
        if (alias(1) !== 12) throw "writable length";
        """)
    #expect(result.kind == "return")
}

@Test func guardedReadsDistinguishAbsenceAndFallBackBeforeEffects() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        const key = Symbol(), proto = {x:undefined, [key]:7};
        const o = Object.create(proto);
        function read(o,k) { return Reflect.has(o,k) ? Reflect.get(o,k) : "absent"; }
        function search(a,v) { return a.indexOf(v); }
        function attribute(o,k) { return o.missing || o[k]; }
        for (let i=0;i<100;++i) {
            if (read(o,"x") !== undefined || read(o,"y") !== "absent" || read(o,key) !== 7) throw "get";
            if (attribute(o,"y") !== undefined || search([0,NaN],-0) !== 0 || search([NaN],NaN) !== -1) throw "key";
        }
        let log=[];
        Object.defineProperty(proto,"missing",{get(){ log.push("getter"); return 9; }});
        if (attribute(o,"y") !== 9 || read(o,"missing") !== 9) throw "changed prototype";
        const p = new Proxy(o,{has(t,k){ log.push("has");return true; },get(t,k){log.push("get");return 3;}});
        if (read(p,"z") !== 3) throw "proxy";
        const a = [0,,2];
        Object.setPrototypeOf(a, {__proto__:Array.prototype,get 1(){log.push("hole");return 2;}});
        if (search(a,2)!==1 || search(a,0)!==0) throw "hole";
        a.indexOf = () => 41;
        if (search(a,1)!==41 || log.join()!=="getter,getter,has,get,hole") throw "side effects";
        """)
    #expect(result.kind == "return")
}

@Test func registerIntrinsicMethodsRespectOverridesAndTagEffects() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        const tag=Object.prototype.toString, own=Object.prototype.hasOwnProperty;
        function getTag(value){return tag.call(value)}
        function check(o,k){return own.call(o,k)}
        const a = {key:undefined}, proto = {};
        const child = Object.create(proto);
        for(let i=0;i<100;++i) {
            if(!check(a,'key') || check(child,'key') || getTag(child)!=='[object Object]' ||
               getTag([])!=='[object Array]') throw 'ordinary';
        }
        let log = [];
        Object.defineProperty(proto,Symbol.toStringTag,{get(){log.push('tag');return 'custom'}});
        if(getTag(child)!=='[object custom]' || log.join()!=='tag') throw 'tag';
        const p=new Proxy(a,{getOwnPropertyDescriptor(t,k){log.push('desc');return undefined;}});
        if(check(p,'key') || log.join()!=='tag,desc') throw 'desc';
        Object.defineProperty(own,'call',{configurable:true,get(){log.push('custom');return function(){return 42}}});
        if(check(a,'key')!==42 || log.join()!=='tag,desc,custom') throw 'call';
        delete own.call;
        if(check(a,'key')!==true) throw 'restore';
        const revoked=Proxy.revocable({},{}); revoked.revoke();
        try { getTag(revoked.proxy);throw 'revocation'; } catch(e){ if(!(e instanceof TypeError)) throw e; }
        """)
    #expect(result.kind == "return")
}

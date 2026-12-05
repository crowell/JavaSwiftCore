from pathlib import Path
import os
import pty
import select
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class JSCTestShell(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.shell = Path(os.environ.get("SWIFTJS_JSC", ROOT / ".build/debug/swiftjs-jsc"))
        if not cls.shell.is_file():
            if "SWIFTJS_JSC" in os.environ:
                raise FileNotFoundError(cls.shell)
            subprocess.run(["swift", "build", "--product", "swiftjs-jsc"], cwd=ROOT, check=True)

    def run_shell(self, *args, input=None, timeout=10):
        return subprocess.run([self.shell, *args], input=input, text=True, capture_output=True, timeout=timeout)

    def test_interactive_shell_formats_values_and_keeps_state(self):
        run = self.run_shell(input="""\
const twice = x => x * 2;
[1, 2, 3].map(twice)
"hello"
["hello", null, undefined, [6, 7]]
42n
Symbol("description")
({toString() { return "object text"; }})
let count = 0; Promise.resolve().then(() => print(++count)); 99
count
throw new TypeError("example")
count
""")
        self.assertEqual((run.returncode, run.stdout, run.stderr), (
            0, 'undefined\n[2,4,6]\n"hello"\n[hello,,,6,7]\n42n\n\nobject text\n'
            '99\n1\n1\nException: TypeError: example\n1\nundefined\n\n', ""))

    def test_interactive_flag_reuses_preloaded_realm_and_submits_multiline_input(self):
        run = self.run_shell("-i", "-e", "const offset = 2", input="""\
function add(value) {
  return value + offset;
}
add(4)
let observed = add(1)
const observed = add(2)
observed = add(3)
let broken = )
observed
quit()
print("after quit")
""")
        self.assertEqual((run.returncode, run.stdout, run.stderr), (
            0, "undefined\n6\nundefined\nundefined\n5\nUnexpected token ')':1\n5\n", ""))

    def test_interactive_eof_reports_an_incomplete_script(self):
        run = self.run_shell(input="let answer =\n")
        self.assertEqual((run.returncode, run.stdout, run.stderr), (
            0, "Exception: SyntaxError: Unexpected end of script\n\n", ""))

    def test_interactive_terminal_prompts_and_ctrl_d(self):
        master, terminal = pty.openpty()
        try:
            with subprocess.Popen([self.shell], stdin=terminal, stdout=subprocess.PIPE) as process:
                def expect_output(expected):
                    descriptor = process.stdout.fileno()
                    received = b""
                    while len(received) < len(expected):
                        self.assertTrue(select.select([descriptor], [], [], 5)[0], received)
                        chunk = os.read(descriptor, len(expected) - len(received))
                        self.assertTrue(chunk, received)
                        received += chunk
                    self.assertEqual(received, expected)

                try:
                    expect_output(b">>> ")
                    os.write(master, b"[1,2,\n")
                    expect_output(b"... ")
                    os.write(master, b"3]\n")
                    expect_output(b"[1,2,3]\n>>> ")
                    os.write(master, b"\x04")
                    self.assertEqual(process.wait(timeout=5), 0)
                    self.assertEqual(process.stdout.read(), b"undefined\n\n")
                finally:
                    if process.poll() is None:
                        process.kill()
        finally:
            os.close(terminal)
            os.close(master)

    def test_collection_during_a_promise_job_keeps_current_and_queued_values(self):
        run = self.run_shell("--watchdog=0", "-e", """
            let release;
            const later = new Promise(resolve => { release = resolve; });
            Promise.all([{label: "aggregate"}, later]).then(values => print(values[0].label));
            Promise.resolve({ label: "current" }).then(value => {
                const saved = { label: "queued" };
                Promise.resolve().then(() => print(saved.label, value.label));
                loadString("let i = 0; while (i++ < 140000) { const item = {index: i}; item.get = () => item; }");
                print(value.label);
                release();
            });
        """, timeout=30)
        self.assertEqual((run.returncode, run.stdout, run.stderr), (0, "current\nqueued current\naggregate\n", ""))

    def test_shell_data_reads_support_inputs_larger_than_the_script_limit(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "large.js"
            source.write_bytes(b" " * (9 * 1048576))
            run = self.run_shell("-e", "print(readFile(arguments[0]).length)", "--", source)
            self.assertEqual((run.returncode, run.stdout, run.stderr), (0, "9437184\n", ""))
            self.assertEqual(self.run_shell(source).returncode, 2)

    def test_regex_split_terminal_match_and_species_observability(self):
        run = self.run_shell("-e", """
            const r = /$/; r.lastIndex = 8;
            /seed/.test("seed");
            print(JSON.stringify("abc".split(r)),RegExp.leftContext,r.lastIndex);
            class Trace extends RegExp {
                exec(input) { seen.push(this.lastIndex); return super.exec(input) }
            }
            let seen = [];
            print(JSON.stringify("baac".split(new Trace("(a)"))),seen.join(","));
        """)
        self.assertEqual((run.returncode,run.stdout),(0,'["abc"] abc 8\n["b","a","","a","c"] 0,1,2,3\n'))

    def test_regex_long_input_preserves_utf16_indices(self):
        run = self.run_shell("-e", r"""
            const text = "q".repeat(8192) + "\uD83D\uDE00\uD800!";
            const legacy = /(?<=q)(.)(.)(?=\uD800)/dy;
            const unicode = /(?<=q)(.)(?=\uD800)/duy;
            legacy.lastIndex = unicode.lastIndex = 8192;
            for (const pattern of [legacy, unicode]) {
                const match = pattern.exec(text);
                print(JSON.stringify(match.indices), pattern.lastIndex);
            }
        """)
        self.assertEqual((run.returncode, run.stdout, run.stderr), (
            0, "[[8192,8194],[8192,8193],[8193,8194]] 8194\n[[8192,8194],[8192,8194]] 8194\n", ""))

    def test_shell_random_seed_is_per_realm(self):
        run = self.run_shell("-e", """
            const g = $262.createRealm().global;
            setRandomSeed(153895); g.setRandomSeed(153895);
            print(getRandomSeed(), Math.random(), g.Math.random());
            g.setRandomSeed(0); print(g.getRandomSeed(),getRandomSeed(),Math.random());
        """)
        self.assertEqual((run.returncode,run.stdout),(0,
            "153895 0.00014332513352899312 0.00014332513352899312\n0 153895 0.30483089121446616\n"))

    def test_preferred_locale_and_icu_tag_canonicalization(self):
        run = self.run_shell("--useDollarVM=true", "-e", """
            $vm.setUserPreferredLanguages(["tr"]);
            const before=new Intl.NumberFormat();
            try { $vm.setUserPreferredLanguages(["fr",{toString(){throw 1}}]); } catch {}
            print(before.resolvedOptions().locale,"I".toLocaleLowerCase());
            $vm.setUserPreferredLanguages(["fr"]);
            print(new Intl.NumberFormat().resolvedOptions().locale,before.resolvedOptions().locale);
            print(Intl.getCanonicalLocales(["heb","iw","cmn","sh","en-SU","en-t-iw","zh-guoyu"]).join());
        """)
        self.assertEqual((run.returncode,run.stdout),(0,"tr-TR ı\nfr-FR tr-TR\nhe,cmn,sh,en-SU,en-t-iw\n"))

    def test_string_replace_uses_the_original_matcher_and_callback_order(self):
        run = self.run_shell("-e", """
            const rx = /(?<first>a)/y; rx.lastIndex = 1;
            print("aba".replace(rx,"<$<first>>"),rx.lastIndex);
            print(rx[Symbol.replace]("aba","X"),rx.lastIndex);
            for (const size of [20,4096]) {
                const input = "ab" + "z".repeat(size-2), markers = [], r = /([ab])/g;
                input.replaceAll(r, (s, group) => {
                    markers.push(RegExp.$1); r.lastIndex = 13; /(w)/.exec("w"); return group;
                });
                print(markers.join(),r.lastIndex);
            }
            const changed = /a/y; changed.lastIndex = 1;
            print("aba".replace(changed,{toString(){changed.compile("a","g");changed.exec=()=>null;return "X"}}));
            RegExp.prototype.exec = RegExp.prototype.exec;
            const after = /a/y; after.lastIndex = 1; print("aba".replace(after,"X"),after.lastIndex);
        """)
        self.assertEqual((run.returncode,run.stdout),(0,"<a>ba 1\naba 0\na,b 13\nb,w 13\nXbX\naba 0\n"))

    def test_slice_species_and_shared_view_constructor(self):
        run = self.run_shell("-e", """
            const buffer = new ArrayBuffer(8), a = new Uint8Array(buffer);
            a.set([1,2,3,4,5,6]);
            a.constructor = {[Symbol.species]:function(n){return new Uint8ClampedArray(buffer,2,n)}};
            print(a.slice(0,4).join(),a.join());
            const f = $262.createRealm().global;
            for (const C of [ArrayBuffer,SharedArrayBuffer]) {
                const F=f[C.name], x=new F(12);
                print(C.prototype.slice.call(x,2).constructor===C,x.slice(2).constructor===F);
                x.constructor = {[Symbol.species]:F};
                print(C.prototype.slice.call(x,2).constructor===F);
            }
            try { new Int8Array(new SharedArrayBuffer(3,{maxByteLength:9}),4) } catch(e) { print(e.message) }
        """)
        self.assertEqual((run.returncode,run.stdout),(0,"1,2,3,4 1,2,1,2,3,4,0,0\ntrue true\ntrue\ntrue true\ntrue\nbyteOffset exceeds source ArrayBuffer byteLength\n"))

    def test_private_fields_methods_and_revoked_reviver_inputs(self):
        run = self.run_shell("-e", """
            class C {
                #field; get #getter() {} static #method() {}
                static check(obj,body){try{return eval(body)}catch(e){return String(e)}}
            }
            print(C.check({},"obj.#field"),C.check(2,"#field in obj"));
            print(C.check(null,"obj.#method"),C.check(new C,"obj.#getter = 2"));
            try {JSON.parse("[1,2]",function(key,value){if(key==="0"){let x=Proxy.revocable({},{});x.revoke();this[1]=x.proxy}return value})}
            catch(e){print(String(e))}
        """)
        self.assertEqual((run.returncode,run.stdout),(0,
            "TypeError: Cannot access invalid private field (evaluating 'obj.#field') TypeError: 2 is not an Object.\n"
            "TypeError: Cannot access static private method or accessor TypeError: Trying to access an undefined private setter\n"
            "TypeError: Array.isArray cannot be called on a Proxy that has been revoked\n"))

    def test_proxy_uses_its_own_realm_for_trap_arguments(self):
        run = self.run_shell("-e", """
            const other=$262.createRealm().global;
            const p=new other.Proxy(function(){},{apply(o,receiver,args){return args},construct(o,args){return args}});
            print(p(1,2).constructor===other.Array,(new p(3,4)).constructor===other.Array);
            const v=other.Proxy.revocable(function(){},{});v.revoke();
            try{v.proxy()}catch(e){print(e.constructor===other.TypeError)}
            try{new v.proxy()}catch(e){print(e.constructor===TypeError)}
        """)
        self.assertEqual((run.returncode,run.stdout),(0,"true true\ntrue\ntrue\n"))

    def test_compact_currency_and_named_currency_fraction_parts(self):
        run = self.run_shell("-e", """
            const nf=new Intl.NumberFormat("en-US",{style:"currency",currency:"USD",maximumFractionDigits:2,notation:"compact",compactDisplay:"long"});
            print(nf.format(97896),nf.formatToParts(97896).map(p=>p.type).join());
            const f=new Intl.NumberFormat("pt-BR-u-nu-fullwide",{style:"currency",currency:"USD",minimumFractionDigits:3,currencyDisplay:"name"});
            const parts=f.formatToParts(21069933563725.1);
            print(parts.filter(p=>p.type==="group").length,parts.find(p=>p.type==="decimal").value,parts.find(p=>p.type==="fraction").value);
        """)
        self.assertEqual((run.returncode,run.stdout),(0,"$97.9K currency,integer,decimal,fraction,compact\n4 , １００\n"))

    def test_realms_strict_files_and_arguments(self):
        with tempfile.TemporaryDirectory() as tmp:
            prelude = Path(tmp) / "prelude.js"
            script = Path(tmp) / "test.js"
            prelude.write_text("let x = 40; var inc = () => ++x;", encoding="utf-8")
            script.write_text("inc(); print(inc(), arguments[0]); accidentalGlobal = 1;", encoding="utf-8")
            run = self.run_shell("--exception=ReferenceError", prelude, f"--strict-file={script}", "--", "shared")
        self.assertEqual((run.returncode, run.stdout), (0, "42 shared\n"))

    def test_expected_error_belongs_to_the_test(self):
        self.assertEqual(self.run_shell("--exception=TypeError", "-e", "null.x").returncode, 0)
        prelude = self.run_shell("--exception=TypeError", "-e", "null.x", "-e", "1")
        self.assertNotEqual(prelude.returncode, 0)
        self.assertIn("prelude threw", prelude.stdout)
        self.assertNotEqual(self.run_shell("--exception=TypeError", "-e", "42").returncode, 0)
        self.assertEqual(self.run_shell("-e", "throw 42").returncode, 3)

    def test_temporal_nanoseconds_rounding_and_realms(self):
        self.assertEqual(self.run_shell("-e", "print(typeof Temporal)").stdout, "undefined\n")
        run = self.run_shell("--useTemporal=1", "-e", """
            const other = $262.createRealm().global.Temporal;
            const i = other.Instant.from("1969-12-31T23:59:59.999999999Z");
            const copy = Temporal.Instant.from(i);
            print(copy instanceof Temporal.Instant, copy === i, copy.epochMilliseconds, copy.epochNanoseconds);
            print(copy.round({smallestUnit:"seconds",roundingMode:"floor"}).toJSON());
            print(new Date(8640000000000000).toTemporalInstant().epochNanoseconds);
            try { copy.add({years:1}) } catch(e) { print(e.name) }
            print(Temporal.Duration.from("PT1.000000001S").nanoseconds);
        """)
        self.assertEqual((run.returncode, run.stdout),
                         (0, "true false -1 -1\n1969-12-31T23:59:59Z\n8640000000000000000000\nRangeError\n1\n"))

    def test_resource_lifetimes_and_suppressed_errors(self):
        self.assertEqual(self.run_shell("-e", "print(typeof DisposableStack,typeof Symbol.dispose)").stdout,
                         "undefined undefined\n")
        script = """
            let log = [];
            function item(n) { return {[Symbol.dispose](){log.push(n); throw n}} }
            try { using x = item(1), y = item(2); gc(); throw 'body' }
            catch(e) { print(e instanceof SuppressedError,e.error,e.suppressed.error,e.suppressed.suppressed) }
            for (using v of [{[Symbol.dispose](){log.push(3)}},{[Symbol.dispose](){log.push(4)}}]) continue;
            const other = $262.createRealm().global;
            print(log.join(),Symbol.dispose === other.Symbol.dispose);
            for (using of = null;;) break;
            async function run() {
                for (await using of of []) {}
                await using v = {[Symbol.asyncDispose]() { return Promise.resolve().then(()=>log.push(5)) }};
                return 9;
            }
            run().then(value=>print(value,log.join()));
        """
        result = self.run_shell("--useExplicitResourceManagement=true", "-e", script)
        self.assertEqual((result.returncode,result.stdout), (0, "true 1 2 body\n2,1,3,4 true\n9 2,1,3,4,5\n"))

    def test_deep_blocks_keep_lexical_scope_and_module_boundaries(self):
        source = "var n=0;" + "{let x=1;" * 400 + "n=x;" + "}" * 400 + "print(n,typeof x)"
        result = self.run_shell("-e", source)
        self.assertEqual((result.returncode,result.stdout),(0,"1 undefined\n"))
        self.assertEqual(self.run_shell("-m","--exception=SyntaxError","-e","{ export const x=1 }").returncode,0)

    def test_updated_lexical_numeric_bindings(self):
        run = self.run_shell("-e", """
            function f(a) {
                let before = a++;
                { let a = 15; ++a; if (a !== 16) throw 1; }
                let capture = () => ++a;
                return [before, capture(), a];
            }
            print(f(1).join(), f(1n).join());
            let stored=3;
            const w={get x(){return stored},set x(v){stored=v}};
            with(w) { print(x++,x) }
            print(stored);
        """)
        self.assertEqual((run.returncode, run.stdout), (0, "1,3,3 1,3,3\n3 4\n4\n"))

    def test_proxy_validates_the_input_descriptor_after_a_trap(self):
        run = self.run_shell("-e", """
            let obj={};
            Object.defineProperty(obj,"fixed",{value:1});
            let proxy=new Proxy(obj,{defineProperty(t,k,d){d.value=1; return true}});
            try { Reflect.defineProperty(proxy,"fixed",{value:2}) } catch(e) { print(e.name) }
            print(obj.fixed);
        """)
        self.assertEqual((run.returncode, run.stdout), (0, "TypeError\n1\n"))

    def test_scalar_calls_observe_replaced_methods_and_escaping_dates(self):
        run = self.run_shell("-e", """
            const ops = { twice(x) { return x + x } };
            function calc(x) { return ops.twice(x) }
            print(calc(3));
            let reads = 0;
            Object.defineProperty(ops, "twice", {get() { ++reads; return x => x - 1 }});
            print(calc(3), reads);
            function date(t) { var d = new Date(t); return d.getTime() }
            print(date(42));
            const seen = [];
            Date.prototype.getTime = function() { seen.push(this); return 9 };
            print(date(42), date(42), seen.length, seen[0] !== seen[1]);
            function newDate() { return new Date(0) }
            print(newDate() !== newDate());
        """)
        self.assertEqual((run.returncode, run.stdout), (0, "6\n2 1\n42\n9 9 2 true\ntrue\n"))

    def test_proxy_enumeration_checks_each_descriptor_at_yield(self):
        run = self.run_shell("-e", """
            let log = [], present = true;
            let p = new Proxy({},{
                ownKeys(){return ["a","b","c"]},
                getOwnPropertyDescriptor(t,k){
                    log.push(k);
                    if (k !== "b" || present) return {enumerable:true,configurable:true}
                },
                has(){throw 42}
            });
            for (const k in p) { log.push(k.toUpperCase()); present=false }
            print(log.join(""));
        """)
        self.assertEqual((run.returncode, run.stdout), (0, "aAbcC\n"))

    def test_finalization_preserves_symbol_keys_and_clears_unreachable_targets(self):
        run = self.run_shell("-e", """
            let hold = {}, refs = [], finalized = [];
            const registry = new FinalizationRegistry(x => finalized.push(x));
            (function(){
                let live = Symbol(), dead = Symbol();
                hold[live] = 1;
                refs = [new WeakRef(live),new WeakRef(dead)];
                registry.register(dead, "dead");
            })();
            gc();
            print(typeof refs[1].deref());
            setTimeout(() => {
                gc();
                setTimeout(() => print(typeof refs[0].deref(),typeof refs[1].deref(),finalized.join()), 0);
            },0);
        """)
        self.assertEqual((run.returncode,run.stdout),(0,"symbol\nsymbol undefined dead\n"))

    def test_eval_script_uses_its_receiver_global(self):
        run = self.run_shell("-e", """
            let other=$262.createRealm(), events=[];
            let src={toString(){events.push("source"); return "var value=15;globalThis"}};
            let target={get global(){events.push("global");return other.global}};
            print($262.evalScript.call(target,src)===other.global,events.join(),other.global.value,typeof value);
        """)
        self.assertEqual((run.returncode,run.stdout),(0,"true source,global 15 undefined\n"))

    def test_lockdown_accepts_numeric_native_allocator_sampling_rate(self):
        for sample in ("10", "14", "19"):
            self.assertEqual(self.run_shell("--useJIT=false", "--libpasForcePGMWithRate=" + sample, "-e", "1").returncode, 0)
        self.assertEqual(self.run_shell("--useJIT=false", "--libpasForcePGMWithRate=bad", "-e", "1").returncode, 2)

    def test_async_requires_exactly_one_success_after_jobs(self):
        done = 'print("Test262:AsyncTestComplete")'
        for script in ["1", done + ";" + done, 'print("Test262:AsyncTestFailure:error")', done + ";throw 9"]:
            with self.subTest(script=script):
                self.assertNotEqual(self.run_shell("--test262-async", "-e", script).returncode, 0)
        self.assertEqual(self.run_shell("--test262-async", "-e", "Promise.resolve().then(()=>" + done + ")").returncode, 0)

    def test_module_mode_and_exception_identity(self):
        timer = self.run_shell("-e", "setTimeout(()=>{throw 42},0)")
        self.assertEqual((timer.returncode, timer.stdout), (3, "Exception: 42\n"))
        timer = self.run_shell("--exception=TypeError", "-e", "setTimeout(()=>{throw new TypeError('later')},0)")
        self.assertEqual(timer.returncode, 3)
        self.assertIn("Exception: TypeError: later\n", timer.stdout)
        self.assertEqual(self.run_shell("-m", "-e", "export const x = 1").returncode, 0)
        self.assertEqual(self.run_shell("--exception=Foo", "-e", "function Foo(){}; throw new Foo").returncode, 0)
        self.assertNotEqual(self.run_shell("--exception=Foo", "-e", "function Foo(){}; throw {name:'Foo'}").returncode, 0)
        self.assertEqual(self.run_shell("--exception=Error", "-e", "new Proxy({}, {})").returncode, 2)

    def test_no_jit_hints_and_reentrant_job_drain(self):
        script = """
            let order = [];
            Promise.resolve().then(() => { order.push(1); drainMicrotasks(); order.push(2) });
            Promise.resolve().then(() => order.push(3));
            drainMicrotasks();
            function f() { return 42 }
            noInline(f); noDFG(f); noFTL(f); optimizeNextInvocation(f);
            print(f(), isFinalTier(), numberOfDFGCompiles(f), numberOfDFGCompiles(), order);
            print(loadString("let globalLexical=5; globalLexical+1"), globalLexical);
        """
        result = self.run_shell("--useJIT=0", "-e", script)
        self.assertEqual((result.returncode, result.stdout), (0, "42 false 0 undefined 1,3,2\n6 5\n"))

    def test_cyclic_modules_live_bindings_and_dynamic_import(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "counter.js").write_text("import {read} from './main.js'; export let n=1; export function bump(){ n++; return read() }")
            entry = root / "main.js"
            entry.write_text("import {n,bump} from './counter.js'; export function read(){return n}; print(bump()); import('./counter.js').then(m=>print(m.n));")
            result = self.run_shell(f"--module-file={entry}")
            self.assertEqual((result.returncode, result.stdout), (0, "2\n2\n"))

    def test_watchdog_counts_execution_time(self):
        script = "$262.agent.sleep(250); let n=0; for(let i=0;i<1500;++i)n++; print(n)"
        run = self.run_shell("--watchdog=150", "-e", script)
        self.assertEqual((run.returncode, run.stdout), (0, "1500\n"))
        run = self.run_shell("--watchdog=5", "-e", "for (;;) {}")
        self.assertEqual(run.returncode, 2)
        self.assertIn("shell watchdog", run.stdout + run.stderr)

    def test_error_stack_locations_and_limit(self):
        script = "function f() {\r\n  return new Error()\r\n}\u2028let e=f(); print(e.line,e.column,e.sourceURL); print(e.stack)"
        result = self.run_shell("-e", script)
        self.assertEqual((result.returncode, result.stdout), (0,
            "2 19 [Command Line]\nf@[Command Line]:2:19\nglobal code@[Command Line]:4:8\n"))
        run = self.run_shell("-e", "Error.stackTraceLimit=0; print('stack' in Error()); Error.stackTraceLimit=1; print(Error().stack.split('\\n').length)")
        self.assertEqual((run.returncode, run.stdout), (0, "false\n1\n"))

    def test_async_stack_and_checkpoint_respect_independent_depth_limits(self):
        script = """
            Error.stackTraceLimit = 2;
            async function leaf() {
                await 0;
                print(new Error().stack.split('\\n').map(line=>line.split('@')[0]).join(','));
            }
            async function parent() { await leaf(); }
            async function outer() { await parent(); }
            outer(); drainMicrotasks();
        """
        for enabled, expected in [
            (1, "leaf,async parent,async outer,drainMicrotasks\n"),
            (0, "leaf,drainMicrotasks\n"),
        ]:
            run = self.run_shell(f"--useAsyncStackTrace={enabled}", "-e", script)
            self.assertEqual((run.returncode, run.stdout), (0, expected))

    def test_sort_comparison_order_across_merge_runs(self):
        script = """
            let state = 257;
            const input = Array.from({length:513}, (_,i) => {
                state = (Math.imul(state,1664525) + 1013904223) >>> 0;
                return i % 11 < 6 ? i % 63 : state % 235;
            });
            for (const values of [input.slice(), Uint32Array.from(input)]) {
                let calls = 0, trace = 0;
                values.sort((a,b) => { ++calls; trace = (Math.imul(trace,31) + a*259 + b) | 0; return a-b; });
                print(calls, trace, values.reduce((sum,x) => (Math.imul(sum,31) + x) | 0, 0));
            }
        """
        run = self.run_shell("-e", script)
        self.assertEqual((run.returncode, run.stdout), (0,
            "3949 -1120682832 176496187\n3949 -1982892501 176496187\n"))

    def test_repeated_primitive_calls_observe_property_and_binding_changes(self):
        script = """
            var box = { inner(x) { return x + 1; } };
            function read(x) { return box.inner(x); }
            print(read(7),read(7),read(7));
            box.inner = x => x - 1;
            print(read(7),read(7),read(7));
            let calls = 0;
            Object.defineProperty(box,'inner',{get(){ calls++; return x => x+c; }});
            let c = 4;
            print(read(7),read(7),read(7),calls);
            box = { inner() { return 99; } };
            print(read(7),read(7),read(7));
        """
        run = self.run_shell("-e", script)
        self.assertEqual((run.returncode, run.stdout), (0, "8 8 8\n6 6 6\n11 11 11 3\n99 99 99\n"))

    def test_mapped_argument_keys_and_json_track_removed_mappings(self):
        script = """
            function inspect(x,x) {
                for (let i=0;i<4;i++) Object.defineProperty(arguments,i,{enumerable:false});
                print(JSON.stringify(Object.keys(arguments)), JSON.stringify(arguments),
                      Object.values(arguments).length, Object.keys(new Proxy(arguments,{})).length);
                Object.defineProperty(arguments,1,{writable:false});
                delete arguments[0];
                Object.defineProperty(arguments,0,{value:5,enumerable:false});
                print(JSON.stringify(arguments));
            }
            inspect("a","b","c");
            function defaults(x=0) {
                Object.defineProperty(arguments,0,{enumerable:false});
                print(JSON.stringify(arguments),Object.keys(arguments).length);
            }
            defaults(3);
        """
        run = self.run_shell("-e", script)
        self.assertEqual((run.returncode, run.stdout.splitlines()), (0, [
            '["0","1","2"] {"0":"a","1":"b","2":"c"} 0 0', '{"2":"c"}', '{} 0']))

    def test_spread_iteration_and_error_conversion_observe_getters(self):
        script = """
            let events = [], a = [, 4];
            let proto = Object.create(Array.prototype, {0:{get(){events.push('hole');a[1]=7;return 5}}});
            Object.setPrototypeOf(a,proto);
            Object.defineProperty(a,Symbol.iterator,{get(){events.push('iterator');return Array.prototype.values}});
            function f(x,y){ print(x,y,events.join(',')); }
            f(...a);
            const err = new Error();
            Object.defineProperties(err,{
                name:{get(){events.push('name');return {toString(){events.push('convert');return 'E'}}}},
                message:{get(){events.push('message');return 'm'}}
            });
            print(err == 'E: m', events.join(','));
        """
        run = self.run_shell("-e", script)
        self.assertEqual((run.returncode, run.stdout.splitlines()), (0, [
            '5 7 iterator,hole', 'true iterator,hole,name,convert,message']))

    def test_shell_weak_reference_checkpoint_releases_only_kept_targets(self):
        script = """
            let registry = new FinalizationRegistry(() => {});
            let keep = {};
            registry.register(keep, 1);
            let ref = (() => { let obj = {}; registry.register(obj, 2); return new WeakRef(obj); })();
            ref.deref(); gc();
            print(finalizationRegistryLiveCount(registry), !!ref.deref());
            releaseWeakRefs(); gc();
            print(finalizationRegistryLiveCount(registry), finalizationRegistryDeadCount(registry),
                  ref.deref() === undefined, typeof keep);
        """
        run = self.run_shell("-e", script)
        self.assertEqual((run.returncode, run.stdout.splitlines()), (0, ["2 true", "1 1 true object"]))

    def test_collation_variants_and_exact_currency_and_radix_inputs(self):
        script = """
            let c = new Intl.Collator("en");
            print(c.compare("a","ⓐ"), c.compare("a\\u0301","á"),
                  new Intl.Collator("en-u-kn-abcd").resolvedOptions().locale);
            const fmt = new Intl.NumberFormat("en",{useGrouping:false});
            print(fmt.format("0x20000000000001"),fmt.formatRange(20,-20));
            const currency = new Intl.NumberFormat("en",{style:"currency",currency:"EUR",currencyDisplay:"name"});
            print(currency.format(4),currency.formatToParts(4).find(p=>p.type==="currency").value);
        """
        run = self.run_shell("-e", script)
        self.assertEqual((run.returncode, run.stdout.splitlines()), (0, [
            "-1 0 en", "9007199254740993 20–-20", "4.00 euros euros"]))

    def test_deferred_module_evaluation_and_cached_exceptions(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "dep.mjs").write_text("globalThis.runs++; export const value = 42; export const then = 7;")
            (root / "throws.mjs").write_text("throw globalThis.marker; export let value;")
            entry = root / "entry.mjs"
            entry.write_text("""
                import defer * as ns from './dep.mjs';
                globalThis.runs = 0;
                print(runs, ns.then, 'then' in ns);
                print(Object.keys(ns), Object.getOwnPropertyNames(ns), runs, ns.value);
                globalThis.marker = {};
                try { await import('./throws.mjs'); } catch (e) { print(e === marker); }
                const failed = await import.defer('./throws.mjs');
                try { failed.value; } catch (e) { print(e === marker); }
            """)
            disabled = self.run_shell("--useJIT=false", "--useImportDefer=0", entry)
            self.assertEqual(disabled.returncode, 3, disabled.stdout)
            enabled = self.run_shell("--useJIT=false", "--useImportDefer=1", entry)
            self.assertEqual(enabled.returncode, 0, enabled.stdout)
            self.assertEqual(enabled.stdout.splitlines(), ["0 undefined false", "value then,value 1 42", "true", "true"])

    def test_positional_module_extension_and_explicit_script(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "input.mjs"
            path.write_text("print(this === undefined)", encoding="utf-8")
            for args, expected in [([path], "true"), (["-f", path], "false"),
                                   ([f"--strict-file={path}"], "false")]:
                run = self.run_shell(*args)
                self.assertEqual((run.returncode,run.stdout.strip()),(0,expected))

    def test_uncaught_values_and_the_order_of_diagnostic_accessors(self):
        source = """
            throw {
                toString(){print('string');return 'custom'},
                get name(){print('name');return 'SyntaxError'},
                get sourceURL(){print('url');return 'source.js'},
                get line(){print('line');return 3},
                get stack(){print('stack');return 'frame'}
            };
        """
        run = self.run_shell("-e",source)
        self.assertEqual((run.returncode, run.stdout.splitlines()), (3, [
            "string", "Exception: custom", "name", "url", "line", "stack", "at source.js:3", "frame"]))
        run = self.run_shell("-e","let x =")
        self.assertEqual((run.returncode, run.stdout.splitlines()), (3, [
            "Exception: SyntaxError: Unexpected end of script", "at [Command Line]:1"]))

    def test_dynamic_functions_and_native_eval_callbacks_keep_the_creator_origin(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "entry.js").write_text("""
                (async function(){
                    let f = new Function("return import('./dep.mjs')");
                    let promises = [f(), ...["import('./dep.mjs')"].map(eval)];
                    for (let p of promises) print((await p).value);
                })();
            """,encoding="utf-8")
            (root / "dep.mjs").write_text("export const value=42",encoding="utf-8")
            run = self.run_shell(root / "entry.js")
            self.assertEqual((run.returncode,run.stdout.splitlines()), (0,["42","42"]))

    def test_masqueraders_use_the_current_realm_and_keep_identity(self):
        source = """
            let a=makeMasquerader(), b=makeMasquerader(), other=$262.createRealm();
            let c=other.global.makeMasquerader();
            print(typeof a, !!a, a==null, a===b, a()===null, new Set([a,b,a]).size);
            print(typeof c, !!c, c==null, Object.getPrototypeOf(a)===Object.prototype);
            a.x=42; gc(); print(a.x, [a,c].filter(x=>x).length);
        """
        run = self.run_shell("-e", source)
        self.assertEqual((run.returncode, run.stdout), (0, "undefined false true false true 2\nfunction true false true\n42 1\n"))

    def test_bound_call_argument_order_and_new_target(self):
        script = """
            function f(...xs) { return [this.tag, ...xs].join(',') }
            let fn = f.bind({tag:'first'},1).bind({tag:'second'},2);
            for(let i=0;i<50;i++) fn=fn.bind(null);
            print(fn(3));
            function C(a,b) { this.args=[a,b]; this.target=new.target }
            let B=C.bind(null,7).bind(null,8);
            let obj=new B(); print(obj.args.join(','), obj.target===C, obj instanceof C);
            function D(){}; print(Reflect.construct(B,[],D).target===D);
        """
        run = self.run_shell("-e", script)
        self.assertEqual((run.returncode,run.stdout),(0,"first,1,2,3\n7,8 true true\ntrue\n"))

    def test_captured_values_in_repeated_calls(self):
        script = """
            function outer(n) {
                let fn = x => x * n;
                function call(x) { return fn(x); }
                print(call(3),call(3),call(3)); n=-0;
                print(1/call(3),1/call(3),1/call(3)); n=0;
                print(1/call(3)); fn=x=>42; print(call(3));
            }
            outer(5);
        """
        run = self.run_shell("-e",script)
        self.assertEqual((run.returncode,run.stdout),(0,"15 15 15\n-Infinity -Infinity -Infinity\nInfinity\n42\n"))

    def test_opt_in_bigint_math_and_explicit_stack_json(self):
        script = """
            print(BigInt.cbrt(-(123456789123456789n ** 3n)) === -123456789123456789n);
            print(BigInt.sqrt(2n**130n-1n) === 2n**65n-1n);
            print($262.createRealm().global.BigInt.max(-7n, -2n) === -2n);
            let nest=2000, tree=JSON.parse('['.repeat(nest)+'7'+']'.repeat(nest));
            for(let i=0;i<nest;i++) tree=tree[0]; print(tree);
            print(checkModuleSyntax('export const z=1') >= 0);
        """
        run = self.run_shell("--useBigIntMathMethods=1", "--useRecursiveJSONParse=0", "-e", script)
        self.assertEqual((run.returncode, run.stdout), (0, "true\ntrue\ntrue\n7\ntrue\n"))
        self.assertEqual(self.run_shell("-e", "print(typeof BigInt.sqrt)").stdout, "undefined\n")

    def test_large_zero_filled_buffers_preserve_bytes_across_views_and_transfers(self):
        script = """
            const n = 40 * 1024 * 1024 + 17;
            const buf = new ArrayBuffer(n, {maxByteLength: n + 100});
            const bytes = new Uint8Array(buf), view = new DataView(buf);
            view.setUint32(4094, 0x12345678);
            view.setBigUint64(n-8, 0x1122334455667788n, true);
            print(bytes.length, bytes[35000000], [...bytes.slice(4093,4099)].join(","));
            bytes.copyWithin(n-10,n-8,n);
            print([...bytes.slice(n-10,n-2)].join(","));
            const wide = new Uint16Array(bytes);
            print(wide.length, wide[4096],wide[n-10]);
            buf.resize(n-4);buf.resize(n+2);
            print([...bytes.slice(n-4)].join(","));
            const fixed = buf.transferToFixedLength(n);
            print(buf.detached, bytes.length, new Uint8Array(fixed)[4094]);
        """
        run = self.run_shell("-e",script)
        self.assertEqual((run.returncode,run.stdout),(0,
            "41943057 0 0,18,52,86,120,0\n136,119,102,85,68,51,34,17\n"
            "41943057 86 136\n0,0,0,0,0,0\ntrue 0 18\n"))

    def test_large_typed_arrays_preserve_sparse_values_in_copying_methods(self):
        script = """
            const a=new Int32Array(9*1024*1024+5), n=a.length;
            a[2]=-14; a[n-4]=49;
            print(a.indexOf(49),a.lastIndexOf(-14),a.indexOf(11),a.includes(NaN));
            const b=a.with(n-1,22).toReversed();
            print(b[0],b[3],b[n-3]);
            a.reverse(); a.fill(0,1,5); print(a[3],a[n-3]);
            const d=new DataView(new ArrayBuffer(8));
            d.setUint32(0,0x7f80002a,true);
            print(new DataView(new Float32Array(d.buffer).with(1,2).buffer).getUint32(0,true).toString(16));
        """
        run=self.run_shell("-e",script)
        self.assertEqual((run.returncode,run.stdout),(0,"9437185 2 -1 false\n22 49 -14\n0 -14\n7f80002a\n"))

    def test_json_reviver_depth_and_observable_mutations(self):
        script = """
            const depth = 2000;
            let calls = 0, source;
            let parsed = JSON.parse("[".repeat(depth) + "123.00" + "]".repeat(depth), (key,val,context) => {
                calls++;
                if (typeof val === "number") { source = context.source; return 42; }
                return val;
            });
            for (let i = 0; i < depth; ++i) parsed = parsed[0];
            print(calls, source, parsed);
            const seen = [];
            const result = JSON.parse('{"a":1,"b":{"c":2},"d":3}', function(key,val,context) {
                seen.push(key + "=" + (context.source ?? "-"));
                if (key === "a") { this.b = {c:5}; delete this.d; }
                return key === "c" ? 7 : val;
            });
            print(JSON.stringify(result), seen.join("/"));
        """
        run = self.run_shell("-e", script)
        self.assertEqual((run.returncode, run.stdout),
                         (0, '2001 123.00 42\n{"a":1,"b":{"c":7}} a=1/c=-/b=-/d=-/=-\n'))

    def test_forwarded_proxy_set_preserves_failure_and_receiver(self):
        script = """
            "use strict";
            for (const target of [
                Object.freeze({x:1}),
                Object.preventExtensions({}),
                new Proxy({}, {set(){return false}}),
                new Proxy({}, {defineProperty(){return false}})
            ]) {
                let gets = 0;
                let proxy = new Proxy(target, {get set(){gets++;}});
                try { proxy.x=2; } catch(e) { print(e.message, Reflect.set(proxy,"x",2),gets); }
            }
        """
        run = self.run_shell("-e", script)
        self.assertEqual((run.returncode, run.stdout), (0,
            "Attempted to assign to readonly property. false 2\n"
            "Attempting to define property on object that is not extensible. false 2\n"
            "Proxy object's 'set' trap returned falsy value for property 'x' false 2\n"
            "Proxy's 'defineProperty' trap returned falsy value for property 'x' false 2\n"))

    def test_arguments_during_parameter_destructuring_and_annex_b(self):
        script = """
            function destructured(read=()=>arguments, initial=read(), {arguments}) {
                return [initial.length, read()===arguments, arguments].join("/");
            }
            function direct(initial=arguments, {arguments}) {}
            function block(read=()=>arguments) {
                const initial=read(); { function arguments(){return 25} }
                return [typeof initial, read()===arguments, arguments()].join("/");
            }
            print(destructured(undefined,undefined,{arguments:14}), block());
            try { direct(undefined,{arguments:14}); } catch(e) { print(e.name); }
        """
        run = self.run_shell("-e", script)
        self.assertEqual((run.returncode,run.stdout),(0,"3/true/14 object/true/25\nReferenceError\n"))

    def test_module_syntax_error_preserves_guest_details(self):
        run = self.run_shell("-m", "-e", "export const ;")
        self.assertEqual((run.returncode,run.stdout),(3,"Exception: SyntaxError: Unexpected token ';'. Expected a parameter pattern or a ')' in parameter list.\nat [Command Line]:1\n"))

    def test_promise_jobs_trace_suspended_frames_and_pending_reactions(self):
        script = """
            let finish;
            const ready = new Promise(resolve => { finish = resolve });
            const outer = { tag: "outer" };
            async function run() {
                const local = { tag: "local" };
                const result = ready.then(v => local.tag + "/" + v.tag);
                for (let i = 0; i < 1500; ++i) {
                    await i;
                    if (i % 500 === 0) gc();
                }
                finish(outer);
                return await result;
            }
            run().then(print);
        """
        result = self.run_shell("-e", script)
        self.assertEqual((result.returncode, result.stdout), (0, "local/outer\n"))

    def test_gc_in_module_preserves_callers_and_module_bindings(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            (folder / "dependency.mjs").write_text(
                "export const token = {name:'dependency'}; gc();", encoding="utf-8")
            main = folder / "main.mjs"
            main.write_text("""
                import {token} from "./dependency.mjs";
                const expected = {token};
                const check = [expected].map(value => {
                    gc(); return value.token === token;
                });
                print(check[0], token.name);
            """, encoding="utf-8")
            result = self.run_shell("-m", str(main))
        self.assertEqual((result.returncode, result.stdout), (0, "true dependency\n"))

    def test_deep_json_traversal_preserves_property_order_and_holes(self):
        script = """
            let tree = {end:true};
            for (let i = 0; i < 600; ++i) tree = [tree];
            print(JSON.stringify(tree).length);
            print(JSON.stringify({a:1,b:2,c:[undefined]}, function(k, v) {
                if (k === "a") { delete this.b; this.newKey = 3 }
                return v;
            }));
            const cyclic = {x: null}; cyclic.x = cyclic;
            try { JSON.stringify(cyclic) } catch(e) { print(e.name) }
            print(JSON.stringify([tree[0], undefined]).endsWith(",null]"));
        """
        result = self.run_shell("-e", script)
        self.assertEqual((result.returncode, result.stdout),
                         (0, '1212\n{"a":1,"c":[null]}\nTypeError\ntrue\n'))

    def test_delegated_generator_returns_a_fresh_result_and_observes_value(self):
        source = """
            let reads = 0;
            const item = {done:false, get value() { return ++reads }};
            const source = {[Symbol.iterator]() {return this},
                            next() {return item}, throw() {return item}, return() {return item}};
            function* delegate() { yield* source }
            const g = delegate();
            for (const method of ["next", "throw", "return"]) {
                const result = g[method]();
                print(reads, result === item, result.value, result.done);
            }
        """
        run = self.run_shell("-e", source)
        self.assertEqual((run.returncode, run.stdout),
                         (0, "1 false 1 false\n2 false 2 false\n3 false 3 false\n"))

    def test_transfer_moves_the_backing_store_and_preserves_views(self):
        source = """
const n=18*1024*1024;
const a=new ArrayBuffer(n,{maxByteLength:n+8192});
const v=new Uint8Array(a);v[1]=123;v[n-1]=47;
try { a.transfer(n+8193) } catch(e) { print(String(e),a.detached,v[n-1]) }
const b=a.transfer(n+4096),u=new Uint8Array(b);
print(a.detached,v.length,b.resizable,b.maxByteLength,u[1],u[n-1],u[n],u.length);
b.resize(2); b.resize(n); print(u[1],u[n-1],u.length);
const c=b.transferToFixedLength(n-1);print(b.detached,c.resizable,c.byteLength,new Uint8Array(c)[1]);
let current=c;
for(let i=0;i<8;i++){ const previous=current;current=current.transfer(); if (!previous.detached) throw 'attached';}
print(new Uint8Array(current)[1],current.byteLength);
"""
        run = self.run_shell("-e", source)
        self.assertEqual((run.returncode, run.stdout),
                         (0, "RangeError: ArrayBuffer transfer failed with new byte length 18882561 false 47\n"
                             "true 0 true 18882560 123 47 0 18878464\n123 0 18874368\n"
                             "true false 18874367 123\n123 18874367\n"))

    def test_super_key_keeps_the_home_prototype_and_write_order(self):
        source = """
            const calls = [];
            const original = {set item(v){calls.push("old:" + v)}};
            const other = {set item(v){calls.push("new:" + v)}};
            class Base {}
            class Derived extends Base {
                setIt() {
                    function key() {
                        Object.setPrototypeOf(Derived.prototype, other);
                        return {toString() { calls.push("coerce"); return "item" }};
                    }
                    super[key()] = (calls.push("rhs"), 21);
                }
            }
            Object.setPrototypeOf(Derived.prototype, original);
            new Derived().setIt();
            class Uninitialized extends Base {
                constructor() { super[(calls.push("key"), "item")] = (calls.push("before-this"), 2); }
            }
            try { new Uninitialized() } catch(e) { calls.push(e.name) }
            print(calls.join(","));
        """
        run = self.run_shell("-e", source)
        self.assertEqual((run.returncode, run.stdout),
                         (0, "rhs,coerce,old:21,key,before-this,ReferenceError\n"))

    def test_inline_modules_have_separate_entry_symbols_and_command_line_stacks(self):
        run = self.run_shell("-m", "-e", "globalThis.previous=import.meta.url; print(typeof previous,String(previous));",
                             "-e", "print(previous===import.meta.url,import.meta.filename===import.meta.url); print(new Error().stack.includes('@[Command Line]:1:'));")
        self.assertEqual((run.returncode,run.stdout),(0,"symbol Symbol(EntrypointModule)\nfalse true\ntrue\n"))

    def test_deleting_super_references_does_not_coerce_the_key(self):
        run = self.run_shell("-e", """
            let key = {toString() { throw Error("key converted"); }};
            let o = { f() { return delete super[key]; } };
            try { o.f(); } catch (error) { print(String(error)); }
        """)
        self.assertEqual((run.returncode, run.stdout), (0, "ReferenceError: Cannot delete a super property\n"))

    def test_module_checkpoint_runs_timers_before_resolving_imports(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "timer.mjs").write_text("await new Promise(r => setTimeout(r, 2)); export const value = 42;")
            entry = root / "entry.mjs"
            entry.write_text("let a = await Promise.all([import('./timer.mjs'),import('./timer.mjs')]); print(a[0] === a[1], a[0].value);")
            run = self.run_shell(str(entry))
        self.assertEqual((run.returncode, run.stdout), (0, "true 42\n"))

    def test_shadowed_string_indices_preserve_receiver_semantics(self):
        run = self.run_shell("-e", """
            let proto = new String('ab'), object = Object.create(proto), other = {};
            print(Reflect.set(object, '0', 3), object[0], proto[0]);
            print(Reflect.set(object, '1', 5, other), Reflect.ownKeys(other).length);
            print(Reflect.set(proto, '1', 6), Reflect.set(object, 'length', 2));
        """)
        self.assertEqual((run.returncode, run.stdout), (0, "true 3 a\nfalse 0\nfalse false\n"))

    def test_worker_wait_uses_the_hosts_elapsed_time_allowance(self):
        command = [self.shell, "--watchdog=5000", "-e", "$.agent.sleep(120);print('awake')"]
        for budget, code in [(30, 2), (3000, 0)]:
            run = subprocess.run(command, env={**os.environ, "SWIFTJS_AGENT_WAIT_MS": str(budget)},
                                 text=True, capture_output=True, timeout=5)
            self.assertEqual(run.returncode, code, run.stdout)
            self.assertIn("agent sleep deadline" if code else "awake", run.stdout)

    def test_typed_constructor_captures_length_before_reading_the_iterator(self):
        run = self.run_shell("-e", """
            let order = [];
            const source = {0:7, get length(){order.push("length");return 2},
                get [Symbol.iterator](){order.push("iterator");Object.defineProperty(this,"length",{value:0});}};
            print(new Uint16Array(source).join(),order.join());
            const proxy = new Proxy({length:2,0:9}, {get(t,k){order.push(String(k));return t[k]}});
            order.length=0;
            print(new Uint8Array(proxy).length, order.join(), Uint8Array.from(proxy).join());
            let a = [{valueOf(){a[1]=6;return 1}},2]; print(new Uint8Array(a).join());
        """)
        self.assertEqual((run.returncode, run.stdout), (0, "7,0 iterator,length\n0 Symbol(Symbol.iterator) 9,0\n1,6\n"))

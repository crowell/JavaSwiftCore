import Testing
@testable import Interpreter

@Test func wasmFunctionReferencesRequireADeclarationInReachableCode() throws {
    let result = try JavaScriptRealm().evaluate("""
        const start = [0,97,115,109,1,0,0,0, 1,4,1,96,0,0, 3,3,2,0,0];
        // The second function must discard its reference before returning.
        const code = [10,10,2,2,0,11,5,0,210,0,26,11];
        function valid(declaration) {
            return WebAssembly.validate(new Uint8Array([...start, ...declaration, ...code]));
        }
        if (valid([]) || valid([8,1,0])) throw 'body/start cannot declare a reference';
        if (!valid([7,5,1,1,120,0,0])) throw 'function export';
        if (!valid([9,5,1,3,0,1,0])) throw 'declarative element segment';
        if (!valid([6,6,1,112,0,210,0,11])) throw 'constant global';
        """)
    #expect(result.kind == "return")
}

@Test func wasmFunctionsCrossTheGuestBoundaryAndTrap() throws {
    let realm = JavaScriptRealm()
    let result = try realm.evaluate("""
        let bytes = new Uint8Array([0,97,115,109,1,0,0,0,1,7,1,96,2,127,127,1,127,3,2,1,0,
                                    7,7,1,3,100,105,118,0,0,10,9,1,7,0,32,0,32,1,109,11]);
        if (!WebAssembly.validate(bytes)) throw 'module rejected';
        let m = new WebAssembly.Module(bytes), f = new WebAssembly.Instance(m).exports.div;
        if (f(-15, 2) !== -7) throw 'unexpected quotient';
        try { f(2, 0); throw 'no trap'; } catch (e) { if (!(e instanceof WebAssembly.RuntimeError)) throw e; }
        let descriptor = WebAssembly.Module.exports(m)[0];
        if (descriptor.type.parameters.join() !== 'i32,i32' || descriptor.type.results[0] !== 'i32') throw 'type';
        """)
    #expect(result.kind == "return")
}

@Test func wasmBuffersRetainTheirStorageAcrossGrowth() throws {
    let result = try evaluate("""
        let memory = new WebAssembly.Memory({initial:1, maximum:4});
        let a = memory.buffer;
        new Uint8Array(a)[5] = 77;
        if (memory.grow(1) !== 1 || a.byteLength !== 0 || new Uint8Array(memory.buffer)[5] !== 77) throw 'fixed buffer';
        let b = memory.toResizableBuffer();
        b.resize(3*65536);
        if (memory.grow(1) !== 3 || b !== memory.buffer || b.byteLength !== 4*65536) throw 'resizable buffer';
        try { b.transfer(); throw 'transferred'; } catch (e) { if (!(e instanceof TypeError)) throw e; }
        let g = new WebAssembly.Global({value:'externref',mutable:true}, {x:3});
        let table = new WebAssembly.Table({element:'externref', initial:2});
        table.set(1,g.value);
        if (table.get(1) !== g.value || g.type().value !== 'externref') throw 'reference identity';
        """)
    #expect(result.kind == "return")
}

@Test func wasmStorageReadsAndWritesAcrossPageBoundaries() throws {
    let result = try evaluate("""
        const view = new DataView(new WebAssembly.Memory({initial: 1}).buffer);
        if (view.getUint32(4094, true) !== 0) throw 'unallocated pages';
        view.setUint32(4094, 0x11223344, true);
        if (view.getUint32(4094) !== 0x44332211) throw 'cross-page byte order';
        if (view.getUint32(4096, true) !== 0x1122) throw 'single-page read';
        view.setUint16(4096, 0x5566);
        if (view.getUint32(4094, true) !== 0x66553344) throw 'overlapping write';
        view.setUint32(8192, 0);
        if (view.getUint32(8192, true) !== 0) throw 'zero write';
        """)
    #expect(result.kind == "return")
}

@Test func wasmCompilationConsultsLiveBrowserPolicy() throws {
    let realm = JavaScriptRealm()
    var blocked: String? = "policy denies wasm"
    realm.wasmCompilationPolicy = { blocked }
    let result = try realm.evaluate("""
        const bytes = Uint8Array.of(0,97,115,109,1,0,0,0);
        try { new WebAssembly.Module(bytes); throw 'allowed'; } catch(e) {
            if (!(e instanceof WebAssembly.CompileError) || e.message !== 'policy denies wasm') throw e;
        }
        if (!WebAssembly.validate(bytes)) throw 'validation does not compile';
        """)
    #expect(result.kind == "return")
    blocked = nil
    #expect(try realm.evaluate("new WebAssembly.Module(bytes) instanceof WebAssembly.Module").kind == "return")
    #expect(try JavaScriptRealm(webAssembly:false).evaluate("if ('WebAssembly' in globalThis) throw 'exposed'").kind == "return")
}

@Test func wasmStructReferencesPreserveTypesAndIdentityAcrossInstances() throws {
    let result = try evaluate("""
        // A mutable i32 struct, with exported constructors, readers and writers.
        const bytes = Uint8Array.of(0,97,115,109,1,0,0,0,1,23,4,95,1,127,1,96,1,127,1,100,0,
            96,1,99,0,1,127,96,2,99,0,127,0,3,4,3,1,2,3,7,16,3,2,102,48,0,0,2,102,49,0,1,
            2,102,50,0,2,10,29,3,7,0,32,0,251,0,0,11,8,0,32,0,251,2,0,0,11,10,0,32,0,32,1,251,5,0,0,11);
        const first = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
        const second = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
        const x = first.f0(42);
        second.f2(x, 17);
        if (first.f1(x) !== 17 || Object.getPrototypeOf(x) !== null || Reflect.isExtensible(x)) throw 'storage';
        for (const operation of [() => first.f1({}), () => Reflect.set(x,'a',1), () => Reflect.deleteProperty(x,'a')]) {
            try { operation(); throw 'object accepted'; } catch (e) { if (!(e instanceof TypeError)) throw e; }
        }
        try { first.f1(null); throw 'missing trap'; } catch (e) { if (!(e instanceof WebAssembly.RuntimeError)) throw e; }
        """)
    #expect(result.kind == "return")
}

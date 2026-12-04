import Testing
@testable import Interpreter

@Test func failedModuleCycleCanBeRequestedFromEitherMember() throws {
    let sources = [
        "a": "import 'b'; import { missing } from 'leaf';",
        "b": "import 'a'; globalThis.ran = true;",
        "leaf": "export const value = 1;"
    ]
    let realm = JavaScriptRealm()
    realm.installModuleLoader(resolve: { name, _ in name }, read: { name in
        guard let text = sources[name] else { throw ModuleSpecifierError("Missing module " + name) }
        return text
    })
    let result = try realm.evaluate("""
        const failed = async key => { try { await import(key); } catch (e) { return e; } };
        const a = await failed('a'), b = await failed('b');
        if (!(a instanceof SyntaxError) || a.message !== "Importing binding name 'missing' is not found.") throw 'first import';
        if (!(b instanceof SyntaxError) || a === b || globalThis.ran) throw 'cyclic import';
        if ((await failed('a')) !== a || (await failed('b')) !== b) throw 'repeated failure';
        if ((await import('leaf')).value !== 1) throw 'independent dependency';
        """, origin:"entry",module:true)
    #expect(result.kind == "return")
}

@Test func deepReexportsAndAwaitedModuleCyclesUseExplicitStacks() throws {
    let realm = JavaScriptRealm(), count = 256
    realm.installModuleLoader(resolve: { name, _ in name }, read: { name in
        guard let index = Int(name), (0..<count).contains(index) else { throw ModuleSpecifierError("Unrecognized module " + name) }
        if index == count-1 { return "import '0'; export let answer = 42; await 0; trace.push(" + name + ");" }
        return "export * from '" + String(index+1) + "'; trace.push(" + name + ");"
    })
    let result = try realm.evaluate("""
        globalThis.trace = [];
        const ns = await import('0');
        if (Object.keys(ns).join() !== 'answer' || ns.answer !== 42) throw 'reexport';
        if (trace.length !== 256 || trace.some((n, i) => n !== 255-i)) throw 'evaluation order';
        """, origin:"entry",module:true)
    #expect(result.kind == "return")
}

// A simultaneous read of ordinary data stays valid until that object is mutated.
final class ReadWitness {
    fileprivate(set) var valid = true
}
final class MutationWatch {
    private var current: ReadWitness?
    func observe() -> ReadWitness {
        if let current { return current }
        let witness = ReadWitness()
        current = witness
        return witness
    }
    func invalidate() { current?.valid = false; current = nil }
}

package struct ShellCollectionOptions: Sendable {
    package var allocationsBetweenCollections: UInt32 = 0
    package var continuous = false
    package var periodMilliseconds: Double = 1
    package var clearFreedCells = false
    package var verifyHeap = false
    package init() {}
}

// Object identity is monotonic. Sweeping a page releases its storage while live
// references keep their original IDs, including references in suspended frames.
final class HeapStorage {
    private final class Slot {
        var object: HeapObject
        var witness: ReadWitness?
        init(_ object: HeapObject) { self.object = object }
    }
    private final class Page {
        var slots: [Slot?] = []
    }
    private var pages: [Page?] = []
    private(set) var count = 0
    private(set) var liveCount = 0
    var nextCollection = 32_768
    var collectionRequested = false
    var collectionOptions = ShellCollectionOptions()
    private var slowAllocations: UInt32 = 0
    private var nextTimedCollection = 0.0

    func timedCollectionDue() -> Bool {
        guard collectionOptions.continuous else { return false }
        let now = Double(AgentClock.now) / 1_000_000
        guard now >= nextTimedCollection else { return false }
        nextTimedCollection = now + collectionOptions.periodMilliseconds
        return true
    }

    func append(_ object: HeapObject) {
        let slot = count & 255
        if slot == 0 {
            pages.append(Page())
            let interval = collectionOptions.allocationsBetweenCollections
            if interval != 0 {
                slowAllocations += 1
                if slowAllocations >= interval { collectionRequested = true; slowAllocations = 0 }
            }
        }
        pages[count >> 8]!.slots.append(Slot(object))
        count += 1
        liveCount += 1
    }

    subscript(_ id: Int) -> HeapObject {
        _read { yield pages[id >> 8]!.slots[id & 255]!.object }
        _modify {
            let slot = pages[id >> 8]!.slots[id & 255]!
            if let witness = slot.witness { witness.valid = false; slot.witness = nil }
            yield &slot.object
        }
    }

    func observe(_ id: Int) -> ReadWitness {
        let slot = pages[id >> 8]!.slots[id & 255]!
        if let witness = slot.witness { return witness }
        let witness = ReadWitness()
        slot.witness = witness
        return witness
    }

    func visitAllocated(before end: Int, _ visit: (Int) -> Void) {
        for index in pages.indices {
            let first = index << 8
            if first >= end { break }
            guard let page = pages[index] else { continue }
            for slot in 0..<min(page.slots.count, end - first) where page.slots[slot] != nil {
                visit(first + slot)
            }
        }
    }

    func sweep(keeping marked: Set<Int>) {
        for index in pages.indices {
            guard let page = pages[index] else { continue }
            var live = 0
            for slot in page.slots.indices where page.slots[slot] != nil {
                if marked.contains((index << 8) + slot) { live += 1 }
                else {
                    if collectionOptions.clearFreedCells { page.slots[slot]?.object = HeapObject() }
                    page.slots[slot]?.witness?.valid = false
                    page.slots[slot] = nil
                    liveCount -= 1
                }
            }
            if live == 0 && (index != pages.count - 1 || count & 255 == 0) { pages[index] = nil }
        }
        if collectionOptions.verifyHeap {
            var live = 0
            visitAllocated(before:count) { id in
                precondition(marked.contains(id), "unmarked object survived collection")
                live += 1
            }
            precondition(live == liveCount && live == marked.count, "inconsistent collection counts")
        }
    }
}

final class HeapTrace {
    private(set) var marked: Set<Int> = []
    private(set) var markedRealms: Set<Int> = []
    var realms: [Int] = []
    func realm(_ id: Int?) {
        if let id, markedRealms.insert(id).inserted { realms.append(id) }
    }
    var objects: [Int] = []
    private var visitedScopes: Set<ScopeHandle> = []
    var environments: [ScopeHandle] = []
    private var visitedCollections: Set<ObjectIdentifier> = []
    private var weakStores: [KeyedCollection] = []
    var weakRefs: [(Int,Value)] = []
    var registries: [(Int,FinalizationRegistryRecord)] = []

    // A reentrant native operation may retain pre-existing symbols in Swift
    // temporaries. At ordinary safepoints only traced symbol IDs are live.
    let retainedSymbolsThrough: Int
    private(set) var symbols = Set<Int>()
    init(retainedSymbolsThrough: Int = 0) { self.retainedSymbolsThrough = retainedSymbolsThrough }

    func live(_ value: Value) -> Bool {
        if case .object(let id) = value { return marked.contains(id) }
        if case .constructor(_,let id) = value { return markedRealms.contains(id) }
        if case .symbol(.local(let id,_)) = value { return id <= retainedSymbolsThrough || symbols.contains(id) }
        // Intrinsics and registry or well-known symbols survive each collection.
        return true
    }

    func propagateWeakValues() -> Bool {
        let count = marked.count + symbols.count + markedRealms.count
        for store in weakStores where store.kind == .weakMap {
            var i = 0
            while let entry = store.next(&i) {
                if live(entry.key) { value(entry.value) }
            }
        }
        return marked.count + symbols.count + markedRealms.count != count
    }

    func removeDeadKeys() {
        for store in weakStores {
            var i = 0
            while let entry = store.next(&i) {
                if !live(entry.key) { store.remove(entry.key) }
            }
        }
    }

    private var byteStores: Set<ObjectIdentifier> = []
    private(set) var bufferBytes = 0

    func object(_ id: Int?) {
        if let id, marked.insert(id).inserted { objects.append(id) }
    }
    func symbol(_ s: JSSymbol) {
        if case .local(let id,_) = s { symbols.insert(id) }
    }
    func key(_ k: PropertyKey) { if case .symbol(let s) = k { symbol(s) } }
    func value(_ v: Value?) {
        if case .object(let id) = v { object(id) }
        else if case .constructor(_,let id) = v { realm(id) }
        else if case .symbol(let s) = v { symbol(s) }
    }
    func scope(_ s: ScopeHandle?) {
        if let s, visitedScopes.insert(s).inserted { environments.append(s) }
    }
    func binding(_ b: CallBinding?) {
        guard let b else { return }
        value(b.receiver); value(b.newTarget); object(b.function); object(b.home)
    }
    func iterator(_ it: Iteration?) {
        switch it?.source {
        case .protocolIterator(let obj,let next): value(obj); value(next)
        case .keys(_,let obj): value(obj)
        case nil: break
        }
    }
    func moduleBinding(_ b: ModuleBinding) {
        switch b {
        case .local(let env,_): scope(env)
        case .namespace: break // Namespace objects are rooted by their owning module record.
        }
    }
    func privateElement(_ element: PrivateElement) {
        switch element {
        case .field(let v), .method(let v): value(v)
        case .accessor(let pair): value(pair.getter); value(pair.setter)
        }
    }
    func classElements(_ elements: ClassElements) {
        for (key, element) in elements.methods { scope(key.environment); privateElement(element) }
        for initializer in elements.initializers {
            switch initializer {
            case .field(let name,let privateName,let fn): key(name); scope(privateName?.environment); value(fn)
            case .block(let fn): value(fn)
            }
        }
    }
    func disposalResources(_ resources: DisposalResources?) {
        guard let resources else { return }
        for item in resources.entries { value(item.method); value(item.receiver); value(item.argument) }
    }
    func collection(_ store: KeyedCollection?) {
        guard let store, visitedCollections.insert(ObjectIdentifier(store)).inserted else { return }
        if store.kind.weakKeys { weakStores.append(store); return }
        var i = 0
        while let entry = store.next(&i) { value(entry.key); value(entry.value) }
    }
    func service(_ s: IntlService?) {
        guard let s else { return }
        value(s.bound)
        for (_,v) in s.options { value(v) }
        if let (first,second) = s.relativeNumbers { service(first); service(second) }
    }
    func visit(_ obj: HeapObject, id: Int) -> Bool {
        realm(obj.realmID)
        realm(obj.shadowRealmID)
        // Swift closures can retain VM values through their captures. Keep the
        // entire arena on this pass if a reachable closure lacks a root list.
        if let closure = obj.nativeClosure {
            guard let roots = closure.capturedValues else { return false }
            roots.forEach(value)
        }
        if let promise = obj.promise {
            for reaction in promise.reactions {
                guard let roots = reaction.roots else { return false }
                roots(self)
            }
        }
        object(obj.prototype); object(obj.homeObject); value(obj.boxed); value(obj.childNodeList)
        obj.values.visitSymbols(symbol); obj.values.visitValues(value)
        for a in obj.accessors.values { value(a.getter); value(a.setter) }
        if let getter = obj.virtualGetter { value(getter.getter) }
        if let map = obj.argumentMap { for cell in map.values { value(cell.value) } }
        if let c = obj.closure { scope(c.environment); scope(c.variableEnvironment); binding(c.lexicalThis) }
        if let b = obj.bound { value(b.target); value(b.receiver); b.arguments.forEach(value) }
        if let p = obj.proxy?.pair { value(p.target); value(p.handler) }
        if let c = obj.classDefinition {
            object(c.prototype); scope(c.environment); classElements(c.instance); classElements(c.statics)
        }
        for (key,element) in obj.privateElements { scope(key.environment); privateElement(element) }
        obj.builtinPrivateFields?.values.forEach(value)
        value(obj.shellHiddenValue)
        object(obj.wasmTagIdentity)
        obj.wasmAggregate?.trace(value)
        if let e = obj.wasmException { object(e.tag); for v in e.arguments { value(v.reference) } }
        if let instance = obj.wasmInstance {
            instance.functions.forEach(value); instance.imports.forEach(value); value(instance.exports)
            instance.tags.forEach(object); instance.globals.forEach(object); instance.tables.forEach(object); instance.memories.forEach(object)
            for segment in instance.elements { segment.forEach(value) }
        }
        object(obj.wasmFunction?.instance); object(obj.wasmMemory?.buffer)
        if let table = obj.wasmTable { table.entries.forEach(value) }
        value(obj.wasmGlobal?.value.reference)
        object(obj.view?.buffer)
        if let store = obj.byteStore, byteStores.insert(ObjectIdentifier(store)).inserted {
            bufferBytes += store.residentBytes
        }
        disposalResources(obj.disposable?.resources)
        if let target = obj.weakTarget { weakRefs.append((id,target)) }
        if let registry = obj.finalizationRegistry {
            registries.append((id,registry))
            registry.visitHeldValues(value)
        }
        collection(obj.collection); collection(obj.collectionIterator?.storage)
        value(obj.regexIterator?.regex)
        value(obj.iteratorCursor?.target); iterator(obj.wrappedIterator); iterator(obj.syncIterator)
        if let h = obj.iteratorHelper {
            iterator(h.outer); iterator(h.inner)
            switch h.operation {
            case .map(let v), .filter(let v), .flatMap(let v): value(v)
            case .concat(let entries): for (a,b) in entries { value(a); value(b) }
            case .groups: h.buffer.forEach { value($0) }
            case .take, .drop: break
            }
        }
        service(obj.intlService)
        if let exports = obj.moduleBindings { exports.values.forEach(moduleBinding) }
        value(obj.promise?.outcome?.value)
        return true
    }
}

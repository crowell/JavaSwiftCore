func canHoldWeakly(_ value: Value) -> Bool {
    switch value {
    case .object, .constructor, .symbol(.local), .symbol(.wellKnown): true
    default: false
    }
}

// A cleared cell keeps its held value until the cleanup callback consumes it.
final class FinalizationRegistryRecord {
    struct Cell {
        var target: Value
        let held: Value
        var token: Value
    }
    let cleanup: Value
    private var cells: [Cell] = []
    private var cleared: [Cell] = []
    var cleanupScheduled = false
    var liveCount: Int { cells.count }
    var deadCount: Int { cleared.count }

    func visitHeldValues(_ visit: (Value) -> Void) {
        visit(cleanup)
        for cell in cells { visit(cell.held) }
        for cell in cleared { visit(cell.held) }
    }

    func clearDeadTargets(_ live: (Value) -> Bool) -> Bool {
        for i in cleared.indices where !live(cleared[i].token) { cleared[i].token = .undefined }
        cells.removeAll { original in
            var cell = original
            if !live(cell.token) { cell.token = .undefined }
            if !live(cell.target) { cell.target = .undefined; cleared.append(cell); return true }
            return false
        }
        for i in cells.indices where !live(cells[i].token) { cells[i].token = .undefined }
        return !cleared.isEmpty
    }

    func takeCleared() -> Value? { cleared.popLast()?.held }

    init(cleanup: Value) { self.cleanup = cleanup }

    func register(target: Value, held: Value, token: Value, in realm: JavaScriptRealm) throws {
        guard canHoldWeakly(target) else { throw realm.typeError("register requires an object or a non-registered symbol as the target") }
        guard !sameValue(target,held) else { throw realm.typeError("register expects the target object and the holdings parameter are not the same. Otherwise, the target can never be collected") }
        guard token.same(.undefined) || canHoldWeakly(token) else { throw realm.typeError("register requires an object or a non-registered symbol as the unregistration token") }
        guard cells.count + cleared.count < 1_048_576 else { throw Problem.limit("finalization registry size") }
        cells.append(Cell(target: target, held: held, token: token))
    }

    func unregister(_ token: Value, in realm: JavaScriptRealm) throws -> Bool {
        guard canHoldWeakly(token) else { throw realm.typeError("unregister requires an object or a non-registered symbol as the unregistration token") }
        let previous = cells.count + cleared.count
        cells.removeAll { sameValue($0.token, token) }
        cleared.removeAll { sameValue($0.token, token) }
        return cells.count + cleared.count != previous
    }
}

enum CollectionKind: String, CaseIterable {
    case map = "Map", set = "Set", weakMap = "WeakMap", weakSet = "WeakSet"
    var keyed: Bool { self == .map || self == .weakMap }
    var weakKeys: Bool { self == .weakMap || self == .weakSet }

    var methods: [String] {
        var methods = ["delete", "has"] + (keyed ? ["set", "get", "getOrInsert", "getOrInsertComputed"] : ["add"])
        if !weakKeys { methods += ["clear", "forEach", "entries", "values", "keys"] }
        if self == .set { methods += ["union", "intersection", "difference", "symmetricDifference", "isSubsetOf", "isSupersetOf", "isDisjointFrom"] }
        return methods
    }

    static let builtins: [String:(kind: CollectionKind, method: String)] = {
        var result: [String:(CollectionKind, String)] = [:]
        for kind in allCases {
            for method in kind.methods {
                result[kind.rawValue + ".prototype." + method] = (kind,method)
            }
            if !kind.weakKeys {
                result[kind.rawValue + ".prototype.get size"] = (kind,"get size")
            }
        }
        return result
    }()

}

// ECMAScript SameValueZero makes all NaNs equal and folds the two zeros.
private enum CollectionKey: Hashable {
    case undefined, null, boolean(Bool), number(UInt64), bigint(BigInteger), string(Units)
    case symbol(JSSymbol), object(Int), constructor(String, Int)

    init(_ value: Value) {
        switch value {
        case .undefined: self = .undefined
        case .null: self = .null
        case .bool(let b): self = .boolean(b)
        case .number(let n): self = .number(n == 0 ? 0 : n.isNaN ? Double.nan.bitPattern : n.bitPattern)
        case .bigint(let n): self = .bigint(n)
        case .string(let s): self = .string(s)
        case .symbol(let s): self = .symbol(s)
        case .object(let id): self = .object(id)
        case .constructor(let name,let realm): self = .constructor(name,realm)
        }
    }
}

final class KeyedCollection {
    struct Entry { let key: Value; var value: Value }
    let kind: CollectionKind
    // Iterators keep positions across clear, deletion, reinsertion and callback reentry.
    private var entries: [Entry?] = []
    private var positions: [CollectionKey: Int] = [:]
    var count: Int { positions.count }
    init(_ kind: CollectionKind) { self.kind = kind }
    func lookup(_ key: Value) -> Entry? { positions[CollectionKey(key)].flatMap { entries[$0] } }
    func insert(_ key: Value, _ value: Value) throws {
        let token = CollectionKey(key)
        if let index = positions[token] { entries[index]?.value = value; return }
        guard entries.count < 1_048_576 else { throw Problem.limit("collection size") }
        let canonical: Value = key.same(.number(0)) ? .number(0) : key
        positions[token] = entries.count
        entries.append(Entry(key: canonical, value: value))
    }
    @discardableResult func remove(_ key: Value) -> Bool {
        guard let index = positions.removeValue(forKey: CollectionKey(key)) else { return false }
        entries[index] = nil
        return true
    }
    func clear() {
        for i in positions.values { entries[i] = nil }
        positions.removeAll()
    }
    func next(_ index: inout Int) -> Entry? {
        while index < entries.count {
            let entry = entries[index]
            index += 1
            if let entry { return entry }
        }
        return nil
    }
    func copy() -> KeyedCollection {
        let result = KeyedCollection(kind)
        result.entries = entries
        result.positions = positions
        return result
    }
}

final class CollectionIterator {
    let kind: CollectionKind, mode: String
    var storage: KeyedCollection?
    var index = 0
    init(_ storage: KeyedCollection, _ mode: String) {
        self.kind = storage.kind
        self.storage = storage
        self.mode = mode
    }
}

extension JavaScriptRealm {
    func installCollections() {
        let weakRef = installPrototype("WeakRef", parent: prototypes["Object"])
        heap[weakRef].hidden("deref", builtin("WeakRef.prototype.deref"))
        setTag(weakRef, "WeakRef")
        let registry = installPrototype("FinalizationRegistry", parent: prototypes["Object"])
        for method in ["register", "unregister"] {
            heap[registry].hidden(method, builtin("FinalizationRegistry.prototype." + method))
        }
        setTag(registry, "FinalizationRegistry")
        for kind in CollectionKind.allCases {
            let name = kind.rawValue
            let id = installPrototype(name, parent: prototypes["Object"])
            for method in kind.methods {
                let implementation = kind == .set && method == "keys" ? "values" : method
                heap[id].hidden(method, builtin(name + ".prototype." + implementation))
            }
            setTag(id, name)
            guard !kind.weakKeys else { continue }
            let key = PropertyKey.symbol(.wellKnown("iterator"))
            heap[id].set(key, builtin(name + ".prototype." + (kind.keyed ? "entries" : "values")))
            heap[id].nonEnumerable.insert(key)
            installGetter(id, key: .string(Units("size".utf16)), native: name + ".prototype.get size")
            if let ctor = objectID(builtin(name)) {
                installSpecies(ctor, for:name)
                if kind == .map { heap[ctor].hidden("groupBy", builtin("Map.groupBy")) }
            }
            let iterator = heap.count
            appendObject(HeapObject(prototype: prototypes["%IteratorPrototype%"]))
            heap[iterator].hidden("next", builtin(name + "Iterator.prototype.next"))
            prototypes[name + " Iterator"] = iterator
            setTag(iterator, name + " Iterator")
        }
        if let object = objectID(builtin("Object")) { heap[object].hidden("groupBy", builtin("Object.groupBy")) }
    }

    func constructCollection(_ kind: CollectionKind, iterable: Value, newTarget: Value) throws -> Value {
        let parent = try constructorPrototype(newTarget,default:kind.rawValue)
        let obj = allocate(HeapObject(collection: KeyedCollection(kind), prototype: parent))
        if iterable.same(.undefined) || iterable.same(.null) { return obj }
        let method = kind.keyed ? "set" : "add"
        let add = try property(obj, Units(method.utf16))
        guard isCallable(add) else {
            throw typeError("'\(method)' property of a \(kind.rawValue) should be callable.")
        }
        let factory = try property(iterable, .symbol(.wellKnown("iterator")))
        guard isCallable(factory) else { throw typeError("Type error") }
        let iterator = try invokeCallback(factory, receiver: iterable, arguments: [])
        guard objectID(iterator) != nil else { throw typeError("Type error") }
        let advance = try property(iterator, Units("next".utf16))
        guard isCallable(advance) else { throw typeError("Type error") }
        let it = Iteration(source: .protocolIterator(iterator, advance))
        while let item = try next(it) {
            do {
                var args = [item]
                if kind.keyed {
                    guard objectID(item) != nil else {
                        throw typeError(kind == .weakMap ? "WeakMap requires that an entry be an Object." : "Type error")
                    }
                    args = try [property(item, [48]), property(item, [49])]
                }
                _ = try invokeCallback(add, receiver: obj, arguments: args)
            } catch { _ = try? close(it); throw error }
        }
        return obj
    }

    func collectionNext(_ name: String, _ receiver: Value) throws -> Value {
        guard let id = objectID(receiver), let cursor = heap[id].collectionIterator,
              name.hasPrefix(cursor.kind.rawValue + "Iterator.") else {
            let kind = name.hasPrefix("MapIterator.") ? "Map" : "Set"
            throw typeError("%" + kind + "IteratorPrototype%.next requires that |this| be a " + kind + " Iterator instance")
        }
        guard let entry = cursor.storage?.next(&cursor.index) else {
            cursor.storage = nil
            return iteratorResult(.undefined, done: true)
        }
        let value = cursor.kind.keyed ? entry.value : entry.key
        let result = cursor.mode == "entries" ? makeArray([entry.key, value]) : cursor.mode == "keys" ? entry.key : value
        return iteratorResult(result, done: false)
    }

    func collectionMethod(_ kind: CollectionKind, _ method: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let id = objectID(receiver)
        guard let id, let store = heap[id].collection, store.kind == kind else {
            let name = kind.rawValue
            if kind.weakKeys {
                throw typeError("Called \(name) function on " + (id == nil ? "non-object" : "a non-\(name) object"))
            }
            if method != "forEach" {
                switch receiver {
                case .undefined, .null, .number, .bool: throw nonObjectArgumentError(receiver)
                default: break
                }
            }
            throw typeError("\(name) operation called on non-\(name) object")
        }
        let key = args.first ?? .undefined, value = args.dropFirst().first ?? .undefined
        switch method {
        case "get size": return .number(Double(store.count))
        case "has": return .bool(store.lookup(key) != nil)
        case "get": return store.lookup(key)?.value ?? .undefined
        case "delete": return .bool(store.remove(key))
        case "clear": store.clear(); return .undefined
        case "add", "set", "getOrInsert", "getOrInsertComputed":
            if kind.weakKeys && !canHoldWeakly(key) {
                throw typeError(kind.rawValue + (kind.keyed ? " keys" : " values") + " must be objects or non-registered symbols")
            }
            if method == "getOrInsertComputed" && !isCallable(value) {
                throw typeError("\(kind.rawValue).prototype.getOrInsertComputed requires the callback argument to be callable.")
            }
            if method.hasPrefix("getOrInsert"), let entry = store.lookup(key) { return entry.value }
            let v = try method == "getOrInsertComputed" ? invokeCallback(value, receiver: .undefined, arguments: [key.same(.number(0)) ? .number(0) : key]) : value
            try store.insert(key, v)
            return method.hasPrefix("getOrInsert") ? v : receiver
        case "keys", "values", "entries":
            return allocate(HeapObject(slots: .init(collectionIterator: CollectionIterator(store, method)), prototype: prototypes[kind.rawValue + " Iterator"]))
        case "forEach":
            guard isCallable(key) else { throw typeError("\(kind.rawValue).prototype.forEach callback must be a function") }
            var i = 0
            while let entry = store.next(&i) {
                _ = try invokeCallback(key, receiver: value, arguments: [kind.keyed ? entry.value : entry.key, entry.key, receiver])
            }
            return .undefined
        default: return try setOperation(method, store, key)
        }
    }

    func setOperation(_ method: String, _ store: KeyedCollection, _ other: Value) throws -> Value {
        guard objectID(other) != nil else { throw typeError("Set operation expects first argument to be an object") }
        let n = try numberValue(property(other, Units("size".utf16)))
        guard !n.isNaN else { throw typeError("Set operation expects first argument to have non-NaN 'size' property") }
        let size = n.rounded(.towardZero)
        guard size >= 0 else {
            throw GuestThrow(value:newError("RangeError",message:Units("Set operation expects first argument to have non-negative 'size' property".utf16)))
        }
        let has = try property(other, Units("has".utf16))
        guard isCallable(has) else { throw typeError("Set.prototype.\(method) expects other.has to be callable") }
        let keys = try property(other, Units("keys".utf16))
        guard isCallable(keys) else { throw typeError("Set.prototype.\(method) expects other.keys to be callable") }
        let count = Double(store.count)
        if method == "isSubsetOf" && count > size || method == "isSupersetOf" && count < size { return .bool(false) }
        let iterateOwn = method == "isSubsetOf" || (count <= size && ["isDisjointFrom", "difference", "intersection"].contains(method))
        let result: KeyedCollection
        if iterateOwn {
            result = method == "difference" ? store.copy() : KeyedCollection(.set)
            var index = 0
            let source = method == "difference" ? result : store
            while let entry = source.next(&index) {
                let found = try invokeCallback(has, receiver: other, arguments: [entry.key]).booleanValue(in:self)
                switch method {
                case "isSubsetOf": if !found { return .bool(false) }
                case "isDisjointFrom": if found { return .bool(false) }
                case "intersection": if found { try result.insert(entry.key, .undefined) }
                default: if found { result.remove(entry.key) }
                }
            }
        } else {
            let difference = method == "difference" ? store.copy() : nil
            let obj = try invokeCallback(keys, receiver: other, arguments: [])
            let generic = method == "union" || method == "intersection"
            let invalidNext = generic ? "Type error" : "Set.prototype." + method + " expects other.keys().next to be callable"
            guard !obj.same(.null), !obj.same(.undefined) else { throw nonObjectArgumentError(obj) }
            let advance = try property(obj, Units("next".utf16))
            guard isCallable(advance) else { throw typeError(invalidNext) }
            let it = Iteration(source: .protocolIterator(obj, advance))
            // difference takes its snapshot before calling keys; union and symmetricDifference after.
            result = difference ?? (method == "union" || method == "symmetricDifference" ? store.copy() : KeyedCollection(.set))
            while let k = try next(it) {
                let present = store.lookup(k) != nil
                switch method {
                case "isSupersetOf", "isDisjointFrom":
                    if present == (method == "isDisjointFrom") { try close(it); return .bool(false) }
                case "difference": result.remove(k)
                case "intersection": if present { try result.insert(k, .undefined) }
                case "symmetricDifference":
                    if present { result.remove(k) } else { try result.insert(k, .undefined) }
                default: try result.insert(k, .undefined)
                }
            }
        }
        if method.hasPrefix("is") { return .bool(true) }
        return allocate(HeapObject(collection: result, prototype: prototypes["Set"]))
    }

    func groupItems(_ name: String, _ args: [Value]) throws -> Value {
        let items = args.first ?? .undefined, callback = args.dropFirst().first ?? .undefined
        guard !items.same(.null), !items.same(.undefined) else {
            throw typeError(name + " requires that the first argument not be null or undefined")
        }
        guard isCallable(callback) else { throw typeError(name + " requires that the second argument must be a function") }
        let method = try property(items, .symbol(.wellKnown("iterator")))
        guard isCallable(method) else {
            throw typeError(name + " requires that the property of the first argument, items[Symbol.iterator] be a function")
        }
        let groups = KeyedCollection(.map)
        let it = try iteration(items, method:method)
        var index = 0
        while let item = try next(it) {
            do {
                let raw = try invokeCallback(callback, receiver: .undefined, arguments: [item, .number(Double(index))])
                let key = try name == "Map.groupBy" ? raw : propertyKey(raw).value
                if let entry = groups.lookup(key), let id = objectID(entry.value), let n = heap[id].arrayLength {
                    try createDataProperty(id, indexedKey(Int(n)), item)
                } else { try groups.insert(key, makeArray([item])) }
                index += 1
            } catch { _ = try? close(it); throw error }
        }
        if name == "Map.groupBy" { return allocate(HeapObject(collection: groups, prototype: prototypes["Map"])) }
        var result = HeapObject(), pos = 0
        while let entry = groups.next(&pos) { result.set(try propertyKey(entry.key), entry.value) }
        return allocate(result)
    }
}


extension JavaScriptRealm {
    func runFinalizers() throws {
        guard !runningCleanup else { return }
        runningCleanup = true
        defer { runningCleanup = false }
        while let id = cleanupTasks.last, let registry = heap[id].finalizationRegistry {
            if let held = registry.takeCleared() {
                _ = try invokeCallback(registry.cleanup,receiver:.undefined,arguments:[held],hostTask:true)
            } else {
                registry.cleanupScheduled = false
                cleanupTasks.removeLast()
                try drainJobs()
                clearKeptObjects()
            }
        }
    }
}

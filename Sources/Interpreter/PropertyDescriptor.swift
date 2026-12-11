struct PropertyDescriptor {
    var enumerable: Bool?
    var configurable: Bool?
    var writable: Bool?
    var value: Value?
    var getter: Value?
    var setter: Value?

    var isAccessor: Bool { getter != nil || setter != nil }
    var isData: Bool { value != nil || writable != nil }
}

func sameValue(_ a: Value, _ b: Value) -> Bool {
    if case .number(let x) = a, case .number(let y) = b {
        return x.bitPattern == y.bitPattern || (x.isNaN && y.isNaN)
    }
    return a.same(b)
}

extension JavaScriptRealm {
    func descriptor(from value: Value) throws -> PropertyDescriptor {
        guard objectID(value) != nil else { throw typeError("Property description must be an object.") }
        func field(_ name: String) throws -> Value? {
            let key = Units(name.utf16)
            return try hasProperty(value, key) ? property(value, key) : nil
        }
        var desc = PropertyDescriptor()
        desc.enumerable = try field("enumerable")?.booleanValue(in:self)
        desc.configurable = try field("configurable")?.booleanValue(in:self)
        desc.value = try field("value")
        desc.writable = try field("writable")?.booleanValue(in:self)
        desc.getter = try field("get")
        if let get = desc.getter, !get.same(.undefined) && !isCallable(get) { throw typeError("Getter must be a function.") }
        desc.setter = try field("set")
        if let set = desc.setter, !set.same(.undefined) && !isCallable(set) { throw typeError("Setter must be a function.") }
        if desc.isAccessor && desc.isData {
            let field = desc.value == nil ? "writable" : "value"
            throw typeError("Invalid property.  '" + field + "' present on property with getter or setter.")
        }
        return desc
    }

    func describe(_ id: Int, _ key: PropertyKey) throws -> Value {
        if heap[id].moduleBindings != nil || heap[id].indexedHost != nil || heap[id].accessors[key]?.isHostValue == true || heap[id].virtualGetter?.key == key { return try ownDescriptor(id, key).map(descriptorObject) ?? .undefined }
        if let p = heap[id].proxy { return try proxyOperation(p, "getOwnPropertyDescriptor", [key.value]) }
        guard let v = heap[id].ownValue(key) else { return .undefined }
        var desc = HeapObject(prototype: prototypes["Object"])
        if let pair = heap[id].accessors[key] {
            desc.set(Units("get".utf16), pair.getter)
            desc.set(Units("set".utf16), pair.setter)
        } else {
            desc.set(Units("value".utf16), v)
            desc.set(Units("writable".utf16), .bool(!heap[id].readOnly.contains(key)))
        }
        desc.set(Units("enumerable".utf16), .bool(!heap[id].nonEnumerable.contains(key)))
        desc.set(Units("configurable".utf16), .bool(!heap[id].permanent.contains(key)))
        return allocate(desc)
    }

    func arrayLengthValue(_ value: Value) throws -> Value {
        let length = try uint32(numberValue(value)), numeric = try numberValue(value)
        guard numeric == Double(length) else { throw rangeError("Invalid array length") }
        return .number(Double(length))
    }

    @discardableResult
    func defineOwn(_ id: Int, _ key: PropertyKey, _ desc: PropertyDescriptor, throwing: Bool = true) throws -> Bool {
        func reject(_ reason: @autoclosure () -> String) throws -> Bool {
            if throwing { throw typeError(reason()) }
            return false
        }
        if heap.read(id,{ $0.wasmAggregate }) != nil { return try reject("Cannot define property for WebAssembly GC object") }
        if let entry = heap[id].virtualGetter, entry.key == key {
            if desc.isData || desc.enumerable == true || desc.configurable == true ||
                desc.getter.map({ !$0.same(entry.getter) }) == true || desc.setter.map({ !$0.same(.undefined) }) == true {
                return try reject("Attempting to change access mechanism for an unconfigurable property.")
            }
            return true
        }
        observeClassName(id,key)
        if let p = heap.read(id,{ $0.proxy }) {
            return try proxyOperation(p, "defineProperty", [key.value, descriptorObject(desc)], throwing: throwing).booleanValue(in:self)
        }
        if heap.read(id,{ $0.indexedHost }) != nil && arrayIndex(key) != nil { return try reject("Cannot set indexed properties on this object") }
        if heap.read(id,{ $0.deferredModule }) != nil { try ensureDeferredEvaluation(id,key:key) }
        if let bindings = heap.read(id,{ $0.moduleBindings }), case .string(let k) = key {
            guard let binding = bindings[k] else { return try reject("Attempting to define property on object that is not extensible.") }
            if desc.isAccessor { return try reject("Cannot change module namespace object's binding to accessor") }
            if desc.writable == false { return try reject("Cannot change module namespace object's binding to non-writable attribute") }
            if desc.enumerable == false { return try reject("Cannot replace module namespace object's binding with non-enumerable attribute") }
            if desc.configurable == true { return try reject("Cannot replace module namespace object's binding with configurable attribute") }
            if let value = desc.value, try !sameValue(value,moduleValue(binding)) {
                return try reject("Cannot replace module namespace object's binding's value")
            }
            return true
        }
        if let v = heap.read(id,{ $0.view }), v.kind != nil, let i = numericIndex(key) {
            guard i >= 0, i < Int(UInt32.max) else { return try reject("Attempting to store canonical numeric string property on a typed array") }
            func invalid(_ kind: String) -> String { "Attempting to store " + kind + " property on a typed array at index: " + String(i) }
            if v.store.detached { return try reject("Underlying ArrayBuffer has been detached from the view or out-of-bounds") }
            guard i < v.length else { return try reject(invalid("out-of-bounds")) }
            if desc.isAccessor { return try reject(invalid("accessor")) }
            if desc.configurable == false { return try reject(invalid("non-configurable")) }
            if desc.enumerable == false { return try reject(invalid("non-enumerable")) }
            if desc.writable == false { return try reject(invalid("non-writable")) }
            if let value = desc.value { try writeElement(v, i, value) }
            return true
        }
        let lengthKey = PropertyKey.string(Units("length".utf16))
        var nextValue = desc.value
        if heap.read(id,{ $0.arrayLength }) != nil && key == lengthKey, let v = nextValue {
            nextValue = try arrayLengthValue(v)
        }
        let stored = heap.read(id,{ $0.accessors[key] })
        let previous: Value?
        if let stored, stored.isHostValue {
            previous = try readAccessor(stored.getter, receiver:objectValue(id))
        } else {
            previous = heap.read(id,{ $0.argumentMap?[key]?.value }) ?? heap.read(id,{ $0.values[key] })
        }
        if previous == nil && !heap.read(id,{ $0.extensible }) { return try reject("Attempting to define property on object that is not extensible.") }
        let pair = stored?.isHostValue == true ? nil : stored
        if previous != nil && heap[id].permanent.contains(key) {
            if desc.configurable == true { return try reject("Attempting to change configurable attribute of unconfigurable property.") }
            if desc.enumerable == heap[id].nonEnumerable.contains(key) { return try reject("Attempting to change enumerable attribute of unconfigurable property.") }
            if pair != nil && desc.isData || pair == nil && desc.isAccessor { return try reject("Attempting to change access mechanism for an unconfigurable property.") }
            if let pair {
                if let get = desc.getter, !sameValue(get, pair.getter) { return try reject("Attempting to change the getter of an unconfigurable property.") }
                if let set = desc.setter, !sameValue(set, pair.setter) { return try reject("Attempting to change the setter of an unconfigurable property.") }
            } else if heap[id].readOnly.contains(key) {
                if desc.writable == true { return try reject("Attempting to change writable attribute of unconfigurable property.") }
                if let v = nextValue, let previous, !sameValue(v, previous) { return try reject("Attempting to change value of a readonly property.") }
            }
        }
        if let watches = heap[id].regExpPropertyWatches, watches.contains(where: { $0.keys.contains(key) }) {
            if let previous {
                let same = desc.enumerable.map { $0 == !heap[id].nonEnumerable.contains(key) } ?? true
                let configurable = desc.configurable.map { $0 == !heap[id].permanent.contains(key) } ?? true
                let writable = desc.writable.map { pair == nil && $0 == !heap[id].readOnly.contains(key) } ?? true
                let data = desc.value.map { pair == nil && sameValue($0,previous) } ?? true
                let get = desc.getter.map { value in pair.map { sameValue(value,$0.getter) } == true } ?? true
                let set = desc.setter.map { value in pair.map { sameValue(value,$0.setter) } == true } ?? true
                if same && configurable && writable && data && get && set { return true }
            }
            for watch in watches where watch.keys.contains(key) { watch.changes.invalidate() }
        }
        if let length = heap[id].arrayLength {
            if let i = arrayIndex(key), i >= length {
                guard !heap[id].readOnly.contains(lengthKey) else { return try reject("Attempting to define numeric property on array with non-writable length property.") }
                heap.update(id) { object in
                    object.arrayLength = i + 1
                    object.set(lengthKey, .number(Double(i) + 1))
                }
            }
            if key == lengthKey, case .number(let n) = nextValue, UInt32(n) < length {
                let actual = heap[id].truncateIndices(to: UInt32(n))
                if actual != UInt32(n) {
                    heap[id].arrayLength = actual
                    heap[id].set(lengthKey, .number(Double(actual)))
                    if desc.writable == false { heap[id].readOnly.insert(key) }
                    return try reject("Unable to delete property.")
                }
            }
            if key == lengthKey, case .number(let n) = nextValue { heap[id].arrayLength = UInt32(n) }
        }
        heap.update(id) { object in
            if (desc.isAccessor || desc.writable == false), let cell = object.argumentMap?.removeValue(forKey:key) {
                if let nextValue { cell.value = nextValue }
            }
            if desc.isAccessor {
                var updated = pair ?? Accessor()
                if let g = desc.getter { updated.getter = g }
                if let s = desc.setter { updated.setter = s }
                object.set(key, .undefined)
                object.accessors[key] = updated
                object.readOnly.remove(key)
            } else if desc.isData || previous == nil {
                object.set(key, nextValue ?? (pair == nil ? previous : nil) ?? .undefined)
                let writable = desc.writable ?? (previous != nil && pair == nil && !object.readOnly.contains(key))
                if writable { object.readOnly.remove(key) } else { object.readOnly.insert(key) }
            }
            for (attribute, field) in [(desc.enumerable, \HeapObject.nonEnumerable), (desc.configurable, \HeapObject.permanent)] {
                if let enabled = attribute {
                    if enabled { object[keyPath:field].remove(key) } else { object[keyPath:field].insert(key) }
                } else if previous == nil { object[keyPath:field].insert(key) }
            }
        }
        return true
    }
}

extension JavaScriptRealm {
    func requireObject(_ value: Value) throws -> Value {
        guard !value.same(.null), !value.same(.undefined) else { throw nonObjectArgumentError(value) }
        return objectID(value) == nil ? box(value) : value
    }

    func box(_ value: Value) -> Value {
        var obj = HeapObject(prototype: prototype(of: value), boxed: value)
        if case .string(let text) = value {
            for (i, unit) in text.enumerated() {
                let key = Units(String(i).utf16)
                obj.set(key, .string([unit]))
                obj.readOnly.insert(key)
                obj.permanent.insert(key)
            }
            let length = Units("length".utf16)
            obj.hidden("length", .number(Double(text.count)))
            obj.readOnly.insert(length)
            obj.permanent.insert(length)
        }
        return allocate(obj)
    }

    func defineProperties(_ id: Int, from value: Value) throws {
        let obj = try requireObject(value)
        guard let from = objectID(obj) else { throw InterpreterFault.invalidProgram }
        var properties: [(PropertyKey, PropertyDescriptor)] = []
        for key in try ownPropertyKeys(from) where try ownEnumerable(from, key) {
            properties.append(try (key, descriptor(from: property(obj, key))))
        }
        for (key, descriptor) in properties { try defineOwn(id, key, descriptor) }
    }

    @discardableResult
    func changePrototype(_ id: Int, to parent: Int?, throwing: Bool = true) throws -> Bool {
        func reject(_ message: String) throws -> Bool {
            if throwing { throw typeError(message) }
            return false
        }
        if heap[id].wasmAggregate != nil { return try reject("Cannot set prototype of WebAssembly GC object") }
        if let p = heap[id].proxy {
            if try proxyOperation(p, "setPrototypeOf", [parent.map(objectValue) ?? .null]).booleanValue(in:self) { return true }
            return try reject("Proxy 'setPrototypeOf' returned false indicating it could not set the prototype value. The operation was expected to succeed")
        }
        if heap[id].prototype == parent { return true }
        guard id != realmRecords[heap[id].realmID].prototypes["Object"], heap[id].moduleBindings == nil else { return try reject("Cannot set prototype of immutable prototype object") }
        guard heap[id].extensible else { return try reject("Attempted to assign to readonly property.") }
        var next = parent
        while let i = next {
            guard i != id else { return try reject("cyclic __proto__ value") }
            if heap[i].proxy != nil { break }
            next = heap[i].prototype
        }
        if heap[id].regexp != nil { heap[id].customizedRegExp = true }
        heap[id].regExpPropertyWatches?.forEach { if $0.watchesParent { $0.changes.invalidate() } }
        heap[id].prototype = parent
        return true
    }
}

extension JavaScriptRealm {
    func restObject(_ value: Value, excluding keys: Set<PropertyKey>) throws -> Value {
        let base = try requireObject(value)
        let result = allocate(HeapObject(prototype: prototypes["Object"]))
        guard let source = objectID(base), let dest = objectID(result) else { throw InterpreterFault.invalidProgram }
        for key in try ownPropertyKeys(source) where try !keys.contains(key) && ownEnumerable(source, key) {
            try createDataProperty(dest, key, property(base, key))
        }
        return result
    }
}

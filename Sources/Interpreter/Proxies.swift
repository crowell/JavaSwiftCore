final class JSProxy {
    var pair: (target: Value, handler: Value)?
    let callable: Bool, constructible: Bool
    init(target: Value, handler: Value, callable: Bool, constructible: Bool) {
        pair = (target, handler)
        self.callable = callable
        self.constructible = constructible
    }
}

extension PropertyDescriptor {
    var complete: PropertyDescriptor {
        var d = self
        d.enumerable = enumerable ?? false; d.configurable = configurable ?? false
        if isAccessor { d.getter = getter ?? .undefined; d.setter = setter ?? .undefined }
        else { d.value = value ?? .undefined; d.writable = writable ?? false }
        return d
    }

    func compatible(with old: PropertyDescriptor?, extensible: Bool) -> Bool {
        guard let old else { return extensible }
        if old.configurable == true { return true }
        if configurable == true || enumerable.map({ $0 != old.enumerable }) == true { return false }
        if isAccessor && old.isData || isData && old.isAccessor { return false }
        if old.isAccessor {
            if let getter, !sameValue(getter, old.getter ?? .undefined) { return false }
            if let setter, !sameValue(setter, old.setter ?? .undefined) { return false }
        } else if old.writable == false {
            if writable == true { return false }
            if let value, !sameValue(value, old.value ?? .undefined) { return false }
        }
        return true
    }
}

extension JavaScriptRealm {
    func makeProxy(_ args: [Value], revocable: Bool) throws -> Value {
        guard let target = args.first, objectID(target) != nil else { throw typeError("A Proxy's 'target' should be an Object") }
        guard args.count >= 2, objectID(args[1]) != nil else { throw typeError("A Proxy's 'handler' should be an Object") }
        let data = JSProxy(target: args[0], handler: args[1], callable: isCallable(args[0]), constructible: isConstructor(args[0]))
        let value = allocate(HeapObject(proxy: data))
        guard revocable else { return value }
        var obj = HeapObject(prototype: prototypes["Object"])
        obj.set(Units("proxy".utf16), value)
        obj.set(Units("revoke".utf16), nativeClosure(length: 0) { _, _, _ in data.pair = nil; return .undefined })
        return allocate(obj)
    }

    func descriptorObject(_ d: PropertyDescriptor) -> Value {
        var obj = HeapObject(prototype: prototypes["Object"])
        if let v = d.value { obj.set(Units("value".utf16), v) }
        if let b = d.writable { obj.set(Units("writable".utf16), .bool(b)) }
        if let v = d.getter { obj.set(Units("get".utf16), v) }
        if let v = d.setter { obj.set(Units("set".utf16), v) }
        if let b = d.enumerable { obj.set(Units("enumerable".utf16), .bool(b)) }
        if let b = d.configurable { obj.set(Units("configurable".utf16), .bool(b)) }
        return allocate(obj)
    }

    func ownDescriptor(_ id: Int, _ key: PropertyKey) throws -> PropertyDescriptor? {
        if heap[id].deferredModule != nil { try ensureDeferredEvaluation(id,key:key) }
        observeClassName(id,key)
        if let p = heap[id].proxy {
            let value = try proxyOperation(p, "getOwnPropertyDescriptor", [key.value])
            return try value.same(.undefined) ? nil : descriptor(from: value)
        }
        if case .string(let k) = key, let b = heap[id].moduleBindings?[k] {
            return try PropertyDescriptor(enumerable: true, configurable: false, writable: true, value: moduleValue(b))
        }
        if let host = heap[id].indexedHost, let index = arrayIndex(key), let value = host.item(index) {
            return PropertyDescriptor(enumerable: true, configurable: true, writable: false, value: value)
        }
        if let entry = heap[id].virtualGetter, entry.key == key {
            return PropertyDescriptor(enumerable:false,configurable:false,getter:entry.getter,setter:.undefined)
        }
        guard let v = heap[id].ownValue(key) else { return nil }
        var d = PropertyDescriptor(enumerable: !heap[id].nonEnumerable.contains(key), configurable: !heap[id].permanent.contains(key))
        if let pair = heap[id].accessors[key], pair.isHostValue {
            d.value = try readAccessor(pair.getter, receiver:objectValue(id))
            d.writable = !heap[id].readOnly.contains(key)
        } else if let pair = heap[id].accessors[key] { d.getter = pair.getter; d.setter = pair.setter }
        else { d.value = v; d.writable = !heap[id].readOnly.contains(key) }
        return d
    }

    func ownEnumerable(_ id: Int, _ key: PropertyKey) throws -> Bool {
        if heap[id].virtualGetter?.key == key { return false }
        if heap[id].proxy != nil || heap[id].moduleBindings != nil { return try ownDescriptor(id, key)?.enumerable == true }
        if heap[id].indexedHost?.contains(key) == true { return true }
        return heap[id].ownValue(key) != nil && !heap[id].nonEnumerable.contains(key)
    }

    private func keyList(_ list: Value) throws -> [PropertyKey] {
        guard objectID(list) != nil else { throw typeError("Proxy handler's 'ownKeys' method must return an object") }
        let n = try numberValue(property(list,Units("length".utf16))).rounded(.towardZero)
        guard n > 0 else { return [] }
        guard n <= 100_000 else { throw Problem.limit("array operation length") }
        return try (0..<Int(n)).map { i in
            switch try property(list,indexedKey(i)) {
            case .string(let s): return .string(s)
            case .symbol(let s): return .symbol(s)
            default: throw typeError("Proxy handler's 'ownKeys' method must return an array-like object containing only Strings and Symbols")
            }
        }
    }
    func ownPropertyKeys(_ id: Int) throws -> [PropertyKey] {
        if heap[id].deferredModule != nil { try ensureDeferredEvaluation(id) }
        heap[id].classDefinition?.pendingComputedName = nil
        if let p = heap[id].proxy { return try keyList(proxyOperation(p, "ownKeys", [])) }
        if let host = heap[id].indexedHost {
            let count = host.length()
            guard count <= 100_000 else { throw Problem.limit("array operation length") }
            return try (0..<Int(count)).map(indexedKey) + heap[id].ownKeys
        }
        return try heap[id].ownKeys
    }
    func extensibleObject(_ id: Int) throws -> Bool {
        if let p = heap[id].proxy { return try proxyOperation(p, "isExtensible", []).booleanValue(in:self) }
        return heap[id].extensible
    }
    func objectPrototype(_ value: Value) throws -> Int? {
        if let id = objectID(value), let p = heap[id].proxy { return try objectID(proxyOperation(p, "getPrototypeOf", [])) }
        return prototype(of: value)
    }
    func isArray(_ value: Value, caller: String? = nil) throws -> Bool {
        var obj = value
        while let id = objectID(obj) {
            guard let p = heap[id].proxy else { return heap[id].arrayLength != nil }
            guard let pair = p.pair else {
                if let caller { throw typeError(caller + " cannot be called on a Proxy that has been revoked") }
                throw Problem.js("TypeError")
            }
            obj = pair.target
        }
        return false
    }

    func callProxy(_ p: JSProxy, owner: Int, caller: Int, receiver: Value, arguments: [Value], newTarget: Value?) throws -> Value {
        let previous = activeRealm
        activeRealm = owner
        defer { activeRealm = previous }
        guard let (target,handler) = p.pair else {
            if newTarget != nil { activeRealm = caller }
            throw typeError("Proxy has already been revoked. No more operations are allowed to be performed on it")
        }
        guard proxyDepth < 64 else { throw stackOverflow() }
        proxyDepth += 1
        defer { proxyDepth -= 1 }
        let name = newTarget == nil ? "apply" : "construct"
        let trap = try property(handler,Units(name.utf16))
        if trap.same(.undefined) || trap.same(.null) {
            return try invokeCallback(target,receiver:receiver,arguments:arguments,newTarget:newTarget)
        }
        guard isCallable(trap) else { throw typeError("'" + name + "' property of a Proxy's handler should be callable") }
        let list = makeArray(arguments)
        let args = newTarget.map { [target,list,$0] } ?? [target,receiver,list]
        let result = try invokeCallback(trap,receiver:handler,arguments:args)
        if newTarget != nil && objectID(result) == nil {
            activeRealm = caller
            throw typeError("Result from Proxy handler's 'construct' method should be an object")
        }
        return result
    }

    // args are the internal method operands following the target. Keys have already
    // gone through ToPropertyKey, and descriptors contain only the supplied fields.
    func proxyOperation(_ p: JSProxy, _ op: String, _ args: [Value], throwing: Bool = false) throws -> Value {
        guard let (target, handler) = p.pair, let id = objectID(target) else { throw typeError("Proxy has already been revoked. No more operations are allowed to be performed on it") }
        guard proxyDepth < 64 else { throw Problem.js("RangeError") }
        proxyDepth += 1
        defer { proxyDepth -= 1 }
        let fn = try property(handler, Units(op.utf16))
        if fn.same(.undefined) || fn.same(.null) { return try reflect("Reflect." + op, [target] + args, throwing: throwing) }
        guard isCallable(fn) else { throw typeError("'" + op + "' property of a Proxy's handler should be callable") }
        // The trap can mutate the descriptor object it receives. Its return
        // value is checked against the original internal descriptor.
        let input = try op == "defineProperty" ? descriptor(from:args[1]) : nil
        let result = try invokeCallback(fn, receiver: handler, arguments: [target] + args)
        switch op {
        case "isExtensible":
            guard try extensibleObject(id) == result.booleanValue(in:self) else { throw typeError(result.booleanValue(in:self) ? "Proxy object's 'isExtensible' trap returned true when the target is non-extensible. It should have returned false" : "Proxy object's 'isExtensible' trap returned false when the target is extensible. It should have returned true") }
            return .bool(result.booleanValue(in:self))
        case "preventExtensions":
            if result.booleanValue(in:self), try extensibleObject(id) { throw typeError("Proxy's 'preventExtensions' trap returned true even though its target is extensible. It should have returned false") }
            return .bool(result.booleanValue(in:self))
        case "getPrototypeOf", "setPrototypeOf":
            if op == "getPrototypeOf", !result.same(.null) && objectID(result) == nil { throw typeError("Proxy handler's 'getPrototypeOf' trap should either return an object or null") }
            if op == "setPrototypeOf" && !result.booleanValue(in:self) { return .bool(false) }
            if try !extensibleObject(id) {
                let parent = try objectPrototype(target).map(objectValue) ?? .null
                guard parent.same(op == "getPrototypeOf" ? result : args[0]) else { throw typeError(op == "getPrototypeOf" ? "Proxy's 'getPrototypeOf' trap for a non-extensible target should return the same value as the target's prototype" : "Proxy 'setPrototypeOf' trap returned true when its target is non-extensible and the new prototype value is not the same as the current prototype value. It should have returned false") }
            }
            return op == "getPrototypeOf" ? result : .bool(true)
        case "ownKeys":
            let keys = try keyList(result), reported = Set(keys)
            guard keys.count == reported.count else { throw typeError("Proxy handler's 'ownKeys' trap result must not contain any duplicate names") }
            let extensible = try extensibleObject(id), existing = try ownPropertyKeys(id)
            var fixed = Set<PropertyKey>()
            for key in existing where try ownDescriptor(id,key)?.configurable == false { fixed.insert(key) }
            for key in existing where fixed.contains(key) && !reported.contains(key) {
                throw typeError("Proxy object's 'target' has the non-configurable property '" + key.diagnosticName + "' that was not in the result from the 'ownKeys' trap")
            }
            if !extensible {
                if let key = existing.first(where:{ !reported.contains($0) }) {
                    throw typeError("Proxy object's non-extensible 'target' has configurable property '" + key.diagnosticName + "' that was not in the result from the 'ownKeys' trap")
                }
                if existing.count != reported.count { throw typeError("Proxy handler's 'ownKeys' method returned a key that was not present in its non-extensible target") }
            }
            return makeArray(keys.map(\.value))
        default: break
        }
        let key = try propertyKey(args[0])
        if ["has", "deleteProperty", "defineProperty", "set"].contains(op) {
            if op == "has" && result.booleanValue(in:self) { return .bool(true) }
            if op != "has" && !result.booleanValue(in:self) {
                if throwing && op == "set" {
                    throw typeError("Proxy object's 'set' trap returned falsy value for property '" + key.diagnosticName + "'")
                }
                if throwing && op == "defineProperty" {
                    throw typeError("Proxy's 'defineProperty' trap returned falsy value for property '" + key.diagnosticName + "'")
                }
                return .bool(false)
            }
        }
        if op == "getOwnPropertyDescriptor" && !result.same(.undefined) && objectID(result) == nil { throw typeError("result of 'getOwnPropertyDescriptor' call should either be an Object or undefined") }
        let old = try ownDescriptor(id, key)
        switch op {
        case "has", "deleteProperty":
            if let old {
                guard old.configurable == true else { throw typeError(op == "has" ? "Proxy 'has' must return 'true' for non-configurable properties" : "Proxy handler's 'deleteProperty' method should return false when the target's property is not configurable") }
                guard try extensibleObject(id) else { throw typeError(op == "has" ? "Proxy 'has' must return 'true' for a non-extensible 'target' object with a configurable property" : "Proxy handler's 'deleteProperty' method should return false when the target has property and is not extensible") }
            }
            return .bool(op == "deleteProperty")
        case "get", "set":
            if let old, old.configurable == false {
                let v = op == "get" ? result : args[1]
                if old.writable == false && !sameValue(v, old.value ?? .undefined) { throw typeError(op == "get" ? "Proxy handler's 'get' result of a non-configurable and non-writable property should be the same value as the target's property" : "Proxy handler's 'set' on a non-configurable and non-writable property on 'target' should either return false or be the same value already on the 'target'") }
                if old.isAccessor {
                    if op == "get" && old.getter?.same(.undefined) == true && !v.same(.undefined) { throw typeError("Proxy handler's 'get' result of a non-configurable accessor property without a getter should be undefined") }
                    if op == "set" && old.setter?.same(.undefined) == true { throw typeError("Proxy handler's 'set' method on a non-configurable accessor property without a setter should return false") }
                }
            }
            return op == "get" ? result : .bool(true)
        case "getOwnPropertyDescriptor", "defineProperty":
            if op == "getOwnPropertyDescriptor" && result.same(.undefined) {
                guard let old else { return .undefined }
                guard old.configurable == true else { throw typeError("When the result of 'getOwnPropertyDescriptor' is undefined the target must be configurable") }
                guard try extensibleObject(id) else { throw typeError("When 'getOwnPropertyDescriptor' returns undefined, the 'target' of a Proxy should be extensible") }
                return .undefined
            }
            let extensible = try extensibleObject(id)
            let d = try input ?? descriptor(from:result).complete
            if !d.compatible(with:old,extensible:extensible) {
                if input == nil { throw typeError("Result from 'getOwnPropertyDescriptor' fails the IsCompatiblePropertyDescriptor test") }
                throw typeError(old == nil ? "Proxy's 'defineProperty' trap returned true even though getOwnPropertyDescriptor of the Proxy's target returned undefined and the target is non-extensible" : "Proxy's 'defineProperty' trap did not define a property on its target that is compatible with the trap's input descriptor")
            }
            if d.configurable == false && old?.configurable != false {
                if input == nil { throw typeError("Result from 'getOwnPropertyDescriptor' can't be non-configurable when the 'target' doesn't have it as an own property or if it is a configurable own property on 'target'") }
                throw typeError(old == nil ? "Proxy's 'defineProperty' trap returned true for a non-configurable field even though getOwnPropertyDescriptor of the Proxy's target returned undefined" : "Proxy's 'defineProperty' trap did not define a non-configurable property on its target even though the input descriptor to the trap said it must do so")
            }
            if d.writable == false && old?.configurable == false && old?.writable == true {
                throw typeError(input == nil ? "Result from 'getOwnPropertyDescriptor' can't be non-configurable and non-writable when the target's property is writable" : "Proxy's 'defineProperty' trap returned true for a non-writable input descriptor when the target's property is non-configurable and writable")
            }
            return op == "defineProperty" ? .bool(true) : descriptorObject(d)
        default: throw InterpreterFault.invalidProgram
        }
    }
}

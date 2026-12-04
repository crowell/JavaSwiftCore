extension JavaScriptRealm {
    func installReflect() {
        var reflect = HeapObject(prototype: prototypes["Object"])
        for name in ["apply", "construct", "defineProperty", "deleteProperty", "get", "getOwnPropertyDescriptor",
                     "getPrototypeOf", "has", "isExtensible", "ownKeys", "preventExtensions", "set", "setPrototypeOf"] {
            reflect.hidden(name, builtin("Reflect." + name))
        }
        let value = allocate(reflect)
        heap[global].hidden("Reflect", value)
        if let id = objectID(value) { setTag(id, "Reflect") }
    }

    func reflect(_ name: String, _ args: [Value], throwing: Bool = false) throws -> Value {
        let target = args.first ?? .undefined
        if name == "Reflect.construct", !isConstructor(target) { throw typeError(name + " requires the first argument be a constructor") }
        if name == "Reflect.apply", !isCallable(target) { throw typeError(name + " requires the first argument be a function") }
        guard let id = objectID(target) else { throw typeError(name + " requires the first argument be an object") }
        let second = args.count > 1 ? args[1] : .undefined
        let third = args.count > 2 ? args[2] : .undefined
        if let p = heap[id].proxy, ["Reflect.ownKeys","Reflect.preventExtensions","Reflect.isExtensible","Reflect.getPrototypeOf","Reflect.setPrototypeOf"].contains(name) {
            if name == "Reflect.setPrototypeOf", !second.same(.null) && objectID(second) == nil { throw Problem.js("TypeError") }
            return try proxyOperation(p, String(name.dropFirst(8)), name == "Reflect.setPrototypeOf" ? [second] : [])
        }
        switch name {
        case "Reflect.apply":
            guard objectID(third) != nil else { throw typeError(name + " requires the third argument be an object") }
            return try invokeCallback(target, receiver: second, arguments: arrayValues(third))
        case "Reflect.construct":
            let newTarget = args.count > 2 ? third : target
            guard isConstructor(newTarget) else { throw typeError(name + " requires the third argument be a constructor if present") }
            guard objectID(second) != nil else { throw typeError(name + " requires the second argument be an object") }
            return try invokeCallback(target, receiver: .undefined, arguments: arrayValues(second), newTarget: newTarget)
        case "Reflect.getPrototypeOf": return heap[id].prototype.map(objectValue) ?? .null
        case "Reflect.isExtensible": return .bool(heap[id].extensible)
        case "Reflect.preventExtensions":
            if heap[id].wasmAggregate != nil { throw typeError("Cannot run preventExtensions operation on WebAssembly GC object") }
            if heap[id].view?.variableElements == true { return .bool(false) }
            heap[id].extensible = false; return .bool(true)
        case "Reflect.setPrototypeOf":
            guard second.same(.null) || objectID(second) != nil else { throw typeError("Reflect.setPrototypeOf requires the second argument be either an object or null") }
            return try .bool(changePrototype(id,to:objectID(second),throwing:false))
        case "Reflect.ownKeys": return try makeArray(ownPropertyKeys(id).map(\.value))
        default: break
        }
        let key = try propertyKey(second)
        if let p = heap[id].proxy {
            let op = String(name.dropFirst(8))
            var operands = [key.value]
            if op == "get" { operands.append(args.count > 2 ? third : target) }
            if op == "set" { operands += [third, args.count > 3 ? args[3] : target] }
            if op == "defineProperty" { operands.append(try descriptorObject(descriptor(from: third))) }
            return try proxyOperation(p, op, operands, throwing: throwing)
        }
        switch name {
        case "Reflect.get": return try property(target, key, receiver: args.count > 2 ? third : target)
        case "Reflect.has": return try .bool(hasProperty(target, key))
        case "Reflect.deleteProperty":
            if heap[id].wasmAggregate != nil { throw typeError("Cannot delete property for WebAssembly GC object") }
            observeClassName(id,key)
            if heap[id].deferredModule != nil { try ensureDeferredEvaluation(id,key:key) }
            guard !heap[id].permanent.contains(key), !heap[id].elementExists(key) else { return .bool(false) }
            heap[id].remove(key)
            return .bool(true)
        case "Reflect.getOwnPropertyDescriptor": return try describe(id, key)
        case "Reflect.defineProperty":
            let desc = try descriptor(from: third)
            return try .bool(defineOwn(id, key, desc, throwing: throwing))
        case "Reflect.set":
            func readonly() throws -> Value {
                if throwing { throw typeError("Attempted to assign to readonly property.") }
                return .bool(false)
            }
            let receiver = args.count > 3 ? args[3] : target
            var owner: Int? = id
            while let i = owner {
                if heap[i].wasmAggregate != nil { throw typeError("Cannot set property for WebAssembly GC object") }
                if heap[i].moduleBindings != nil { return try readonly() }
                if let p = heap[i].proxy { return try proxyOperation(p, "set", [key.value, third, receiver], throwing: throwing) }
                if let view = heap[i].view, view.kind != nil, let index = numericIndex(key) {
                    if receiver.same(objectValue(i)) { try writeElement(view, index, third); return .bool(true) }
                    if index < 0 || index >= view.length { return .bool(true) }
                    break
                }
                if heap[i].indexedHost?.contains(key) == true { return try readonly() }
                if let pair = heap[i].accessors[key] {
                    if pair.isHostValue {
                        if heap[i].readOnly.contains(key) { return try readonly() }
                        break
                    }
                    guard !pair.setter.same(.undefined) else { return try readonly() }
                    _ = try invokeCallback(pair.setter, receiver: receiver, arguments: [third])
                    return .bool(true)
                }
                if heap[i].values[key] != nil {
                    if i != id && receiver.same(target) && heap[i].boxedStringIndex(key) { break }
                    if heap[i].readOnly.contains(key) { return try readonly() }
                    break
                }
                owner = heap[i].prototype
            }
            guard let dest = objectID(receiver) else { return try readonly() }
            if heap[dest].virtualGetter?.key == key {
                guard heap[dest].extensible || heap[dest].values[key] != nil else { return try readonly() }
                heap[dest].set(key,third)
                return .bool(true)
            }
            if let pair = heap[dest].accessors[key], pair.isHostValue, !pair.setter.same(.undefined) {
                if heap[dest].readOnly.contains(key) { return try readonly() }
                let result = try invokeCallback(pair.setter, receiver:receiver, arguments:[third])
                return result.booleanValue(in:self) ? .bool(true) : try readonly()
            }
            let existing = try ownDescriptor(dest, key)
            if let existing, existing.isAccessor || existing.writable == false { return try readonly() }
            let desc = existing != nil ? PropertyDescriptor(value: third) :
                PropertyDescriptor(enumerable: true, configurable: true, writable: true, value: third)
            return try .bool(defineOwn(dest, key, desc, throwing: throwing))
        default: throw InterpreterFault.invalidProgram
        }
    }

}

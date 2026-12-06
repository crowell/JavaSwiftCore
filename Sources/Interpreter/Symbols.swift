extension JavaScriptRealm {
    func installSymbols() {
        guard let proto = prototypes["Symbol"], let constructor = objectID(builtin("Symbol")) else { return }
        for key in ["hasInstance", "isConcatSpreadable", "asyncIterator", "iterator", "match", "matchAll", "replace", "search",
                    "species", "split", "toPrimitive", "toStringTag", "unscopables"] {
            heap[constructor].hidden(key, .symbol(.wellKnown(key)))
            heap[constructor].readOnly.insert(Units(key.utf16))
            heap[constructor].permanent.insert(Units(key.utf16))
        }
        heap[proto].hidden("description", .undefined)
        heap[proto].accessors["description"] = Accessor(getter: builtin("get description"))
        let primitive = PropertyKey.symbol(.wellKnown("toPrimitive"))
        heap[proto].set(primitive, builtin("Symbol.prototype.[Symbol.toPrimitive]"))
        heap[proto].nonEnumerable.insert(primitive)
        heap[proto].readOnly.insert(primitive)
        if let fn = prototypes["Function"] {
            let key = PropertyKey.symbol(.wellKnown("hasInstance"))
            heap[fn].set(key, builtin("Function.prototype.[Symbol.hasInstance]"))
            heap[fn].nonEnumerable.insert(key)
            heap[fn].readOnly.insert(key)
            heap[fn].permanent.insert(key)
        }
        setTag(proto, "Symbol")
        if let proto = prototypes["BigInt"] { setTag(proto, "BigInt") }
    }

    func setTag(_ id: Int, _ text: String) {
        let key = PropertyKey.symbol(.wellKnown("toStringTag"))
        heap[id].set(key, .string(Units(text.utf16)))
        heap[id].nonEnumerable.insert(key)
        heap[id].readOnly.insert(key)
    }

    func symbolMethod(_ name: String, _ receiver: Value, _ argument: Value, construct: Bool) throws -> Value {
        switch name {
        case "Symbol":
            guard !construct else { throw Problem.js("TypeError") }
            let description = argument.same(.undefined) ? nil : try textValue(argument)
            nextSymbolID += 1
            return .symbol(.local(nextSymbolID, description))
        case "Symbol.for": return try .symbol(.registered(textValue(argument)))
        case "Symbol.keyFor":
            guard case .symbol(let symbol) = argument else { throw typeError("Symbol.keyFor requires that the first argument be a symbol") }
            if case .registered(let key) = symbol { return .string(key) }
            return .undefined
        default:
            let value: Value
            if case .object(let id) = receiver { value = heap[id].boxed ?? .undefined } else { value = receiver }
            guard case .symbol(let s) = value else {
                let method: String
                switch name {
                case "get description": method = "Symbol.prototype.description"
                case "Symbol.prototype.[Symbol.toPrimitive]": method = "Symbol.prototype.valueOf"
                default: method = name
                }
                throw typeError(method + " requires that |this| be a symbol or a symbol object")
            }
            if name == "get description" { return s.description.map(Value.string) ?? .undefined }
            if name == "Symbol.prototype.toString" { return .string(s.descriptiveString) }
            return value
        }
    }
}

extension JavaScriptRealm {
    func instanceOf(_ value: Value, _ target: Value) throws -> Bool {
        guard objectID(target) != nil else { throw Problem.js("TypeError") }
        let method = try property(target, .symbol(.wellKnown("hasInstance")))
        if !method.same(.undefined) && !method.same(.null) {
            guard isCallable(method) else { throw typeError("function [Symbol.hasInstance] is not a function, undefined, or null") }
            return try invokeCallback(method, receiver: target, arguments: [value]).booleanValue(in:self)
        }
        guard isCallable(target) else { throw Problem.js("TypeError") }
        return try ordinaryInstanceOf(value, target)
    }

    func makeBoundFunction(_ record: BoundFunction, prototype: Int?, length: Double, name: Units) -> Value {
        var object = HeapObject(slots: .init(bound:record),prototype:prototype)
        object.hidden("length",.number(length))
        object.hidden("name",.string(name))
        object.readOnly = [.string(Units("name".utf16)),.string(Units("length".utf16))]
        return allocate(object)
    }

    func ordinaryInstanceOf(_ value: Value, _ target: Value) throws -> Bool {
        guard isCallable(target) else { return false }
        var function = target, depth = 0
        while let id = objectID(function), let bound = heap[id].bound {
            guard depth < 1024 else { throw stackOverflow() }
            depth += 1
            function = bound.target
            let method = try property(function,.symbol(.wellKnown("hasInstance")))
            if !method.same(.null) && !method.same(.undefined) && !method.same(builtin("Function.prototype.[Symbol.hasInstance]")) {
                guard isCallable(method) else { throw typeError("function [Symbol.hasInstance] is not a function, undefined, or null") }
                return try invokeCallback(method,receiver:function,arguments:[value]).booleanValue(in:self)
            }
        }
        if depth == 0 && objectID(value) == nil { return false }
        // Bound functions ask their target for its prototype before rejecting a primitive.
        let candidate = try property(function,Units("prototype".utf16))
        guard objectID(value) != nil else { return false }
        guard let prototype = objectID(candidate) else { throw typeError("instanceof called on an object with an invalid prototype property.") }
        var parent = try objectPrototype(value), seen: Set<Int> = []
        while let id = parent {
            guard seen.insert(id).inserted else { throw Problem.limit("cyclic prototype walk") }
            if id == prototype { return true }
            parent = try objectPrototype(objectValue(id))
        }
        return false
    }
}

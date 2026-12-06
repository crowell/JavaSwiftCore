final class IteratorHelper {
    enum Operation {
        case map(Value), filter(Value), flatMap(Value), take, drop
        case concat([(Value, Value)])
        case groups(size: Int, sliding: Bool, partial: Bool)
    }
    let operation: Operation
    let outer: Iteration?
    var inner: Iteration?
    var buffer: [Value] = []
    var index = 0
    var remaining: Double
    var running = false
    var finished = false
    init(_ operation: Operation, outer: Iteration? = nil, remaining: Double = 0) {
        self.operation = operation
        self.outer = outer
        self.remaining = remaining
    }
}

extension JavaScriptRealm {
    func installIteratorHelpers() {
        guard let proto = prototypes["%IteratorPrototype%"] else { return }
        prototypes["Iterator"] = proto
        heap[global].hidden("Iterator", builtin("Iterator"))
        for (key, label) in [(PropertyKey.string(Units("constructor".utf16)), "constructor"), (.symbol(.wellKnown("toStringTag")), "[Symbol.toStringTag]")] {
            installGetter(proto, key: key, native: "Iterator.prototype.get " + label)
            heap[proto].accessors[key]?.setter = builtin("Iterator.prototype.set " + label)
        }
        for method in ["toArray", "forEach", "some", "every", "find", "reduce", "map", "filter", "take", "drop", "flatMap"] {
            heap[proto].hidden(method, builtin("Iterator.prototype." + method))
        }
        if let ctor = objectID(builtin("Iterator")) {
            for method in ["from", "concat"] { heap[ctor].hidden(method, builtin("Iterator." + method)) }
        }
        for name in ["IteratorHelper", "WrapForValidIterator"] {
            let id = heap.count
            appendObject(HeapObject(prototype: proto))
            prototypes[name] = id
            for method in ["next", "return"] { heap[id].hidden(method, builtin(name + ".prototype." + method)) }
            if name == "IteratorHelper" { setTag(id, "Iterator Helper") }
        }
    }

    func directIterator(_ obj: Value) throws -> Iteration {
        guard objectID(obj) != nil else { throw typeError("Iterator is not an object") }
        return try Iteration(source: .protocolIterator(obj, property(obj, Units("next".utf16))))
    }

    private func flattenable(_ value: Value, strings: Bool) throws -> Iteration {
        if objectID(value) == nil {
            guard strings, case .string = value else {
                throw typeError(strings ? "GetIteratorFlattenable expects its first argument to be an object or a string" : "GetIteratorFlattenable expects its first argument to be an object")
            }
        }
        let open = try property(value, .symbol(.wellKnown("iterator")))
        let obj = try open.same(.undefined) || open.same(.null) ? value : invokeCallback(open, receiver: value, arguments: [])
        return try directIterator(obj)
    }

    func helperObject(_ helper: IteratorHelper) -> Value {
        allocate(HeapObject(slots: .init(iteratorHelper: helper), prototype: prototypes["IteratorHelper"]))
    }

    func iteratorBuiltin(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let callback = args.first ?? .undefined
        if name == "Iterator.from" {
            let record = try flattenable(callback, strings: true)
            guard case .protocolIterator(let obj, _) = record.source else { throw InterpreterFault.invalidProgram }
            if try ordinaryInstanceOf(obj, builtin("Iterator")) { return obj }
            return allocate(HeapObject(slots: .init(wrappedIterator: record), prototype: prototypes["WrapForValidIterator"]))
        }
        if name == "Iterator.concat" {
            let parts = try args.map { value -> (Value, Value) in
                guard objectID(value) != nil else { throw Problem.js("TypeError") }
                let open = try property(value, .symbol(.wellKnown("iterator")))
                guard isCallable(open) else { throw Problem.js("TypeError") }
                return (value, open)
            }
            return helperObject(IteratorHelper(.concat(parts)))
        }
        if name.hasPrefix("WrapForValidIterator.") {
            guard let id = objectID(receiver), let wrapper = heap[id].wrappedIterator,
                  case .protocolIterator(let obj, let method) = wrapper.source else {
                throw typeError("%WrapForValidIteratorPrototype%.next requires that |this| be a WrapForValidIteratorPrototype object")
            }
            if name.hasSuffix(".next") { return try invokeCallback(method, receiver: obj, arguments: []) }
            let end = try property(obj, Units("return".utf16))
            if end.same(.undefined) || end.same(.null) { return iteratorResult(.undefined, done: true) }
            return try invokeCallback(end, receiver: obj, arguments: [])
        }
        if name.hasPrefix("IteratorHelper.") {
            guard let id = objectID(receiver), let h = heap[id].iteratorHelper, !h.running else { throw Problem.js("TypeError") }
            guard !h.finished else { return iteratorResult(.undefined, done: true) }
            h.running = true
            defer { h.running = false }
            do {
                if name.hasSuffix(".return") { try closeHelper(h) }
                else if let item = try stepHelper(h) { return iteratorResult(item, done: false) }
                h.finished = true
                return iteratorResult(.undefined, done: true)
            } catch { h.finished = true; throw error }
        }
        if name.contains(".get ") { return name.hasSuffix("constructor") ? builtin("Iterator") : .string(Units("Iterator".utf16)) }
        if name.contains(".set ") {
            guard let id = objectID(receiver) else { throw typeError("SetterThatIgnoresPrototypeProperties expected |this| to be an object.") }
            guard id != prototypes["Iterator"] else { throw typeError("SetterThatIgnoresPrototypeProperties was called on a home object.") }
            let key: PropertyKey = name.hasSuffix("constructor") ? .string(Units("constructor".utf16)) : .symbol(.wellKnown("toStringTag"))
            if try ownDescriptor(id, key) == nil {
                try defineOwn(id, key, PropertyDescriptor(enumerable: true, configurable: true, writable: true, value: callback))
            } else { try setProperty(id, key, callback, throwing: true) }
            return .undefined
        }
        guard objectID(receiver) != nil else { throw typeError(name + " requires that |this| be an Object.") }
        let method = String(name.dropFirst("Iterator.prototype.".count))
        switch method {
        case "join": return try iteratorJoin(receiver, separator:callback)
        case "includes": return try iteratorIncludes(receiver, search:callback, skip:args.dropFirst().first ?? .undefined)
        case "chunks", "windows": return try groupedIterator(method, receiver, args)
        default: break
        }
        var limit = 0.0
        do {
            if method == "drop" || method == "take" {
                limit = try numberValue(callback).rounded(.towardZero)
                guard !limit.isNaN else { throw rangeError(name + " argument must not be NaN.") }
                guard limit >= 0 && (limit <= 9_007_199_254_740_991 || limit == .infinity) else {
                    throw rangeError(name + " argument must be non-negative safe integer or +Infinity")
                }
            } else if method != "toArray" && !isCallable(callback) {
                switch method {
                case "forEach": throw typeError(name + " requires the callback argument to be callable.")
                case "reduce": throw typeError(name + " reducer argument must be a function.")
                default: throw typeError(name + " callback must be a function.")
                }
            }
        } catch {
            _ = try? close(Iteration(source: .protocolIterator(receiver, .undefined)))
            throw error
        }
        let it = try directIterator(receiver)
        if case .protocolIterator(_, let nextMethod) = it.source, !isCallable(nextMethod) {
            switch method {
            case "forEach", "toArray": throw typeError("Type error")
            case "reduce", "some", "every", "find": throw typeError(try callTargetDescription(nextMethod) + " is not a function")
            default: break
            }
        }
        switch method {
        case "map": return helperObject(IteratorHelper(.map(callback), outer: it))
        case "filter": return helperObject(IteratorHelper(.filter(callback), outer: it))
        case "flatMap": return helperObject(IteratorHelper(.flatMap(callback), outer: it))
        case "take": return helperObject(IteratorHelper(.take, outer: it, remaining: limit))
        case "drop": return helperObject(IteratorHelper(.drop, outer: it, remaining: limit))
        default: break
        }
        var values: [Value] = [], index = 0, acc = args.dropFirst().first
        while let item = try next(it) {
            defer { index += 1 }
            if method == "toArray" {
                guard values.count < 1_048_576 else { throw Problem.limit("iterator result size") }
                values.append(item); continue
            }
            if method == "reduce" && acc == nil { acc = item; continue }
            var inputs = [item, Value.number(Double(index))]
            if method == "reduce", let acc { inputs.insert(acc, at: 0) }
            let output: Value
            do { output = try invokeCallback(callback, receiver: .undefined, arguments: inputs) }
            catch { _ = try? close(it); throw error }
            switch method {
            case "reduce": acc = output
            case "some", "find", "every":
                if output.booleanValue(in:self) == (method != "every") {
                    try close(it)
                    return method == "find" ? item : .bool(output.booleanValue(in:self))
                }
            default: break
            }
        }
        switch method {
        case "toArray": return makeArray(values)
        case "reduce":
            guard let acc else { throw typeError(name + " requires an initial value or an iterator that is not done.") }
            return acc
        case "some", "every": return .bool(method == "every")
        default: return .undefined
        }
    }

    private func closeAll(_ records: [Iteration]) throws {
        var first: (any Error)?
        for record in records.reversed() {
            do { try close(record) } catch { if first == nil { first = error } }
        }
        if let first { throw first }
    }

    private func closeHelper(_ h: IteratorHelper) throws {
        try closeAll([h.outer, h.inner].compactMap { $0 })
    }

    func iteratorResultStep(_ it: Iteration) throws -> Value? {
        guard !it.done, case .protocolIterator(let obj, let method) = it.source else { return nil }
        it.done = true
        let result = try invokeCallback(method, receiver: obj, arguments: [])
        guard objectID(result) != nil else { throw Problem.js("TypeError") }
        if try property(result, Units("done".utf16)).booleanValue(in:self) { return nil }
        it.done = false
        return result
    }

    private func stepHelper(_ h: IteratorHelper) throws -> Value? {
        if case .groups(let size, let sliding, let partial) = h.operation, let outer = h.outer {
            return try nextGroup(h, outer: outer, size: size, sliding: sliding, partial: partial)
        }
        while true {
            if let inner = h.inner {
                do { if let item = try next(inner) { return item } }
                catch { if let outer = h.outer { _ = try? close(outer) }; throw error }
                h.inner = nil
            }
            if case .concat(let parts) = h.operation {
                guard h.index < parts.count else { return nil }
                let (value, open) = parts[h.index]
                h.index += 1
                h.inner = try directIterator(invokeCallback(open, receiver: value, arguments: []))
                continue
            }
            guard let outer = h.outer else { throw InterpreterFault.invalidProgram }
            if case .take = h.operation {
                guard h.remaining > 0 else { try close(outer); return nil }
                h.remaining -= 1
            }
            if case .drop = h.operation {
                while h.remaining > 0 {
                    guard try iteratorResultStep(outer) != nil else { return nil }
                    h.remaining -= 1
                }
            }
            guard let item = try next(outer) else { return nil }
            let inputs = [item, Value.number(Double(h.index))]
            h.index += 1
            do {
                switch h.operation {
                case .map(let fn): return try invokeCallback(fn, receiver: .undefined, arguments: inputs)
                case .filter(let fn):
                    if try invokeCallback(fn, receiver: .undefined, arguments: inputs).booleanValue(in:self) { return item }
                case .flatMap(let fn): h.inner = try flattenable(invokeCallback(fn, receiver: .undefined, arguments: inputs), strings: false)
                default: return item
                }
            } catch { _ = try? close(outer); throw error }
        }
    }
}

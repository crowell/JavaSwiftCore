final class Iteration {
    enum Source {
        case protocolIterator(Value, Value), keys([Units], Value)
        // For a pristine array iterator the loop owns the only reference.
        // Keep its live array and original prototype until IteratorClose.
        case arrayValues(array: Int, prototype: Int)
    }
    let source: Source
    var sourceExpression: Slice<Units>?
    var index = 0
    var done = false
    init(source: Source) { self.source = source }
}

final class IteratorCursor {
    enum Kind { case keys, values, entries, string(Units) }
    var target: Value?
    var index = 0
    let kind: Kind
    init(_ target: Value, _ kind: Kind) { self.target = target; self.kind = kind }
}

extension JavaScriptRealm {
    func iteration(_ value: Value, keys: Bool, spread: Bool = false) throws -> Iteration {
        if keys {
            var names: [Units] = [], seen: Set<Units> = []
            if case .string(let s) = value {
                names = s.indices.map { Units(String($0).utf16) }
                seen.formUnion(names)
                seen.insert(Units("length".utf16))
            }
            var obj = objectID(value) ?? prototype(of:value)
            var visited: Set<Int> = []
            while let id = obj, visited.insert(id).inserted {
                for case .string(let key) in try ownPropertyKeys(id) {
                    if (heap[id].proxy != nil || !heap[id].nonEnumerable.contains(key)) && seen.insert(key).inserted {
                        names.append(key)
                    }
                }
                obj = try objectPrototype(objectValue(id))
            }
            return Iteration(source: .keys(names, value))
        }
        if value.same(.null) || value.same(.undefined) {
            if spread { throw typeError("Spread syntax requires ...iterable not be null or undefined") }
            throw nonObjectArgumentError(value)
        }
        let method = try property(value, .symbol(.wellKnown("iterator")))
        guard isCallable(method) else {
            if spread { throw typeError("Spread syntax requires ...iterable[Symbol.iterator] to be a function") }
            let subject: String
            switch value {
            case .number: subject = "number"
            case .bool(let b): subject = b ? "true" : "false"
            case .object: subject = "{}"
            default: subject = "value"
            }
            throw typeError(subject + " is not iterable")
        }
        return try iteration(value, method:method)
    }

    // GetIteratorFromMethod uses the method already obtained by the caller.
    func iteration(_ value: Value, method: Value) throws -> Iteration {
        let iterator = try invokeCallback(method, receiver: value, arguments: [])
        guard objectID(iterator) != nil else { throw typeError("Iterator result interface is not an object.") }
        return try Iteration(source: .protocolIterator(iterator, property(iterator, Units("next".utf16))))
    }

    func close(_ it: Iteration) throws {
        guard !it.done else { return }
        let iterator: Value
        switch it.source {
        case .keys: return
        case .protocolIterator(let value,_): iterator = value
        case .arrayValues(let id,let prototype):
            // The body may have installed a return getter or method. Expose
            // a real cursor at the next unread element to that guest code.
            let cursor = IteratorCursor(.object(id),.values)
            cursor.index = it.index
            iterator = allocate(HeapObject(iteratorCursor:cursor,prototype:prototype))
        }
        it.done = true
        let method = try property(iterator, Units("return".utf16))
        if method.same(.undefined) || method.same(.null) { return }
        guard isCallable(method) else { throw typeError("Iterator return method is not callable.") }
        let result = try invokeCallback(method, receiver: iterator, arguments: [])
        guard objectID(result) != nil else { throw typeError("Iterator result interface is not an object.") }
    }

    func next(_ it: Iteration) throws -> Value? {
        guard !it.done else { return nil }
        switch it.source {
        case .arrayValues(let id,_):
            // Array length, holes, accessors and inherited values are live
            // across arbitrary guest code in the body. A throw from next
            // marks the iterator done so it is not closed a second time.
            it.done = true
            let index = it.index
            guard let length = heap.read(id,{ $0.arrayLength }), index < Int(length) else { return nil }
            it.index += 1
            let value = try heap.existingArrayElement(id,at:index) ?? property(.object(id),indexedKey(index))
            it.done = false
            return value
        case .protocolIterator(let iterator, let method):
            it.done = true
            if case .constructor(let name,_) = method, name == "ArrayIterator.prototype.next" || name == "StringIterator.prototype.next",
               case .object(let id) = iterator, let cursor = heap[id].iteratorCursor {
                let value = try nextCursor(cursor, method: name)
                it.done = value == nil
                return value
            }
            if !isCallable(method), let expression = it.sourceExpression {
                let name = try callTargetDescription(method)
                throw typeError(name + " is not a function (near '..." + String(decoding: expression, as: UTF16.self) + "...')")
            }
            let result = try invokeCallback(method, receiver: iterator, arguments: [])
            guard objectID(result) != nil else { throw typeError("Iterator result interface is not an object.") }
            if try property(result, Units("done".utf16)).booleanValue(in:self) { return nil }
            let value = try property(result, Units("value".utf16))
            it.done = false
            return value
        case .keys(let names, let base):
            while it.index < names.count {
                let key = names[it.index]
                it.index += 1
                if case .string(let text) = base, let index = arrayIndex(key), Int(index) < text.count { return .string(key) }
                var obj = objectID(base) ?? prototype(of:base)
                var visited = Set<Int>()
                while let id = obj, visited.insert(id).inserted {
                    if let d = try ownDescriptor(id,.string(key)) {
                        if d.enumerable == true { return .string(key) }
                        break
                    }
                    obj = try objectPrototype(objectValue(id))
                }
            }
            it.done = true
            return nil
        }
    }

    func hasProperty(_ base: Value, _ key: Units) throws -> Bool { try hasProperty(base, .string(key)) }

    func hasProperty(_ base: Value, _ key: PropertyKey) throws -> Bool {
        if case .string(let s) = base {
            if key == .string(Units("length".utf16)) || arrayIndex(key).map({ UInt64($0) < UInt64(s.count) }) == true { return true }
        }
        var current = prototype(of: base)
        if let id = objectID(base) { current = id }
        if let current, let found = heap.ordinaryPresence(current,key) { return found }
        while let id = current {
            if heap[id].deferredModule != nil { try ensureDeferredEvaluation(id,key:key) }
            observeClassName(id,key)
            if let p = heap[id].proxy { return try proxyOperation(p, "has", [key.value]).booleanValue(in:self) }
            if let v = heap[id].view, v.kind != nil, let i = numericIndex(key) { return i >= 0 && i < v.length }
            if heap[id].indexedHost?.contains(key) == true || heap[id].virtualGetter?.key == key || heap[id].values[key] != nil { return true }
            current = heap[id].prototype
        }
        return false
    }
}

extension JavaScriptRealm {
    func installIterators() {
        guard let array = prototypes["Array"], let string = prototypes["String"] else { return }
        let iterator = heap.count
        appendObject(HeapObject(prototype: prototypes["Object"]))
        prototypes["%IteratorPrototype%"] = iterator
        let key = PropertyKey.symbol(.wellKnown("iterator"))
        heap[iterator].set(key, builtin("Iterator.prototype.[Symbol.iterator]"))
        for (name, owner, method) in [("Array", array, "Array.prototype.values"), ("String", string, "String.prototype.[Symbol.iterator]")] {
            let id = heap.count
            appendObject(HeapObject(prototype: iterator))
            heap[id].hidden("next", builtin(name + "Iterator.prototype.next"))
            setTag(id, name + " Iterator")
            prototypes[name + " Iterator"] = id
            heap[owner].set(key, builtin(method))
            heap[owner].nonEnumerable.insert(key)
        }
        heap[iterator].nonEnumerable.insert(key)
    }

    func iteratorResult(_ value: Value, done: Bool, realm: Int? = nil) -> Value {
        var result = HeapObject(prototype: realmRecords[realm ?? activeRealm].prototypes["Object"])
        result.set(Units("value".utf16), value)
        result.set(Units("done".utf16), .bool(done))
        return allocate(result)
    }

    private func iteratorBrandError(_ name: String) -> GuestThrow {
        let kind = name.hasPrefix("String") ? "String" : "Array"
        let article = kind == "String" ? "a " : "an "
        return typeError("%" + kind + "IteratorPrototype%.next requires that |this| be " + article + kind + " Iterator instance")
    }

    private func nextCursor(_ cursor: IteratorCursor, method name: String) throws -> Value? {
        let string: Bool = if case .string = cursor.kind { true } else { false }
        guard string == name.hasPrefix("String") else { throw iteratorBrandError(name) }
        guard let target = cursor.target else { return nil }
        let i = cursor.index
        if case .string(let units) = cursor.kind {
            if i < units.count {
                var end = i + 1
                if (0xd800...0xdbff).contains(units[i]), end < units.count, (0xdc00...0xdfff).contains(units[end]) { end += 1 }
                cursor.index = end
                return .string(Units(units[i..<end]))
            }
        } else {
            let length: Double
            if let id = objectID(target), let view = heap[id].view, view.kind != nil {
                guard view.byteCount != nil else { throw typeError("Underlying ArrayBuffer has been detached from the view or out-of-bounds") }
                length = Double(view.length)
            } else if case .object(let id) = target, let n = heap[id].arrayLength { length = Double(n) }
            else { length = try numberValue(property(target, Units("length".utf16))).rounded(.towardZero) }
            if Double(i) < min(length, 9007199254740991) && !length.isNaN {
                cursor.index += 1
                let key = Value.number(Double(i))
                if case .keys = cursor.kind { return key }
                let value = try property(target, indexedKey(i))
                if case .entries = cursor.kind { return makeArray([key, value]) }
                return value
            }
        }
        cursor.target = nil
        return nil
    }

    func iteratorMethod(_ name: String, _ receiver: Value) throws -> Value {
        if name == "Iterator.prototype.[Symbol.iterator]" { return receiver }
        if name.hasSuffix(".next") {
            guard let id = objectID(receiver), let cursor = heap[id].iteratorCursor else { throw iteratorBrandError(name) }
            let value = try nextCursor(cursor, method: name)
            return iteratorResult(value ?? .undefined, done: value == nil)
        }
        let cursor: IteratorCursor
        let prototype: Int?
        if name == "String.prototype.[Symbol.iterator]" {
            guard !receiver.same(.null), !receiver.same(.undefined) else { throw Problem.js("TypeError") }
            cursor = try IteratorCursor(receiver, .string(textValue(receiver)))
            prototype = prototypes["String Iterator"]
        } else {
            let target = try requireObject(receiver)
            cursor = IteratorCursor(target, name.hasSuffix("keys") ? .keys : name.hasSuffix("entries") ? .entries : .values)
            prototype = prototypes["Array Iterator"]
        }
        return allocate(HeapObject(iteratorCursor: cursor, prototype: prototype))
    }
}

extension JavaScriptRealm {
    func asyncIteration(_ value: Value) throws -> Iteration {
        let method = try property(value, .symbol(.wellKnown("asyncIterator")))
        let obj: Value
        if method.same(.null) || method.same(.undefined) {
            let sync = try iteration(value, keys: false)
            var wrapper = HeapObject(prototype: prototypes["%AsyncFromSyncIteratorPrototype%"])
            wrapper.syncIterator = sync
            obj = allocate(wrapper)
        } else {
            obj = try invokeCallback(method, receiver: value, arguments: [])
            guard objectID(obj) != nil else { throw Problem.js("TypeError") }
        }
        return try Iteration(source: .protocolIterator(obj, property(obj, Units("next".utf16))))
    }

    func asyncFromSync(_ method: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let promise = newPromise()
        guard let p = objectID(promise) else { throw InterpreterFault.invalidProgram }
        let action = try captureGuestError {
            guard let id = objectID(receiver), let record = heap[id].syncIterator,
                  case .protocolIterator(let it, let next) = record.source else { throw Problem.js("TypeError") }
            let fn = try method == "next" ? next : property(it, Units(method.utf16))
            if method != "next" && (fn.same(.undefined) || fn.same(.null)) {
                if method == "throw" { try close(record); throw typeError("Iterator does not provide a throw method.") }
                try resolvePromise(p, iteratorResult(args.first ?? .undefined, done: true))
                return .undefined
            }
            let result = try invokeCallback(fn, receiver: it, arguments: Array(args.prefix(1)))
            guard objectID(result) != nil else { throw Problem.js("TypeError") }
            let done = try property(result, Units("done".utf16)).booleanValue(in:self)
            let value = try property(result, Units("value".utf16))
            let wrapper = try captureGuestError { try promiseResolve(builtin("Promise"), value) }
            if wrapper.rejected {
                if !done && method != "return" { _ = try captureGuestError { try close(record); return .undefined } }
                throw GuestThrow(value: wrapper.value)
            }
            guard let awaited = objectID(wrapper.value) else { throw InterpreterFault.invalidProgram }
            try observe(awaited) { realm, outcome in
                if outcome.rejected {
                    if !done && method != "return" { _ = try realm.captureGuestError { try realm.close(record); return .undefined } }
                    realm.settle(p, outcome)
                } else { try realm.resolvePromise(p, realm.iteratorResult(outcome.value, done: done)) }
            }
            return .undefined
        }
        if action.rejected { settle(p, action) }
        return promise
    }
}

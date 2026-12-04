// Each await installs a job. Input iterators and mappers can observe the checkpoints.
private final class AsyncArrayBuilder {
    let promise: Int, result: Value, destination: Int
    let iterator: Iteration?, source: Value, length: Int
    let mapper: Value, thisArg: Value
    var index = 0

    init(promise: Int, result: Value, destination: Int, iterator: Iteration?, source: Value, length: Int, mapper: Value, thisArg: Value) {
        self.promise = promise; self.result = result; self.destination = destination
        self.iterator = iterator; self.source = source; self.length = length
        self.mapper = mapper; self.thisArg = thisArg
    }

    private func reject(_ error: Value, in realm: JavaScriptRealm, close: Bool) throws {
        let outcome = PromiseOutcome(value: error, rejected: true)
        if close, let iterator, !iterator.done, case .protocolIterator(let obj, _) = iterator.source {
            iterator.done = true
            let closed = try realm.captureGuestError {
                let end = try realm.property(obj, Units("return".utf16))
                if end.same(.undefined) || end.same(.null) { return .undefined }
                let value = try realm.invokeCallback(end, receiver: obj, arguments: [])
                let pending = try realm.promiseResolve(realm.builtin("Promise"), value)
                guard let p = realm.objectID(pending) else { throw InterpreterFault.invalidProgram }
                try realm.observe(p) { r, _ in r.settle(self.promise, outcome) }
                return .bool(true)
            }
            if !closed.rejected && closed.value.same(.bool(true)) { return }
        }
        realm.settle(promise, outcome)
    }

    private func wait(_ value: Value, in realm: JavaScriptRealm, closeOnError: Bool, then: @escaping (JavaScriptRealm, Value) throws -> Void) throws {
        let pending = try realm.promiseResolve(realm.builtin("Promise"), value)
        guard let p = realm.objectID(pending) else { throw InterpreterFault.invalidProgram }
        try realm.observe(p) { r, outcome in
            if outcome.rejected { try self.reject(outcome.value, in: r, close: closeOnError); return }
            let processed = try r.captureGuestError { try then(r, outcome.value); return .undefined }
            if processed.rejected { try self.reject(processed.value, in: r, close: closeOnError) }
        }
    }

    private func finish(_ r: JavaScriptRealm) throws {
        try r.setProperty(destination, Units("length".utf16), .number(Double(index)), throwing: true)
        try r.resolvePromise(promise, result)
    }

    func advance(_ r: JavaScriptRealm) throws {
        if let iterator, case .protocolIterator(let obj, let fn) = iterator.source {
            let value = try r.invokeCallback(fn, receiver: obj, arguments: [])
            try wait(value, in: r, closeOnError: false) { realm, step in
                guard realm.objectID(step) != nil else { throw Problem.js("TypeError") }
                if try realm.property(step, Units("done".utf16)).booleanValue(in:realm) {
                    iterator.done = true; try self.finish(realm)
                } else { try self.map(realm.property(step, Units("value".utf16)), in: realm) }
            }
        } else if index < length {
            let item = try r.property(source, Units(String(index).utf16))
            try wait(item, in: r, closeOnError: false) { realm, value in try self.map(value, in: realm) }
        } else { try finish(r) }
    }

    private func map(_ value: Value, in realm: JavaScriptRealm) throws {
        let action = try realm.captureGuestError {
            if self.mapper.same(.undefined) { try self.append(value, in: realm) }
            else {
                let mapped = try realm.invokeCallback(self.mapper, receiver: self.thisArg, arguments: [value, .number(Double(self.index))])
                try self.wait(mapped, in: realm, closeOnError: true) { r, v in try self.append(v, in: r) }
            }
            return .undefined
        }
        if action.rejected { try reject(action.value, in: realm, close: true) }
    }

    private func append(_ value: Value, in realm: JavaScriptRealm) throws {
        guard index < 1_048_576 else { throw Problem.limit("async array length") }
        try realm.createDataProperty(destination, Units(String(index).utf16), value)
        index += 1
        let step = try realm.captureGuestError { try self.advance(realm); return .undefined }
        if step.rejected { try reject(step.value, in: realm, close: false) }
    }
}

extension JavaScriptRealm {
    func arrayFromAsync(_ constructor: Value, _ args: [Value]) throws -> Value {
        let result = newPromise()
        guard let p = objectID(result) else { throw InterpreterFault.invalidProgram }
        let setup = try captureGuestError {
            let input = args.first ?? .undefined, map = args.dropFirst().first ?? .undefined
            guard map.same(.undefined) || self.isCallable(map) else { throw self.typeError("Array.fromAsync requires that the second argument, when provided, be a function") }
            if input.same(.null) || input.same(.undefined) {
                throw self.typeError(input.same(.null) ? "null is not an object" : "undefined is not an object")
            }
            let async = try self.property(input, .symbol(.wellKnown("asyncIterator")))
            var record: Iteration?, count = 0
            if !async.same(.undefined) && !async.same(.null) {
                guard self.isCallable(async) else { throw self.typeError("Array.fromAsync requires that the property of the first argument, items[Symbol.asyncIterator], when exists, be a function") }
                record = try self.directIterator(self.invokeCallback(async, receiver: input, arguments: []))
            } else {
                let sync = try self.property(input, .symbol(.wellKnown("iterator")))
                if !sync.same(.undefined) && !sync.same(.null) {
                    guard self.isCallable(sync) else { throw self.typeError("Array.fromAsync requires that the property of the first argument, items[Symbol.iterator], when exists, be a function") }
                    let it = try self.directIterator(self.invokeCallback(sync, receiver: input, arguments: []))
                    let wrap = self.allocate(HeapObject(syncIterator: it, prototype: self.prototypes["%AsyncFromSyncIteratorPrototype%"]))
                    record = try self.directIterator(wrap)
                } else { count = try self.toLength(self.property(input, Units("length".utf16))) }
            }
            let ctor = self.isConstructor(constructor) ? constructor : builtin("Array")
            let obj = try self.invokeCallback(ctor, receiver: .undefined, arguments: record == nil ? [.number(Double(count))] : [], newTarget: ctor)
            guard let id = self.objectID(obj) else { throw InterpreterFault.invalidProgram }
            let builder = AsyncArrayBuilder(promise: p, result: obj, destination: id, iterator: record, source: input, length: count, mapper: map, thisArg: args.dropFirst(2).first ?? .undefined)
            try builder.advance(self)
            return .undefined
        }
        if setup.rejected { settle(p, setup) }
        return result
    }
}

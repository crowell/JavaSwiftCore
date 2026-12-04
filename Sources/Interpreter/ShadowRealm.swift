struct ShadowSyntaxError: Error {
    let message: String
}

extension JavaScriptRealm {
    func installShadowRealm() {
        let proto = installPrototype("ShadowRealm", parent: prototypes["Object"])
        let tag = PropertyKey.symbol(.wellKnown("toStringTag"))
        heap[proto].set(tag, .string(Units("ShadowRealm".utf16)))
        heap[proto].nonEnumerable.insert(tag)
        heap[proto].readOnly.insert(tag)
        for name in ["evaluate", "importValue"] {
            heap[proto].hidden(name, builtin("ShadowRealm.prototype." + name))
        }
    }

    func installShadowConsole() {
        let proto = allocate(HeapObject(prototype:prototypes["Object"]))
        var console = HeapObject(prototype:objectID(proto))
        let tag = PropertyKey.symbol(.wellKnown("toStringTag"))
        console.set(tag, .string(Units("console".utf16)))
        console.nonEnumerable.insert(tag)
        console.readOnly.insert(tag)
        for key in ["debug", "error", "log", "info", "warn", "clear", "dir", "dirxml", "table", "trace",
                    "assert", "count", "countReset", "profile", "profileEnd", "time", "timeLog", "timeEnd",
                    "timeStamp", "takeHeapSnapshot", "group", "groupCollapsed", "groupEnd", "record", "recordEnd", "screenshot"] {
            console.set(Units(key.utf16), builtin("ShadowConsole." + key))
        }
        let value = allocate(console)
        heap[global].hidden("console", value)
    }

    func shadowConsoleMethod(_ name: String, argument: Value) throws -> Value {
        switch name {
        case "ShadowConsole.count", "ShadowConsole.countReset", "ShadowConsole.time",
             "ShadowConsole.timeLog", "ShadowConsole.timeEnd":
            if !argument.same(.undefined) { _ = try textValue(argument) }
        case "ShadowConsole.profile", "ShadowConsole.profileEnd", "ShadowConsole.takeHeapSnapshot":
            if !argument.same(.undefined) && !argument.same(.null) { _ = try textValue(argument) }
        default: break
        }
        return .undefined
    }

    private func inShadowContext<T>(_ context: Int, _ body: () throws -> T) rethrows -> T {
        let outer = activeRealm
        activeRealm = context
        defer { activeRealm = outer }
        return try body()
    }

    private func shadowErrorMessage(_ value: Value) throws -> Units {
        let fallback = Units("Error encountered during evaluation".utf16)
        if let id = objectID(value) {
            let key = Units("message".utf16)
            guard heap[id].proxy == nil, heap[id].accessors[key] == nil,
                  let message = heap[id].values[key] else { return fallback }
            return try textValue(message)
        }
        return try textValue(value)
    }

    // Copy guest exceptions into the receiving realm. An error's message accessor
    // and a proxy's traps must never be invoked to inspect a foreign exception.
    private func shadowOperation<T>(from context: Int, _ body: () throws -> T) throws -> T {
        do { return try inShadowContext(context, body) }
        catch let syntax as ShadowSyntaxError {
            throw GuestThrow(value: newError("SyntaxError", message: Units(syntax.message.utf16)))
        }
        catch let error as GuestThrow {
            let message: Units
            do { message = try inShadowContext(context) { try shadowErrorMessage(error.value) } }
            catch is GuestThrow { throw typeError("Error encountered during evaluation") }
            catch Problem.js { throw typeError("Error encountered during evaluation") }
            throw GuestThrow(value: newError("TypeError", message: message))
        }
        catch Problem.js { throw typeError("Error encountered during evaluation") }
    }

    private func wrapShadowValue(_ value: Value, in destination: Int) throws -> Value {
        guard let id = objectID(value) else { return value }
        guard isCallable(value) else { throw typeError("value passing between realms must be callable or primitive") }
        let origin = heap[id].realmID
        let metadata = try shadowOperation(from: origin) { () -> (Value, Units) in
            let key = Units("length".utf16)
            var length = 0.0
            if try ownDescriptor(id, .string(key)) != nil,
               case .number(let n) = try property(value, key), n > 0 { length = n.rounded(.towardZero) }
            let name = try property(value, Units("name".utf16))
            if case .string(let s) = name { return (.number(length), s) }
            return (.number(length), [])
        }
        return inShadowContext(destination) {
            let wrapper = nativeClosure(length: 0, capturedValues: [value]) { realm, _, args in
                let caller = realm.activeRealm
                let wrapped = try args.map { try realm.wrapShadowValue($0, in: origin) }
                let result = try realm.shadowOperation(from: origin) {
                    try realm.invokeCallback(value, receiver: .undefined, arguments: wrapped)
                }
                return try realm.wrapShadowValue(result, in: caller)
            }
            if let id = objectID(wrapper) {
                heap[id].set(Units("length".utf16), metadata.0)
                heap[id].set(Units("name".utf16), .string(metadata.1))
                heap[id].remoteFunctionName = metadata.1
            }
            return wrapper
        }
    }

    func shadowRealmMethod(_ name: String, receiver: Value, args: [Value], construct: Bool) throws -> Value {
        if name == "ShadowRealm" {
            guard construct else { throw typeError("calling ShadowRealm constructor without new is invalid") }
            let global = try createBuiltinGlobal(prototype: .undefined, shadow: true)
            guard let id = objectID(global) else { throw InterpreterFault.invalidProgram }
            var object = HeapObject(prototype: prototypes["ShadowRealm"])
            object.shadowRealmID = heap[id].realmID
            return allocate(object)
        }
        let evaluate = name == "ShadowRealm.prototype.evaluate"
        let label = evaluate ? "`%ShadowRealm%.evaluate" : "`%ShadowRealm%.importValue"
        guard let id = objectID(receiver), let context = heap[id].shadowRealmID else {
            throw typeError(label + " requires that |this| be a ShadowRealm instance")
        }
        let caller = activeRealm
        let input = args.first ?? .undefined
        if evaluate {
            guard case .string(let text) = input else {
                throw typeError(label + " requires that the |sourceText| argument be a string")
            }
            let result = try shadowOperation(from: context) { try evaluateText(text, direct: false, shadowParse: true) }
            return try wrapShadowValue(result, in: caller)
        }
        let specifier = try textValue(input)
        guard case .string(let key) = args.dropFirst().first else {
            throw typeError(label + " requires that the |exportName| argument be a string")
        }
        let origin = browserScriptOrigin
        let imported = try shadowOperation(from: context) {
            try dynamicImport(.string(specifier), options: .undefined, origin: origin)
        }
        let promise = newPromise()
        guard let source = objectID(imported), let target = objectID(promise) else { throw InterpreterFault.invalidProgram }
        try observe(source) { realm, result in
            try realm.inShadowContext(caller) {
                let lookup = try realm.captureGuestError {
                    if result.rejected {
                        let text = try realm.shadowOperation(from: context) { try realm.textValue(result.value) }
                        throw GuestThrow(value: realm.newError("TypeError", message: text))
                    }
                    let value = try realm.shadowOperation(from: context) { try realm.property(result.value, key) }
                    guard !value.same(.undefined) else {
                        throw realm.typeError("%ShadowRealm%.importValue requires |exportName| to exist in the |specifier|")
                    }
                    return try realm.wrapShadowValue(value, in: caller)
                }
                if lookup.rejected { realm.settle(target, lookup) }
                else { try realm.resolvePromise(target, lookup.value) }
            }
        }
        return promise
    }
}

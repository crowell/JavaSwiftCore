// Shell inspection operations implemented using the Swift realm and its own storage.
let dollarVMArity = [
    "DollarVM.SimpleObject":0, "DollarVM.getHiddenValue":1, "DollarVM.setHiddenValue":2,
    "DollarVM.createCustomTestGetterSetter":1, "DollarVM.createCustomTestGetterSetterWithSharedStructure":0,
    "DollarVM.createStaticCustomAccessor":0, "DollarVM.createStaticCustomValue":0,
    "DollarVM.icuVersion":0, "DollarVM.icuMinorVersion":0, "DollarVM.icuHeaderVersion":0,
    "DollarVM.setUserPreferredLanguages":1,
    "DollarVM.setGlobalConstRedeclarationShouldNotThrow":0,
    "DollarVM.createEmptyFunctionWithName":1, "DollarVM.isPrivateSymbol":1,
    "DollarVM.abort":0, "DollarVM.createBuiltin":2, "DollarVM.createGlobalObject":0, "DollarVM.createGlobalProxy":1, "DollarVM.globalObjectForObject":1,
    "DollarVM.useJIT":0, "DollarVM.llintTrue":0, "DollarVM.baselineJITTrue":0,
    "DollarVM.dfgTrue":0, "DollarVM.ftlTrue":0, "DollarVM.gc":0, "DollarVM.gcSweepAsynchronously":0,
    "DollarVM.make16BitStringIfPossible":1, "DollarVM.ensureArrayStorage":1,
    "DollarVM.toCacheableDictionary":1, "DollarVM.toUncacheableDictionary":1,
    "DollarVM.flattenDictionaryObject":1, "DollarVM.rejectPromiseAsHandled":1, "DollarVM.markPromiseAsHandled":1]

extension JavaScriptRealm {
    func installDollarVM() {
        var object = HeapObject(prototype:prototypes["Object"])
        for name in dollarVMArity.keys.sorted() {
            object.hidden(String(name.dropFirst("DollarVM.".count)), builtin(name))
        }
        object.permanent.formUnion(object.keys)
        object.readOnly.formUnion(object.keys)
        let value = allocate(object)
        heap[global].hidden("$vm", value)
    }

    func dollarVMMethod(_ name: String, _ args: [Value]) throws -> Value {
        let value = args.first ?? .undefined
        switch name {
        case "DollarVM.SimpleObject": return allocate(HeapObject(slots: .init(shellHiddenValue:.undefined),prototype:nil))
        case "DollarVM.getHiddenValue","DollarVM.setHiddenValue":
            guard let id = objectID(value), let stored = heap[id].shellHiddenValue else {
                throw typeError("Invalid use of " + String(name.dropFirst("DollarVM.".count)) + " test function")
            }
            if name == "DollarVM.getHiddenValue" { return stored }
            heap[id].shellHiddenValue = args.dropFirst().first ?? .undefined
            return .undefined
        case "DollarVM.createBuiltin":
            guard case .string(let source) = value else { return .undefined }
            return try compileShellBuiltin(source)
        case "DollarVM.createEmptyFunctionWithName":
            let name = String(decoding:try textValue(value),as:UTF16.self)
            return nativeClosure(length:1,name:name,capturedValues:[]) { realm,_,arguments in
                try realm.dollarVMMethod("DollarVM.createEmptyFunctionWithName",arguments)
            }
        case "DollarVM.isPrivateSymbol":
            // Private fields and shell private keys never become guest Symbol values.
            return .bool(false)
        case "DollarVM.createCustomTestGetterSetter","DollarVM.createCustomTestGetterSetterWithSharedStructure",
             "DollarVM.createStaticCustomAccessor","DollarVM.createStaticCustomValue":
            return makeCustomPropertyObject(name)
        case "DollarVM.icuHeaderVersion":
            // Source/WTF/icu/unicode/uvernum.h in the pinned WebKit release.
            return .number(74)
        case "DollarVM.icuVersion","DollarVM.icuMinorVersion":
            guard let version = HostText.icuVersion else { throw Problem.unsupported("system ICU version metadata unavailable") }
            return .number(Double(name == "DollarVM.icuVersion" ? version.major : version.minor))
        case "DollarVM.setUserPreferredLanguages":
            guard case .object(let id) = value, let count = heap[id].arrayLength else {
                throw typeError("Expected first argument to be an array")
            }
            var first = ""
            for index in 0..<count {
                if index & 1023 == 0 { try pollNativeTraversal() }
                let units = try textValue(property(value,Units(String(index).utf16)))
                if index == 0 { first = String(decoding:units,as:UTF16.self) }
            }
            shellPreferredLocale = try LocaleIdentifier.shellLocalization(first)
            return .undefined
        case "DollarVM.setGlobalConstRedeclarationShouldNotThrow":
            allowGlobalConstRedeclaration = true
            return .undefined
        case "DollarVM.abort":
            // A failed asynchronous WebKit assertion must reach the shell process.
            throw ShellAssertionAbort()
        case "DollarVM.markPromiseAsHandled":
            guard let id = objectID(value), let record = heap[id].promise else { throw Problem.js("TypeError") }
            record.handled = true
            return .undefined
        case "DollarVM.rejectPromiseAsHandled":
            guard let id = objectID(value), let record = heap[id].promise else { throw Problem.js("TypeError") }
            if record.outcome == nil {
                record.handled = true
                settle(id, PromiseOutcome(value:args.dropFirst().first ?? .undefined, rejected:true))
            }
            return .undefined
        case "DollarVM.useJIT","DollarVM.baselineJITTrue","DollarVM.dfgTrue","DollarVM.ftlTrue": return .bool(false)
        case "DollarVM.llintTrue": return .bool(true)
        case "DollarVM.gc":
            heap.collectionRequested = true
            scopes.collect(trim:true)
            return .undefined
        case "DollarVM.gcSweepAsynchronously":
            heap.collectionRequested = true
            return .undefined
        case "DollarVM.make16BitStringIfPossible": return try .string(textValue(value))
        case "DollarVM.globalObjectForObject":
            guard let id = objectID(value) else { throw typeError("Expected first argument to be an object") }
            return .object(realmRecords[heap[id].realmID].global)
        case "DollarVM.createGlobalObject": return try createBuiltinGlobal(prototype:value)
        case "DollarVM.createGlobalProxy":
            guard let id = objectID(value), heap[id].realmID != 0,
                  realmRecords[heap[id].realmID].global == id else { return .undefined }
            let handler = allocate(HeapObject(prototype:nil))
            return try makeProxy([value,handler],revocable:false)
        case "DollarVM.toCacheableDictionary","DollarVM.toUncacheableDictionary":
            guard let id = objectID(value) else { throw typeError("Expected first argument to be an object") }
            heap[id].values.changeIndexStorage(packed:false)
            return value
        case "DollarVM.ensureArrayStorage","DollarVM.flattenDictionaryObject":
            if let id = objectID(value) {
                let packed = heap[id].arrayLength != nil
                heap[id].values.changeIndexStorage(packed:packed)
            }
            return .undefined
        default: throw InterpreterFault.invalidProgram
        }
    }
}

package struct ShellAssertionAbort: Error {}

let shellIntrinsicNames: Set<String> = [
    "argument", "argumentCount", "arrayPush", "getByIdDirect", "getByIdDirectPrivate", "getPrototypeOf",
    "idWithProfile", "isCallable", "isConstructor", "isJSArray", "isObject", "isProxyObject",
    "isTypedArrayView", "isUndefinedOrNull", "putByIdDirect", "putByIdDirectPrivate", "sameValue", "toObject"
]

extension JavaScriptRealm {
    func shellIntrinsic(_ name: String, _ args: [Value]) throws -> Value {
        let value = args.first ?? .undefined, second = args.dropFirst().first ?? .undefined
        switch name {
        case "argument":
            let index = try numberValue(value)
            guard index >= 0, index < Double(shellArgumentCount), index.rounded(.towardZero) == index else { return .undefined }
            return shellArgument(at:Int(index))
        case "argumentCount": return .number(Double(shellArgumentCount))
        case "idWithProfile": return value
        case "isObject": return .bool(objectID(value) != nil)
        case "isCallable": return .bool(isCallable(value))
        case "isConstructor": return .bool(isConstructor(value))
        case "isJSArray": return try invokeCallback(builtin("Array.isArray"), receiver:.undefined, arguments:[value])
        case "isProxyObject": return .bool(objectID(value).map { heap[$0].proxy != nil } ?? false)
        case "isTypedArrayView": return .bool(objectID(value).map { heap[$0].view?.kind != nil } ?? false)
        case "isUndefinedOrNull": return .bool(value.same(.undefined) || value.same(.null))
        case "sameValue": return .bool(sameValue(value,second))
        case "getPrototypeOf": return try invokeCallback(builtin("Object.getPrototypeOf"),receiver:.undefined,arguments:[value])
        case "arrayPush":
            guard let id = objectID(value), let length = heap[id].arrayLength else { throw Problem.js("TypeError") }
            if length < UInt32.max {
                try defineOwn(id,indexedKey(Int(length)),PropertyDescriptor(enumerable:true,configurable:true,writable:true,value:second))
            }
            return .undefined
        case "toObject", "getByIdDirect", "putByIdDirect", "getByIdDirectPrivate", "putByIdDirectPrivate":
            if value.same(.null) || value.same(.undefined) {
                let text = value.same(.null) ? "null" : "undefined"
                if name == "toObject", case .string(let message) = second, !message.isEmpty {
                    throw typeError(String(decoding:message,as:UTF16.self))
                }
                throw typeError(text + " is not an object")
            }
            let object = try requireObject(value)
            if name == "toObject" { return object }
            guard let id = objectID(object) else { throw InterpreterFault.invalidProgram }
            let key = try propertyKey(second)
            if name == "getByIdDirect" {
                guard let descriptor = try ownDescriptor(id,key) else { return .undefined }
                if let getter = descriptor.getter { return try readAccessor(getter, receiver:value) }
                return descriptor.value ?? .undefined
            }
            let field = args.dropFirst(2).first ?? .undefined
            if name == "putByIdDirect" { heap[id].set(key,field); return .undefined }
            guard case .string(let privateKey) = key else { throw Problem.js("TypeError") }
            if name == "getByIdDirectPrivate" { return heap[id].builtinPrivateFields?[privateKey] ?? .undefined }
            if heap[id].builtinPrivateFields == nil { heap[id].builtinPrivateFields = [:] }
            heap[id].builtinPrivateFields?[privateKey] = field
            return .undefined
        default: throw InterpreterFault.invalidProgram
        }
    }
}

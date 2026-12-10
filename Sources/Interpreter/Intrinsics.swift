extension JavaScriptRealm {
    func installIntrinsics() {
        let objectPrototypeID = heap.count
        appendObject(HeapObject())
        prototypes["Object"] = objectPrototypeID
        appendObject(HeapObject(prototype: prototypes["Object"], values: PropertyStorage(globalObject: true)))
        for name in ["Function", "Array", "String", "Number", "Boolean", "BigInt", "Symbol", "Promise", "Error"] + errorClasses.subtracting(["Error"]).sorted() {
            let id = heap.count
            let parent = errorClasses.contains(name) && name != "Error" ? prototypes["Error"] : objectPrototypeID
            appendObject(HeapObject(prototype: parent))
            prototypes[name] = id
            if name != "Function" { heap[id].hidden("constructor", builtin(name)) }
            if errorClasses.contains(name) {
                heap[id].hidden("name", .string(Units(name.utf16)))
                heap[id].hidden("message", .string([]))
            }
            heap[global].hidden(name, builtin(name))
        }
        if let fn = prototypes["Function"] {
            heap[fn].hidden("length", .number(0))
            heap[fn].hidden("name", .string([]))
            heap[fn].readOnly.insert(Units("length".utf16))
            heap[fn].readOnly.insert(Units("name".utf16))
        }
        if let id = prototypes["String"] {
            let length = Units("length".utf16)
            heap[id].hidden("length", .number(0))
            heap[id].readOnly.insert(length)
            heap[id].permanent.insert(length)
        }
        if let id = prototypes["Array"] {
            heap[id].arrayLength = 0
            heap[id].hidden("length", .number(0))
            heap[id].permanent.insert(Units("length".utf16))
        }
        for (name, value) in [("String", Value.string([])), ("Boolean", .bool(false)), ("Number", .number(0))] {
            if let id = prototypes[name] { heap[id].boxed = value }
        }
        let protoKey = Units("__proto__".utf16)
        heap[objectPrototypeID].hidden("__proto__", .undefined)
        heap[objectPrototypeID].accessors[protoKey] = Accessor(getter: builtin("get __proto__"), setter: builtin("set __proto__"))
        heap[objectPrototypeID].hidden("constructor", builtin("Object"))
        heap[global].hidden("Object", builtin("Object"))
        heap[global].hidden("globalThis", .object(global))
        heap[global].hidden("undefined", .undefined)
        heap[global].hidden("NaN", .number(.nan))
        heap[global].hidden("Infinity", .number(.infinity))
        for key in ["undefined", "NaN", "Infinity"] {
            heap[global].readOnly.insert(Units(key.utf16))
            heap[global].permanent.insert(Units(key.utf16))
        }
        for name in ["eval", "isNaN", "isFinite", "parseInt", "parseFloat"] { heap[global].hidden(name, builtin(name)) }

        for (name, methods) in [
            "Object": ["toString", "valueOf", "hasOwnProperty", "propertyIsEnumerable", "isPrototypeOf", "__defineGetter__", "__defineSetter__", "__lookupGetter__", "__lookupSetter__"],
            "Promise": ["then", "catch", "finally"], "Error": ["toString"], "Function": ["toString", "apply", "call", "bind"],
            "Array": ["keys", "entries", "values", "push", "pop", "join", "indexOf", "includes", "at", "slice", "reverse", "toString", "map", "forEach", "some", "every", "filter", "reduce", "reduceRight", "find", "findIndex"],
            "String": ["toString", "valueOf", "charAt", "charCodeAt", "at", "indexOf", "includes", "startsWith", "endsWith",
                       "slice", "substring", "concat", "repeat", "trim", "trimStart", "trimEnd"],
            "Symbol": ["valueOf", "toString"], "BigInt": ["valueOf", "toString","toLocaleString"], "Boolean": ["valueOf", "toString"], "Number": ["valueOf", "toString", "toLocaleString", "toFixed", "toExponential", "toPrecision"],
        ] {
            guard let id = prototypes[name] else { continue }
            for method in methods { heap[id].hidden(method, builtin(name + ".prototype." + method)) }
            if name == "Function" {
                for property in ["arguments", "caller"] {
                    heap[id].hidden(property, .undefined)
                    heap[id].accessors[Units(property.utf16)] = Accessor(getter: builtin("Function.prototype.get " + property),
                                                                        setter: builtin("Function.prototype.set " + property))
                }
                heap[id].hidden("constructor", builtin("Function"))
            }
        }
        for (name, methods) in [
            "Error": ["captureStackTrace","isError"], "Promise": ["resolve", "reject", "all", "allSettled", "any", "race", "withResolvers", "try"], "Symbol": ["for", "keyFor"],
            "Object": ["is", "keys", "getOwnPropertySymbols", "getOwnPropertyNames", "hasOwn", "create", "getPrototypeOf", "getOwnPropertyDescriptor", "getOwnPropertyDescriptors", "fromEntries", "defineProperty", "defineProperties", "assign", "entries", "values", "setPrototypeOf",
                       "preventExtensions", "isExtensible", "seal", "freeze", "isSealed", "isFrozen"],
            "Array": ["isArray", "of", "fromAsync"], "String": ["fromCharCode", "fromCodePoint"],
            "Number": ["isNaN", "isFinite", "isInteger", "isSafeInteger"], "BigInt": ["asIntN", "asUintN"],
        ] {
            for method in methods { staticMembers[name, default: [:]][Units(method.utf16)] = builtin(name + "." + method) }
        }
        for (key, number) in ["NaN": Double.nan, "POSITIVE_INFINITY": .infinity, "NEGATIVE_INFINITY": -.infinity,
                              "MAX_VALUE": .greatestFiniteMagnitude, "MIN_VALUE": .leastNonzeroMagnitude,
                              "EPSILON": .ulpOfOne, "MAX_SAFE_INTEGER": 9007199254740991, "MIN_SAFE_INTEGER": -9007199254740991] {
            staticMembers["Number", default: [:]][Units(key.utf16)] = .number(number)
        }
        for name in ["parseInt", "parseFloat"] { staticMembers["Number", default: [:]][Units(name.utf16)] = builtin(name) }
        let math = heap.count
        appendObject(HeapObject(prototype: prototypes["Object"]))
        let constants: [(String,Double)] = [
            ("E",2.718281828459045), ("LN2",0.6931471805599453), ("LN10",2.302585092994046),
            ("LOG2E",1.4426950408889634), ("LOG10E",0.4342944819032518), ("PI",.pi),
            ("SQRT1_2",0.7071067811865476), ("SQRT2",1.4142135623730951)
        ]
        for (name, value) in constants {
            heap[math].hidden(name, .number(value))
            heap[math].readOnly.insert(Units(name.utf16))
            heap[math].permanent.insert(Units(name.utf16))
        }
        for name in ["abs","acos","asin","atan","acosh","asinh","atanh","atan2","cbrt","ceil","clz32","cos","cosh",
                     "exp","expm1","floor","fround","hypot","log","log10","log1p","log2","max","min","pow","random",
                     "round","sign","sin","sinh","sqrt","tan","tanh","trunc","imul","f16round","sumPrecise"] {
            heap[math].hidden(name, builtin("Math." + name))
        }
        heap[global].hidden("Math", .object(math))
        setTag(math, "Math")
        installSymbols()
        heap[global].hidden("Proxy", builtin("Proxy"))
        if let ctor = objectID(builtin("Proxy")) { heap[ctor].hidden("revocable", builtin("Proxy.revocable")) }
        installReflect()
        installIterators()
        installIteratorHelpers()
        installCollections()
        installDates()
        installJSON()
        installTextOperations()
        installIntl()
        installGenerators()
        installPromises()
        installAsyncFunctions()
        installAsyncGenerators()
        installBinary()
        if webAssemblyEnabled { installWebAssembly() }
        installAtomics()
        installRegExp()
        if let id = prototypes["Array"] {
            var unscopables = HeapObject()
            for name in ["at","copyWithin","entries","fill","find","findIndex","findLast","findLastIndex","flat","flatMap","includes","keys","toReversed","toSorted","toSpliced","values"] {
                unscopables.set(Units(name.utf16), .bool(true))
            }
            let list = allocate(unscopables), key = PropertyKey.symbol(.wellKnown("unscopables"))
            heap[id].set(key, list); heap[id].nonEnumerable.insert(key); heap[id].readOnly.insert(key)
            for method in additionalArrayMethods { heap[id].hidden(method,builtin("Array.prototype."+method)) }
        }
        if let ctor = objectID(builtin("Array")) { installSpecies(ctor, for:"Array") }
        if let obj = prototypes["Object"] { heap[obj].hidden("toLocaleString",builtin("Object.prototype.toLocaleString")) }
    }

    func makeMasquerader() -> Value {
        var object = HeapObject(prototype:prototypes["Object"])
        object.masqueradesAsUndefined = true
        object.hidden("length", .number(0))
        object.hidden("name", .string(Units("IsHTMLDDA".utf16)))
        object.readOnly.formUnion(object.keys)
        return allocate(object)
    }

    func typeError(_ message: String) -> GuestThrow {
        GuestThrow(value: newError("TypeError", message: Units(message.utf16)))
    }

    func rangeError(_ message: String) -> GuestThrow {
        GuestThrow(value:newError("RangeError", message:Units(message.utf16)))
    }

    func newError(_ name: String, detail: String?) -> Value {
        newError(name,message:detail.map { Units($0.utf16) })
    }

    func newError(_ name: String, message: Units?) -> Value {
        var obj = HeapObject(prototype: prototypes[name], errorClass: name)
        if let message { obj.hidden("message", .string(message)) }
        captureErrorStack(&obj)
        return allocate(obj)
    }

    func constructError(_ name: String, prototype: Int?, args: [Value]) throws -> Value {
        let aggregate = name == "AggregateError"
        let message = args.dropFirst(aggregate ? 1 : 0).first ?? .undefined
        let options = args.dropFirst(aggregate ? 2 : 1).first ?? .undefined
        var result = HeapObject(prototype:prototype,errorClass:name)
        if !message.same(.undefined) { result.hidden("message",try .string(textValue(message))) }
        if objectID(options) != nil, try hasProperty(options,Units("cause".utf16)) {
            result.hidden("cause",try property(options,Units("cause".utf16)))
        }
        if aggregate {
            let iterator = try iteration(args.first ?? .undefined,keys:false)
            var errors: [Value] = []
            while let error = try next(iterator) {
                guard errors.count < 100_000 else { throw Problem.limit("aggregate error length") }
                errors.append(error)
            }
            result.hidden("errors",makeArray(errors))
        }
        captureErrorStack(&result)
        return allocate(result)
    }

    func makeArray(_ values: [Value]) -> Value {
        makeArray(values, length:UInt32(values.count))
    }

    func makeArrayWithHoles(length: UInt32) -> Value {
        makeArray([], length:length)
    }

    private func makeArray(_ values: [Value], length: UInt32) -> Value {
        var obj = HeapObject(prototype: prototypes["Array"], arrayLength:length, values:PropertyStorage(packed:values))
        obj.hidden("length", .number(Double(length)))
        obj.permanent.insert(Units("length".utf16))
        return allocate(obj)
    }

    func arrayValues(_ value: Value) throws -> [Value] {
        let n = try numberValue(property(value, Units("length".utf16)))
        guard !n.isNaN && n > 0 else { return [] }
        guard n <= 100_000 else { throw Problem.limit("array operation length") }
        // Length has already been read. A complete prefix of own data elements
        // can supply the same argument snapshot without indexed property Gets.
        if case .object(let id) = value, let elements = heap.existingNumericPrefix(id,writing:false),
           elements.count == Int(n) {
            return elements.boxed
        }
        if case .object(let id) = value, heap[id].arrayLength != nil {
            return try (0..<Int(n)).map { i in
                let key = indexedKey(i)
                if heap[id].accessors[key] == nil, let element = heap[id].values[key] { return element }
                return try property(value, key)
            }
        }
        return try (0..<Int(n)).map { try property(value, indexedKey($0)) }
    }

    func primitive(_ value: Value, preferString: Bool = false, defaultHint: Bool = false) throws -> Value {
        guard objectID(value) != nil else { return value }
        let exotic = try property(value, .symbol(.wellKnown("toPrimitive")))
        if !exotic.same(.undefined) && !exotic.same(.null) {
            guard isCallable(exotic) else { throw typeError("Symbol.toPrimitive is not a function, undefined, or null") }
            let hint = preferString ? "string" : defaultHint ? "default" : "number"
            let result = try invokeCallback(exotic, receiver: value, arguments: [.string(Units(hint.utf16))])
            guard objectID(result) == nil else { throw typeError("Symbol.toPrimitive returned an object") }
            return result
        }
        return try ordinaryPrimitive(value, preferString: preferString)
    }

    private func errorText(_ name: Units, _ message: Units) -> Value {
        .string(name.isEmpty ? message : message.isEmpty ? name : name + [58,32] + message)
    }

    func ordinaryPrimitive(_ value: Value, preferString: Bool) throws -> Value {
        for name in preferString ? ["toString", "valueOf"] : ["valueOf", "toString"] {
            let method = try property(value, Units(name.utf16))
            if case .constructor("Object.prototype.valueOf",_) = method, objectID(value) != nil { continue }
            if case .constructor("Error.prototype.toString",_) = method, case .object(let id) = value,
               case .string(let label) = directDataProperty(id,Units("name".utf16)),
               case .string(let message) = directDataProperty(id,Units("message".utf16)) {
                return errorText(label,message)
            }
            if isCallable(method) {
                let result = try invokeCallback(method, receiver: value, arguments: [])
                if objectID(result) == nil { return result }
            }
        }
        throw typeError("No default value")
    }

    func textValue(_ value: Value) throws -> Units {
        let result = try primitive(value, preferString: true)
        if case .symbol = result { throw typeError("Cannot convert a symbol to a string") }
        return try result.text()
    }

    func numberValue(_ value: Value) throws -> Double {
        if case .number(let number) = value { return number }
        return try primitiveNumber(primitive(value))
    }

    private func primitiveNumber(_ value: Value) throws -> Double {
        switch value {
        case .bigint: throw typeError("Conversion from 'BigInt' to 'number' is not allowed.")
        case .symbol: throw typeError("Cannot convert a symbol to a number")
        case .string(let units) where units.count <= 256:
            if let cached = lastNumericString, units == cached.units { return cached.number }
            let number = try value.numeric()
            lastNumericString = (units,number)
            return number
        default: return try value.numeric()
        }
    }

    func applyBinary(_ op: String, _ a: Value, _ b: Value) throws -> Value {
        if case .number = a, case .number = b { return try binary(op, a, b) }
        if op == "===" || op == "!==" { return try binary(op, a, b) }
        if op == "==" || op == "!=" {
            if (a.masqueradesAsUndefined(in:self) && (b.same(.undefined) || b.same(.null))) || (b.masqueradesAsUndefined(in:self) && (a.same(.undefined) || a.same(.null))) {
                return .bool(op == "==")
            }
            let lhs = objectID(a) != nil, rhs = objectID(b) != nil
            if lhs == rhs || a.same(.null) || a.same(.undefined) || b.same(.null) || b.same(.undefined) {
                return try binary(op, a, b)
            }
        }
        if ["-","*","/","%","**","&","|","^","<<",">>",">>>"].contains(op) {
            func numericOperand(_ operand: Value) throws -> Value {
                let value = try primitive(operand)
                if case .bigint = value { return value }
                return try .number(primitiveNumber(value))
            }
            let left = try numericOperand(a)
            let right = try numericOperand(b)
            return try binaryPrimitives(op,left,right)
        }
        let defaultHint = ["+", "==", "!="].contains(op)
        let left = try primitive(a, defaultHint:defaultHint)
        // JSC rejects a Symbol on the left of a relational comparison before
        // invoking the right operand's primitive conversion.
        if case .symbol = left, ["<","<=",">",">="].contains(op) { throw typeError("Cannot convert a symbol to a number") }
        return try binaryPrimitives(op, left, primitive(b, defaultHint:defaultHint))
    }

    private func binaryPrimitives(_ op: String, _ left: Value, _ right: Value) throws -> Value {
        do {
            return try binary(op, left, right, stringLimit:stringUnitLimit)
        } catch Problem.js("TypeError", nil) {
            switch (left, right) {
            case (.symbol, .string), (.string, .symbol):
                throw typeError(op == "+" ? "Cannot convert a symbol to a string" : "Cannot convert a symbol to a number")
            case (.symbol, _), (_, .symbol): throw typeError("Cannot convert a symbol to a number")
            case (.bigint, _), (_, .bigint):
                if op == ">>>" { throw typeError("BigInt does not support >>> operator") }
                let operations = ["+":"addition", "-":"subtraction", "*":"multiplication", "/":"division", "%":"remainder",
                                  "**":"exponentiation", "&":"bitwise 'and' operation", "|":"bitwise 'or' operation",
                                  "^":"bitwise 'xor' operation", "<<":"left shift operation", ">>":"signed right shift operation"]
                if let operation = operations[op] { throw typeError("Invalid mix of BigInt and other type in \(operation).") }
            default: break
            }
            throw Problem.js("TypeError")
        } catch Problem.js("RangeError", nil) {
            if op == "+", left.typeName == "string" || right.typeName == "string" { throw rangeError("Out of memory") }
            if case .bigint = left, case .bigint(let b) = right {
                if b.isZero && (op == "/" || op == "%") {
                    throw GuestThrow(value:newError("RangeError", message:Units("0 is an invalid divisor value.".utf16)))
                }
                if op == "**" && b.negative {
                    throw GuestThrow(value:newError("RangeError", message:Units("Negative exponent is not allowed".utf16)))
                }
            }
            throw Problem.js("RangeError")
        }
    }

    private func join(_ value: Value, length: Int, separator: Units) throws -> Units {
        guard joining.count < 64 else { throw Problem.limit("array conversion depth") }
        if case .object(let id) = value {
            if joining.contains(id) { return [] }
            joining.append(id)
        }
        defer { if case .object = value { joining.removeLast() } }
        var joined = StringJoin(separator:separator)
        func string(_ value: Value) throws -> Units {
            try value.same(.null) || value.same(.undefined) ? [] : textValue(value)
        }
        // Only skip holes when neither lookup nor conversion can run guest code.
        if length >= 4096, let id = objectID(value), heap[id].arrayLength != nil,
           heap[id].proxy == nil, heap[id].accessors.isEmpty, heap[id].values.count < length/4,
           hasOrdinaryIndexedPrototypes(id) {
            let indices = heap[id].keys.compactMap(arrayIndex).map(Int.init).filter { $0 < length }.sorted()
            if !indices.contains(where: { heap[id].values[indexedKey($0)].flatMap(objectID) != nil }) {
                var next = 0
                for i in indices {
                    try joined.append([],copies:i-next,in:self)
                    if let item = heap[id].values[indexedKey(i)] { try joined.append(string(item),in:self) }
                    next = i+1
                }
                try joined.append([],copies:length-next,in:self)
                return joined.text
            }
        }
        for i in 0..<length {
            if i & 16_383 == 0 { try pollNativeTraversal() }
            try joined.append(string(property(value,indexedKey(i))),in:self)
        }
        return joined.text
    }

    func native(_ name: String, _ receiver: Value, _ args: [Value], construct: Bool) throws -> Value {
        if construct && ((name.contains(".") && name != "Intl.Locale" && IntlKind(rawValue: name) == nil) || ["isNaN", "isFinite", "parseInt", "parseFloat"].contains(name)) { throw Problem.js("TypeError") }
        if name == "Array.prototype.map" { return try arrayCallback(name,receiver,args) }
        if let entry = CollectionKind.builtins[name] {
            return try collectionMethod(entry.kind,entry.method,receiver,args)
        }
        if name.hasPrefix("WebAssembly.") { return try wasmMethod(name, receiver: receiver, args: args) }
        if name.hasSuffix(".get [Symbol.species]") { return receiver }
        if name == "RegExp" || name.hasPrefix("RegExp.") || name == "RegExpStringIterator.prototype.next" {
            return try regexNative(name, receiver, args, construct: construct)
        }
        if name.hasPrefix("String.prototype.") {
            switch name {
            case "String.prototype.toString", "String.prototype.valueOf":
                return try nativeScalar(name, receiver, args, construct:construct)
            case "String.prototype.[Symbol.iterator]": return try iteratorMethod(name, receiver)
            default:
                if let method = regexStringBuiltins[name] { return try regexString(method, receiver, args) }
                return try stringMethod(name, receiver, args)
            }
        }
        if name.hasPrefix("Math.") { return try mathMethod(name, args) }
        return try nativeBuiltin(name, receiver, args, construct: construct)
    }

    private func nativeBuiltin(_ name: String, _ receiver: Value, _ args: [Value], construct: Bool) throws -> Value {
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        if name.hasPrefix("Segments.") || name.hasPrefix("SegmentIterator.") { return try segmentMethod(name, receiver: receiver, argument: a) }
        if name.hasPrefix("Agent.") || name == "TestShell.setTimeout" || name == "TestShell.waitForReport" { return try callAgent(name,args) }
        #if os(macOS)
        if name.hasPrefix("Web."), let browser {
            return try browser.call(name, receiver: receiver, arguments: args)
        }
        #endif
        if name == "Document.get title" || name == "Document.set title" {
            guard let documentTitle, let document = heap[global].values[Units("document".utf16)],
                  receiver.same(document) else { throw Problem.js("TypeError") }
            if name == "Document.get title" { return .string(Units(documentTitle.read().utf16)) }
            documentTitle.write(String(decoding: try textValue(a), as: UTF16.self))
            return .undefined
        }
        if name.hasPrefix("Intl."), let kind = IntlKind(rawValue: name.split(separator: ".").prefix(2).joined(separator: ".")) {
            return try intlService(kind, name: name, receiver: receiver, args: args, construct: construct)
        }
        if name.hasPrefix("Intl.") { return try intlLocale(name, receiver, args, construct: construct) }
        if name == "Number.prototype.toLocaleString" {
            let value = objectID(receiver).flatMap { heap[$0].boxed } ?? receiver
            guard case .number = value else { throw Problem.js("TypeError") }
            return try localizedNumber(value, args: args)
        }
        if name.hasPrefix("Number.prototype."), let method = name.split(separator: ".").last, ["toString","toPrecision","toExponential","toFixed"].contains(method) {
            return try numberFormat(String(method), receiver, a)
        }
        if name.hasPrefix("JSON.") { return try jsonMethod(name, args) }
        if uriFunctions.contains(name) {
            guard !construct else { throw Problem.js("TypeError") }
            return try .string(uriTransform(name, textValue(a)))
        }
        if name == "String.raw" { return try rawString(args) }
        if name == "Proxy" || name == "Proxy.revocable" {
            guard construct || name == "Proxy.revocable" else { throw typeError("calling Proxy constructor without new is invalid") }
            return try makeProxy(args, revocable: !construct)
        }
        if name == "FinalizationRegistry" {
            guard construct, isCallable(a) else { throw Problem.js("TypeError") }
            return allocate(HeapObject(slots: .init(finalizationRegistry: FinalizationRegistryRecord(cleanup: a)), prototype: prototypes[name]))
        }
        if name.hasPrefix("FinalizationRegistry.prototype.") {
            guard let id = objectID(receiver), let registry = heap[id].finalizationRegistry else { throw Problem.js("TypeError") }
            if name.hasSuffix(".unregister") { return try .bool(registry.unregister(a,in:self)) }
            try registry.register(target: a, held: b, token: args.count > 2 ? args[2] : .undefined,in:self)
            return .undefined
        }
        if name == "WeakRef" {
            guard construct else { throw typeError("calling WeakRef constructor without new is invalid") }
            guard canHoldWeakly(a) else { throw typeError("First argument to WeakRef should be an object or a non-registered symbol") }
            keepDuringJob(a)
            return allocate(HeapObject(slots: .init(weakTarget: a), prototype: prototypes["WeakRef"]))
        }
        if name == "WeakRef.prototype.deref" {
            guard let id = objectID(receiver), let target = heap[id].weakTarget else { throw Problem.js("TypeError") }
            keepDuringJob(target)
            return target
        }
        if name.hasSuffix(".[Symbol.dispose]") || name.hasSuffix(".[Symbol.asyncDispose]") {
            return try disposeIterator(receiver, async:name.hasSuffix("[Symbol.asyncDispose]"))
        }
        if name.hasPrefix("DisposableStack.") || name.hasPrefix("AsyncDisposableStack.") {
            return try disposalMethod(name,receiver:receiver,args:args)
        }
        if name.hasPrefix("Iterator.") && name != "Iterator.prototype.[Symbol.iterator]" || name.hasPrefix("IteratorHelper.") || name.hasPrefix("WrapForValidIterator.") {
            return try iteratorBuiltin(name, receiver, args)
        }
        if name.hasPrefix("ShadowConsole.") {
            return try shadowConsoleMethod(name, argument: a)
        }
        if name == "ShadowRealm" || name.hasPrefix("ShadowRealm.prototype.") {
            return try shadowRealmMethod(name, receiver: receiver, args: args, construct: construct)
        }
        if name.hasPrefix("Temporal.") || name == "Date.prototype.toTemporalInstant" { return try temporalMethod(name, receiver, args) }
        if name == "Date" || name.hasPrefix("Date.") { return try dateMethod(name, receiver, args, construct: construct) }
        if name == "Object.groupBy" || name == "Map.groupBy" { return try groupItems(name, args) }
        if let kind = CollectionKind(rawValue:name) {
            return try collectionMethod(kind,name,receiver,args)
        }
        if name == "MapIterator.prototype.next" || name == "SetIterator.prototype.next" {
            return try collectionNext(name, receiver)
        }
        if name.hasPrefix("DollarVM.") { return try dollarVMMethod(name, args) }
        if name.hasPrefix("ShellIntrinsic.") { return try shellIntrinsic(String(name.dropFirst("ShellIntrinsic.".count)),args) }
        if name == "TestShell.makeMasquerader" { return makeMasquerader() }
        if name.hasPrefix("Atomics.") || name == "TestShell.waiterListSize" { return try atomicMethod(name,args) }
        if binaryConstructors.contains(name) { return try makeBinary(name,args,construct:construct) }
        if name.hasPrefix("Uint8Array.") { return try byteEncoding(name,receiver,args) }
        if name.hasPrefix("TypedArray.") { return try typedMethod(name,receiver,args) }
        if name.hasPrefix("DataView.") { return try dataViewMethod(name,receiver,args) }
        if name.hasPrefix("ArrayBuffer.") || name.hasPrefix("SharedArrayBuffer.") || name == "$262.detachArrayBuffer" { return try bufferMethod(name,receiver,args) }
        if name.hasPrefix("Array.prototype."), let method = name.split(separator:".").last, additionalArrayMethods.contains(String(method)) {
            return try arrayOperation(String(method),receiver,args)
        }
        if name == "Array.fromAsync" { return try arrayFromAsync(receiver, args) }
        if name == "Array.from" { return try arrayFrom(receiver,args) }
        if name == "Array.prototype.concat" { return try arrayConcat(receiver,args) }
        if name == "Symbol" || name.hasPrefix("Symbol.") || name == "get description" {
            return try symbolMethod(name, receiver, a, construct: construct)
        }
        if ["Iterator.prototype.[Symbol.iterator]", "ArrayIterator.prototype.next",
            "StringIterator.prototype.next", "Array.prototype.keys", "Array.prototype.values", "Array.prototype.entries"].contains(name) {
            return try iteratorMethod(name, receiver)
        }
        if name.hasPrefix("AsyncFromSyncIterator.prototype.") {
            return try asyncFromSync(String(name.dropFirst("AsyncFromSyncIterator.prototype.".count)), receiver, args)
        }
        if name == "AsyncIterator.prototype.[Symbol.asyncIterator]" { return receiver }
        if name.hasPrefix("AsyncGenerator.prototype.") {
            return try enqueueGenerator(String(name.dropFirst("AsyncGenerator.prototype.".count)), receiver, a)
        }
        if name.hasPrefix("Generator.prototype.") {
            return try resumeGenerator(String(name.dropFirst("Generator.prototype.".count)), receiver: receiver, value: a)
        }
        if name == "Function.prototype.[Symbol.hasInstance]" { return try .bool(ordinaryInstanceOf(a, receiver)) }
        if ["Promise.all", "Promise.allSettled", "Promise.race", "Promise.any"].contains(name) { return try promiseGroup(name, receiver, a) }
        if name == "Promise" || name.hasPrefix("Promise.") { return try promiseMethod(name, receiver, args, construct: construct) }
        if name.hasPrefix("Reflect.") { return try reflect(name, args) }
        if name == "Array" || name.hasPrefix("Array.") { return try nativeArray(name, receiver, args) }
        if name == "Object" || name.hasPrefix("Object.") || name == "get __proto__" || name == "set __proto__" {
            return try nativeObject(name, receiver, args)
        }
        if name.hasPrefix("TestShell.") || name == "print" || name == "$262.createRealm" || name == "$262.globalObjectFor" {
            return try nativeTestHost(name, receiver, args, construct: construct)
        }
        return try nativeScalar(name, receiver, args, construct: construct)
    }

    private func nativeArray(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let a = args.first ?? .undefined
        switch name {
        case "Array.of":
            guard isConstructor(receiver) else { return makeArray(args) }
            let obj = try invokeCallback(receiver, receiver: .undefined, arguments: [.number(Double(args.count))], newTarget: receiver)
            guard let id = objectID(obj) else { throw InterpreterFault.invalidProgram }
            for (i,v) in args.enumerated() { try createDataProperty(id, Units(String(i).utf16), v) }
            try setProperty(id, Units("length".utf16), .number(Double(args.count)), throwing: true)
            return obj
        case "Array":
            if name == "Array", args.count == 1, case .number = a {
                let result = makeArray([])
                if case .object(let id) = result { try setProperty(id, Units("length".utf16), a) }
                return result
            }
            return makeArray(args)
        case "Array.isArray": return try .bool(isArray(a, caller:"Array.isArray"))
        case "Array.prototype.map", "Array.prototype.filter", "Array.prototype.reduce", "Array.prototype.reduceRight",
             "Array.prototype.forEach", "Array.prototype.some", "Array.prototype.every", "Array.prototype.find", "Array.prototype.findIndex":
            return try arrayCallback(name, receiver, args)
        case "Array.prototype.toString":
            let method = try property(receiver, Units("join".utf16))
            if isCallable(method) { return try invokeCallback(method, receiver: receiver, arguments: []) }
            _ = try isArray(receiver,caller:"Array.isArray")
            return try native("Object.prototype.toString", receiver, [], construct: false)
        case "Array.prototype.join":
            let obj = try requireObject(receiver), n = try toLength(property(obj, Units("length".utf16)))
            return try .string(join(obj, length: n, separator: a.same(.undefined) ? [44] : textValue(a)))
        case "Array.prototype.push", "Array.prototype.pop", "Array.prototype.at", "Array.prototype.indexOf", "Array.prototype.includes", "Array.prototype.slice", "Array.prototype.reverse":
            return try indexedArrayMethod(String(name.dropFirst("Array.prototype.".count)), receiver, args)
        default: throw Problem.unsupported("intrinsic " + name)
        }
    }

    private func nativeObject(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        switch name {
        case "Object":
            switch a {
            case .object, .constructor: return a
            case .null, .undefined: return allocate(HeapObject(prototype: prototypes["Object"]))
            default: return box(a)
            }
        case "Object.is":
            if case .number(let x) = a, case .number(let y) = b { return .bool(x.bitPattern == y.bitPattern || (x.isNaN && y.isNaN)) }
            return .bool(a.same(b))
        case "Object.create":
            if !a.same(.null) && objectID(a) == nil { throw typeError("Object prototype may only be an Object or null.") }
            let result = allocate(HeapObject(prototype: objectID(a)))
            if !b.same(.undefined), let id = objectID(result) { try defineProperties(id, from: b) }
            return result
        case "Object.fromEntries":
            if a.same(.null) || a.same(.undefined) { throw typeError(a.same(.null) ? "null is not an object" : "undefined is not an object") }
            let it = try iteration(a, keys: false)
            var result = HeapObject(prototype: prototypes["Object"])
            while let entry = try next(it) {
                do {
                    guard objectID(entry) != nil else { throw typeError("Object.fromEntries requires the first iterable parameter yields objects") }
                    let raw = try property(entry, [48])
                    let val = try property(entry, [49])
                    result.set(try propertyKey(raw), val)
                } catch { _ = try? close(it); throw error }
            }
            return allocate(result)
        case "Object.getOwnPropertyDescriptors":
            guard let id = try objectID(requireObject(a)) else { throw InterpreterFault.invalidProgram }
            var result = HeapObject(prototype: prototypes["Object"])
            for key in try ownPropertyKeys(id) {
                if let d = try ownDescriptor(id, key) { result.set(key, descriptorObject(d)) }
            }
            return allocate(result)
        case "Object.defineProperties":
            guard let id = objectID(a) else { throw Problem.js("TypeError") }
            try defineProperties(id, from: b)
            return a
        case "Object.getPrototypeOf", "get __proto__":
            let base = name == "get __proto__" ? receiver : a
            if base.same(.null) || base.same(.undefined) { throw nonObjectArgumentError(base) }
            return try objectPrototype(base).map(objectValue) ?? .null
        case "Object.setPrototypeOf", "set __proto__":
            let base = name == "set __proto__" ? receiver : a, proto = name == "set __proto__" ? a : b
            if base.same(.null) || base.same(.undefined) {
                throw typeError(name == "set __proto__" ? "Object.prototype.__proto__ called on null or undefined" : "Cannot set prototype of undefined or null")
            }
            if !proto.same(.null) && objectID(proto) == nil {
                if name == "set __proto__" { return .undefined }
                throw typeError("Prototype value can only be an object or null")
            }
            if let id = objectID(base) { try changePrototype(id, to: objectID(proto)) }
            return name == "set __proto__" ? .undefined : base
        case "Object.getOwnPropertySymbols":
            guard let id = try objectID(requireObject(a)) else { throw InterpreterFault.invalidProgram }
            return try makeArray(ownPropertyKeys(id).compactMap { if case .symbol(let s) = $0 { return .symbol(s) }; return nil })
        case "Object.keys", "Object.getOwnPropertyNames", "Object.entries", "Object.values":
            if a.same(.null) || a.same(.undefined) {
                if name == "Object.values" || name == "Object.entries" { throw typeError(name + " requires that input parameter not be null or undefined") }
                throw nonObjectArgumentError(a)
            }
            let obj = try requireObject(a)
            guard let id = objectID(obj) else { throw InterpreterFault.invalidProgram }
            if name == "Object.keys" {
                return try makeArray(enumerableStrings(id, includeMappedArguments: true).map(Value.string))
            }
            var values: [Value] = []
            for case .string(let key) in try ownPropertyKeys(id) {
                if name != "Object.getOwnPropertyNames", try !ownEnumerable(id, .string(key)) { continue }
                if name == "Object.values" { values.append(try property(obj, key)) }
                else if name == "Object.entries" { values.append(try makeArray([.string(key), property(obj, key)])) }
                else { values.append(.string(key)) }
            }
            return makeArray(values)
        case "Object.isExtensible": return try .bool(objectID(a).map { try extensibleObject($0) } ?? false)
        case "Object.isSealed", "Object.isFrozen":
            guard let id = objectID(a) else { return .bool(true) }
            if try extensibleObject(id) || heap[id].view.map({ $0.kind != nil && $0.length > 0 }) == true { return .bool(false) }
            if heap[id].proxy != nil || heap[id].moduleBindings != nil || heap[id].indexedHost != nil {
                for key in try ownPropertyKeys(id) {
                    if let d = try ownDescriptor(id, key), d.configurable == true || (name == "Object.isFrozen" && d.writable == true) { return .bool(false) }
                }
                return .bool(true)
            }
            return .bool(heap[id].keys.allSatisfy { heap[id].permanent.contains($0) &&
                (name == "Object.isSealed" || heap[id].accessors[$0] != nil || heap[id].readOnly.contains($0)) })
        case "Object.preventExtensions", "Object.seal", "Object.freeze":
            if let id = objectID(a) {
                if heap[id].wasmAggregate != nil { throw typeError("Cannot run preventExtensions operation on WebAssembly GC object") }
                if let p = heap[id].proxy {
                    guard try proxyOperation(p, "preventExtensions", []).booleanValue(in:self) else { throw typeError("Unable to prevent extension in " + name) }
                    if name != "Object.preventExtensions" {
                        for key in try ownPropertyKeys(id) {
                            var d = PropertyDescriptor(configurable: false)
                            if name == "Object.freeze" {
                                guard let old = try ownDescriptor(id, key) else { continue }
                                if old.isData { d.writable = false }
                            }
                            try defineOwn(id, key, d)
                        }
                    }
                    return a
                }
                if let exports = heap[id].moduleBindings, name == "Object.freeze" && !exports.isEmpty { throw Problem.js("TypeError") }
                if heap[id].view?.variableElements == true { throw Problem.js("TypeError") }
                heap[id].extensible = false
                if name != "Object.preventExtensions" {
                    if let host = heap[id].indexedHost, host.length() != 0 { throw typeError("Cannot set indexed properties on this object") }
                    if let view = heap[id].view, view.kind != nil && view.length > 0 { throw typeError("Attempting to store non-configurable property on a typed array at index: 0") }
                    let keys = heap[id].keys
                    heap[id].permanent.formUnion(keys)
                    if name == "Object.freeze" {
                        if let mapped = heap[id].argumentMap {
                            heap[id].argumentMap = [:]
                            for (key, cell) in mapped { heap[id].values[key] = cell.value }
                        }
                        let dataKeys = keys.filter { heap[id].accessors[$0] == nil }
                        heap[id].readOnly.formUnion(dataKeys)
                    }
                }
            }
            return a
        case "Object.assign":
            let target = try requireObject(a)
            guard let id = objectID(target) else { throw InterpreterFault.invalidProgram }
            for source in args.dropFirst() where !source.same(.null) && !source.same(.undefined) {
                let base = try requireObject(source)
                guard let from = objectID(base) else { throw InterpreterFault.invalidProgram }
                for key in try ownPropertyKeys(from) where try ownEnumerable(from, key) {
                    try setProperty(id, key, property(base, key), throwing: true)
                }
            }
            return target
        case "Object.prototype.valueOf": return try requireObject(receiver)
        case "Object.prototype.__defineGetter__", "Object.prototype.__defineSetter__":
            guard let id = try objectID(requireObject(receiver)), isCallable(b) else { throw Problem.js("TypeError") }
            let key = try propertyKey(a)
            var d = PropertyDescriptor(enumerable: true, configurable: true)
            if name.hasSuffix("Getter__") { d.getter = b } else { d.setter = b }
            try defineOwn(id, key, d)
            return .undefined
        case "Object.prototype.__lookupGetter__", "Object.prototype.__lookupSetter__":
            var id = try objectID(requireObject(receiver))
            let key = try propertyKey(a)
            var depth = 0
            while let current = id {
                if let d = try ownDescriptor(current, key) {
                    return (name.hasSuffix("Getter__") ? d.getter : d.setter) ?? .undefined
                }
                guard depth < 250_000 else { throw Problem.limit("prototype lookup") }
                depth += 1
                id = try objectPrototype(objectValue(current))
            }
            return .undefined
        case "Object.prototype.toString":
            let tag: String
            switch receiver {
            case .null: tag = "Null"
            case .undefined: tag = "Undefined"
            case .bool: tag = "Boolean"
            case .number: tag = "Number"
            case .symbol,.bigint: tag = "Object"
            case .string: tag = "String"
            case .constructor: tag = "Function"
            case .object(let id):
                if try isArray(receiver, caller:"Object.prototype.toString") { tag = "Array" } else if isCallable(receiver) { tag = "Function" }
                else if heap[id].argumentMap != nil { tag = "Arguments" }
                else if heap[id].dateValue != nil { tag = "Date" }
                else if heap[id].regexp != nil { tag = "RegExp" }
                else if heap[id].errorClass != nil { tag = "Error" }
                else if let boxed = heap[id].boxed {
                    switch boxed {
                    case .string: tag = "String"
                    case .number: tag = "Number"
                    case .bool: tag = "Boolean"
                    default: tag = "Object"
                    }
                }
                else { tag = "Object" }
            }
            if !receiver.same(.null) && !receiver.same(.undefined),
               case .string(let custom) = try property(receiver, .symbol(.wellKnown("toStringTag"))) {
                return .string(Units("[object ".utf16) + custom + [93])
            }
            return .string(Units("[object \(tag)]".utf16))
        case "Object.prototype.toLocaleString":
            return try invokeCallback(property(receiver,Units("toString".utf16)),receiver:receiver,arguments:[])
        case "Object.prototype.isPrototypeOf":
            guard objectID(a) != nil else { return .bool(false) }
            let proto = try objectID(requireObject(receiver))
            var next = try objectPrototype(a)
            while let id = next { if id == proto { return .bool(true) }; next = try objectPrototype(objectValue(id)) }
            return .bool(false)
        case "Object.hasOwn", "Object.prototype.hasOwnProperty", "Object.prototype.propertyIsEnumerable":
            let base = name == "Object.hasOwn" ? a : receiver
            let obj: Value, key: PropertyKey
            if name == "Object.hasOwn" {
                obj = try requireObject(base)
                key = try propertyKey(b)
            } else {
                key = try propertyKey(a)
                obj = try requireObject(base)
            }
            guard let id = objectID(obj) else { throw InterpreterFault.invalidProgram }
            let d = try ownDescriptor(id, key)
            return .bool(d != nil && (!name.hasSuffix("propertyIsEnumerable") || d?.enumerable == true))
        case "Object.getOwnPropertyDescriptor":
            let obj = try requireObject(a)
            guard let id = objectID(obj) else { throw InterpreterFault.invalidProgram }
            return try describe(id, propertyKey(b))
        case "Object.defineProperty":
            guard let id = objectID(a), args.count > 2 else { throw Problem.js("TypeError") }
            let key = try propertyKey(b)
            try defineOwn(id, key, descriptor(from: args[2]))
            return a
        default: throw Problem.unsupported("intrinsic " + name)
        }
    }

    private func nativeTestHost(_ name: String, _ receiver: Value, _ args: [Value], construct: Bool) throws -> Value {
        let a = args.first ?? .undefined
        switch name {
        case "TestShell.transferArrayBuffer": return try bufferMethod("$262.detachArrayBuffer",receiver,args)
        case "TestShell.createGlobalObject": return try property(createShellRealm(), Units("global".utf16))
        case "$262.createRealm": return try createShellRealm()
        case "$262.globalObjectFor":
            guard let id = objectID(a) else { return .undefined }
            return .object(realmRecords[heap[id].realmID].global)
        case "TestShell.releaseWeakRefs":
            clearKeptObjects()
            return .undefined
        case "TestShell.finalizationRegistryLiveCount", "TestShell.finalizationRegistryDeadCount":
            guard let id = objectID(a), let registry = heap[id].finalizationRegistry else {
                throw typeError("first argument is not a finalizationRegistry")
            }
            return .number(Double(name == "TestShell.finalizationRegistryLiveCount" ? registry.liveCount : registry.deadCount))
        case "TestShell.gc", "TestShell.edenGC", "TestShell.fullGC":
            heap.collectionRequested = true
            scopes.collect(trim:name != "TestShell.edenGC")
            return .number(name == "TestShell.edenGC" ? 0 : Double(heap.liveCount * MemoryLayout<HeapObject>.stride + scopes.count * MemoryLayout<Scope>.stride + allocatedBufferBytes))
        case "TestShell.quit":
            if let shellQuit { shellQuit() }
            throw Problem.unsupported("process exit")
        case "TestShell.failNextNewCodeBlock":
            failNextCode = true
            return .undefined
        case "TestShell.version", "TestShell.OSRExit", "TestShell.noOSRExitFuzzing", "TestShell.noInline", "TestShell.neverInlineFunction", "TestShell.noDFG", "TestShell.noFTL", "TestShell.optimizeNextInvocation":
            return .undefined
        case "TestShell.numberOfDFGCompiles", "TestShell.reoptimizationRetryCount": return args.isEmpty ? .undefined : .number(0)
        case "TestShell.fiatInt52": return a
        case "TestShell.effectful42": return .number(42)
        // Every ordinary object already supports sparse indexed properties.
        case "TestShell.ensureArrayStorage": return .undefined
        case "TestShell.createHeapBigInt": return try .bigint(coerceBigInt(a))
        case "TestShell.checkScriptSyntax","TestShell.checkModuleSyntax":
            let source = try textValue(a)
            let start = AgentClock.now
            var parser = try Parser(source, module:name == "TestShell.checkModuleSyntax", nestingLimit:parserNestingLimit, hasParserStackSpace:hasParserStackSpace,explicitResources:shellFeatures.resources, deferredImports:shellFeatures.deferredImports)
            do { _ = try parser.parse() }
            catch Problem.js("SyntaxError", nil) {
                let error = parser.syntaxDiagnostic
                throw GuestThrow(value:.string(Units("SyntaxError: \(error.message):\(error.line)".utf16)))
            }
            return .number(Double(AgentClock.now - start) / 1_000_000)
        case "TestShell.preciseTime": return .number(DateHost.secondsSinceEpoch)
        case "TestShell.createNonRopeNonAtomString":
            let text = try textValue(a)
            guard text.count > 1 else {
                throw GuestThrow(value:newError("TypeError",message:Units("empty / one-length string can be always atom string".utf16)))
            }
            return .string(text)
        case "TestShell.isFinalTier": return .bool(false)
        case "TestShell.getRandomSeed": return .number(Double(realmRecords[activeRealm].random.seed))
        case "TestShell.createNoopNativeFunctionWithCapture":
            return nativeClosure(length:0, capturedValues:[a]) { _,_,_ in a }
        case "TestShell.setRandomSeed":
            let seed = try uint32(numberValue(a))
            realmRecords[activeRealm].random = RealmRandom(seed:seed)
            return .undefined
        case "TestShell.drainMicrotasks": try drainShellJobs(); return .undefined
        case "TestShell.setUnhandledRejectionCallback":
            guard isCallable(a) else { throw Problem.js("TypeError") }
            realmRecords[activeRealm].rejectionCallback = a
            return .undefined
        case "TestShell.atob": return try shellBase64("atob",args)
        case "TestShell.btoa": return try shellBase64("btoa",args)
        case "print":
            guard let shellOutput, !construct else { throw Problem.js("TypeError") }
            if shellPrintCompletesAsyncTest(args.first) { return .undefined }
            let parts = try args.map { String(decoding: try textValue($0), as: UTF16.self) }
            shellOutput(parts.joined(separator: " "))
            return .undefined
        default: throw Problem.unsupported("intrinsic " + name)
        }
    }

    private func nativeScalar(_ name: String, _ receiver: Value, _ args: [Value], construct: Bool) throws -> Value {
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        switch name {
        case "Error.captureStackTrace": return try captureStackTrace(on:a, skipping:b)
        case "Error.isError":
            return .bool(objectID(a).map { heap[$0].errorClass != nil } ?? false)
        case "Function.prototype.get arguments", "Function.prototype.set arguments", "Function.prototype.get caller", "Function.prototype.set caller":
            return try legacyFunctionProperty(name, receiver: receiver)
        case "%ThrowTypeError%": throw typeError("'arguments', 'callee', and 'caller' cannot be accessed in this context.")
        case "Function.prototype.bind":
            guard isCallable(receiver) else { throw Problem.js("TypeError") }
            let prefix = Array(args.dropFirst())
            var length: Double = 0
            let lengthKey = Units("length".utf16)
            if let id = objectID(receiver), try ownDescriptor(id, .string(lengthKey)) != nil,
               case .number(let n) = try property(receiver, lengthKey), n > 0 {
                length = max(0, n.rounded(.towardZero) - Double(prefix.count))
            }
            let targetName = try property(receiver, Units("name".utf16))
            let suffix: Units = if case .string(let n) = targetName { n } else { [] }
            // The pinned JSC observes length and name before a callable proxy's prototype trap.
            let record = BoundFunction(target:receiver,receiver:a,arguments:prefix)
            return try makeBoundFunction(record,prototype:objectPrototype(receiver),length:length,name:Units("bound ".utf16) + suffix)
        case "BigInt.abs","BigInt.cbrt","BigInt.max","BigInt.min","BigInt.pow","BigInt.sign","BigInt.sqrt":
            return try bigIntMath(name,args)
        case "BigInt.asIntN", "BigInt.asUintN":
            let width = try binaryIndex(a, parameter:"number of bits")
            return try .bigint(coerceBigInt(b).truncated(to: width, signed: name == "BigInt.asIntN"))
        case "BigInt":
            if construct { throw Problem.js("TypeError") }
            let arg = try primitive(a)
            if case .number(let n) = arg {
                do { return try .bigint(.from(n)) }
                catch Problem.js("RangeError", nil) { throw rangeError("Not an integer") }
            }
            return try .bigint(coerceBigInt(arg))
        case "BigInt.prototype.valueOf", "BigInt.prototype.toLocaleString", "BigInt.prototype.toString":
            let value: Value
            if case .object(let id) = receiver { value = heap[id].boxed ?? .undefined } else { value = receiver }
            guard case .bigint(let n) = value else { throw Problem.js("TypeError") }
            if name.hasSuffix("valueOf") { return value }
            if name.hasSuffix(".toLocaleString") { return try localizedNumber(.bigint(n), args: args) }
            let radix = try a.same(.undefined) ? 10 : integer(a)
            guard (2...36).contains(radix) else { throw Problem.js("RangeError") }
            return .string(Units(n.string(radix: UInt32(radix)).utf16))
        case "String", "Number", "Boolean":
            let value: Value
            if name == "String", !construct, case .symbol(let s) = a { value = .string(s.descriptiveString) }
            else if name == "String" { value = .string(args.isEmpty ? [] : try textValue(a)) }
            else if name == "Number" {
                let arg = try primitive(a)
                if case .bigint(let n) = arg { value = .number(Double(n.string()) ?? (n.negative ? -.infinity : .infinity)) }
                else { value = .number(args.isEmpty ? 0 : try arg.numeric()) }
            }
            else { value = .bool(a.booleanValue(in:self)) }
            if construct { return box(value) }
            return value
        case "Number.prototype.valueOf", "Boolean.prototype.valueOf", "String.prototype.valueOf",
             "String.prototype.toString", "Boolean.prototype.toString":
            let value: Value
            if case .object(let id) = receiver { value = heap[id].boxed ?? .undefined } else { value = receiver }
            switch (name.split(separator: ".").first, value) {
            case ("Number", .number), ("String", .string), ("Boolean", .bool): break
            case ("String", _), ("Boolean", _): throw typeError("Type error")
            default: throw Problem.js("TypeError")
            }
            return name.hasSuffix(".toString") ? try .string(value.text()) : value
        case "Function.prototype.toString":
            guard isCallable(receiver) else { throw Problem.js("TypeError") }
            if case .object(let id) = receiver, let fn = heap[id].closure { return .string(Units(fn.function.source)) }
            var target = receiver
            while case .object(let id) = target, let bound = heap[id].bound { target = bound.target }
            if case .object(let id) = target, let name = heap[id].remoteFunctionName {
                return .string(Units("function ".utf16) + name + Units("() {\n    [native code]\n}".utf16))
            }
            let name: String
            switch target {
            case .constructor(let builtin,_):
                if let bracket = builtin.firstIndex(of: "[") {
                    let accessor = builtin[..<bracket].hasSuffix("get ") ? "get " : ""
                    name = accessor + builtin[bracket...]
                } else {
                    let method = builtin.split(separator: ".").last.map(String.init) ?? builtin
                    name = builtin.hasPrefix("Function.prototype.get ") || builtin.hasPrefix("Function.prototype.set ") ? String(method.dropFirst(4)) : method
                }
            case .object(let id): name = heap[id].masqueradesAsUndefined ? "IsHTMLDDA" : heap[id].closure?.function.name ?? ""
            default: name = ""
            }
            return .string(Units(("function " + name + "() {\n    [native code]\n}").utf16))
        case "Error.prototype.toString":
            guard objectID(receiver) != nil else { throw Problem.js("TypeError") }
            let n = try property(receiver, Units("name".utf16))
            let label = try n.same(.undefined) ? Units("Error".utf16) : textValue(n)
            let m = try property(receiver, Units("message".utf16))
            let message = try m.same(.undefined) ? [] : textValue(m)
            return errorText(label,message)
        case "Number.isNaN", "Number.isFinite", "Number.isInteger", "Number.isSafeInteger":
            guard case .number(let n) = a else { return .bool(false) }
            if name == "Number.isNaN" { return .bool(n.isNaN) }
            if name == "Number.isFinite" { return .bool(n.isFinite) }
            return .bool(n.isFinite && n == n.rounded(.towardZero) && (name == "Number.isInteger" || abs(n) <= 9007199254740991))
        case "parseInt": return try .number(parseIntegerPrefix(textValue(a), radix: numberValue(b)))
        case "parseFloat": return try .number(parseFloatPrefix(textValue(a)))
        case "isFinite": return try .bool(numberValue(a).isFinite)
        case "isNaN": return try .bool(numberValue(a).isNaN)
        case "String.fromCharCode": return try .string(Units(args.map { UInt16(truncatingIfNeeded: uint32(try numberValue($0))) }))
        case "String.fromCodePoint":
            var result: Units = []
            result.reserveCapacity(args.count)
            for v in args {
                let n: Double
                if case .number(let value) = v { n = value }
                else { n = try numberValue(v) }
                guard n >= 0, n <= 0x10ffff, n.rounded(.towardZero) == n else { throw rangeError("Arguments contain a value that is out of range of code points") }
                if n < 65536 { result.append(UInt16(n)) } else {
                    let cp = UInt32(n) - 65536
                    result.append(UInt16(0xd800 + (cp >> 10)))
                    result.append(UInt16(0xdc00 + (cp & 1023)))
                }
            }
            return .string(result)
        default:
            throw Problem.unsupported("intrinsic \(name)")
        }
    }

    private func integer(_ value: Value) throws -> Int {
        let n = try numberValue(value)
        if n.isNaN { return 0 }
        if n >= Double(Int.max / 2) { return Int.max / 2 }
        if n <= Double(Int.min / 2) { return Int.min / 2 }
        return Int(n)
    }

    private func relativeIndex(_ value: Value, count: Int) throws -> Int {
        let n = try integer(value)
        return n < 0 ? count + n : n
    }

    func stringCodeUnit(_ text: Units, at position: Double) -> Value {
        guard let index = Units.codeUnitIndex(position,count:text.count) else { return .number(.nan) }
        return .number(Double(text[index]))
    }

    private func stringMethod(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        guard !receiver.same(.null) && !receiver.same(.undefined) else {
            switch name {
            case "String.prototype.repeat","String.prototype.padStart","String.prototype.padEnd":
                throw typeError(name + " requires that |this| not be null or undefined")
            default: throw typeError("Type error")
            }
        }
        let text = try textValue(receiver), count = text.count
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        switch name {
        case "String.prototype.charCodeAt":
            return try stringCodeUnit(text, at:numberValue(a))
        case "String.prototype.charAt", "String.prototype.at":
            let i = try name.hasSuffix(".at") ? relativeIndex(a, count: count) : integer(a)
            if i < 0 || i >= count { return name.hasSuffix(".at") ? .undefined : .string([]) }
            return .string([text[i]])
        case "String.prototype.trim", "String.prototype.trimStart", "String.prototype.trimEnd":
            let start = name.hasSuffix("End") ? 0 : text.firstIndex(where: { !isJSSpace($0) }) ?? count
            let end = name.hasSuffix("Start") ? count : (text.lastIndex(where: { !isJSSpace($0) }).map { $0+1 } ?? 0)
            return .string(Units(text[start..<max(start,end)]))
        case "String.prototype.substring", "String.prototype.slice":
            if name.hasSuffix("substring") {
                let i = try min(count,max(0,integer(a))), j = try b.same(.undefined) ? count : min(count,max(0,integer(b)))
                return .string(Units(text[min(i,j)..<max(i,j)]))
            }
            let start = try numberValue(a)
            let end = try b.same(.undefined) ? nil : numberValue(b)
            return .string(text.slice(from: start, to: end))
        case "String.prototype.concat":
            var s = text
            for v in args {
                let add = try textValue(v)
                guard s.count <= Int(Int32.max) - add.count else { throw rangeError("Out of memory") }
                s += add
            }
            return .string(s)
        case "String.prototype.repeat":
            let raw = try numberValue(a).rounded(.towardZero)
            let d = raw.isNaN ? 0 : raw
            guard d >= 0 && d.isFinite else { throw rangeError("String.prototype.repeat argument must be greater than or equal to 0 and not be Infinity") }
            if text.isEmpty { return .string([]) }
            if d > Double(Int(Int32.max) / count) {
                throw GuestThrow(value:newError("RangeError",message:Units("Out of memory".utf16)))
            }
            return .string(repeatedUnits(text, length:Int(d)*count))
        default:
            if let method = extraStringBuiltins[name] { return try extraString(method, text, args) }
            if ["String.prototype.startsWith","String.prototype.endsWith","String.prototype.includes"].contains(name), try isRegExp(a) {
                throw typeError("Argument to " + name + " cannot be a RegExp")
            }
            let needle = try textValue(a)
            let i = try min(count, max(0, integer(b)))
            if name.hasSuffix("startsWith") { return .bool(text[i...].starts(with: needle)) }
            if name.hasSuffix("endsWith") { return .bool(text[..<(b.same(.undefined) ? count : i)].suffix(needle.count).elementsEqual(needle)) }
            for at in i...count where text[at...].starts(with: needle) {
                return name.hasSuffix("includes") ? .bool(true) : .number(Double(at))
            }
            return name.hasSuffix("includes") ? .bool(false) : .number(-1)
        }
    }

    private func mathMethod(_ name: String, _ args: [Value]) throws -> Value {
        if name == "Math.sumPrecise" { return try preciseSum(args.first ?? .undefined) }
        if name == "Math.random" { return .number(realmRecords[activeRealm].random.next()) }
        if name == "Math.hypot" {
            let values = try args.map { abs(try numberValue($0)) }
            if values.contains(.infinity) { return .number(.infinity) }
            if values.contains(where: \.isNaN) { return .number(.nan) }
            guard let scale = values.max(), scale > 0 else { return .number(0) }
            return .number(scale * values.reduce(0) { sum, value in let ratio = value / scale; return sum + ratio * ratio }.squareRoot())
        }
        if name == "Math.max" || name == "Math.min" {
            let largest = name == "Math.max"
            var n: Double = largest ? -.infinity : .infinity
            for value in args {
                let x = try numberValue(value)
                n = Self.extremum(n,x,largest:largest)
            }
            return .number(n)
        }
        let a = try numberValue(args.first ?? .undefined)
        switch name {
        case "Math.f16round": return .number(Double(Float16(a)))
        case "Math.pow": return try .number(numberPower(a, numberValue(args.count > 1 ? args[1] : .undefined)))
        case "Math.abs": return .number(abs(a))
        case "Math.trunc": return .number(a.rounded(.towardZero))
        case "Math.floor": return .number(a.rounded(.down))
        case "Math.ceil": return .number(a.rounded(.up))
        case "Math.round":
            if a == 0 || !a.isFinite { return .number(a) }
            if a >= -0.5 && a < 0 { return .number(-0.0) }
            let floor = a.rounded(.down)
            return .number(a - floor >= 0.5 ? floor + 1 : floor)
        case "Math.sqrt": return .number(a.squareRoot())
        case "Math.sign": return .number(a.isNaN || a == 0 ? a : (a > 0 ? 1 : -1))
        case "Math.fround": return .number(Double(Float(a)))
        case "Math.clz32": return .number(Double(uint32(a).leadingZeroBitCount))
        case "Math.imul":
            let b = try numberValue(args.count > 1 ? args[1] : .undefined)
            return .number(Double(Int32(bitPattern: uint32(a) &* uint32(b))))
        default:
            let b = try name == "Math.atan2" ? numberValue(args.count > 1 ? args[1] : .undefined) : .nan
            return try .number(elementaryMath(name, a, b))
        }
    }
}

// The length of an ECMAScript built-in is the number of parameters before the first optional one.
func intrinsicArity(_ name: String) -> Int {
    if name == "TestShell.getRandomSeed" { return 0 }
    if name.hasPrefix("WebAssembly.") {
        if name.hasSuffix(".customSections") || name.hasSuffix(".getArg") { return 2 }
        if name.contains(".get ") || [".type",".valueOf",".toFixedLengthBuffer",".toResizableBuffer"].contains(where:name.hasSuffix) { return 0 }
        return 1
    }
    if name.hasSuffix(".get [Symbol.species]") { return 0 }
    if name == "ShadowRealm" || name.hasPrefix("ShadowConsole.") { return 0 }
    if name == "ShadowRealm.prototype.evaluate" { return 1 }
    if name == "ShadowRealm.prototype.importValue" { return 2 }
    if name == "SuppressedError" { return 3 }
    if name == "DisposableStack" || name == "AsyncDisposableStack" || name.hasSuffix(".[Symbol.dispose]") || name.hasSuffix(".[Symbol.asyncDispose]") { return 0 }
    if name.hasPrefix("DisposableStack.") || name.hasPrefix("AsyncDisposableStack.") {
        if name.hasSuffix(".adopt") { return 2 }
        return name.hasSuffix(".defer") || name.hasSuffix(".use") ? 1 : 0
    }
    if name == "Error.prototype.toString" || name == "Error.captureStackTrace" { return 0 }
    if name == "AggregateError" || ["BigInt.max","BigInt.min","BigInt.pow"].contains(name) { return 2 }
    if let arity = temporalArities[name] ?? TemporalCivil.arities[name] { return arity }
    if name.hasPrefix("Temporal.") { return 0 }
    if let arity = dollarVMArity[name] { return arity }
    if name == "TestShell.read" || name == "TestShell.readFile" { return 2 }
    if name == "TestShell.setTimeout" || name == "TestShell.waiterListSize" { return 2 }
    if name == "TestShell.waitForReport" { return 0 }
    if ["$262.createRealm","TestShell.gc","TestShell.fullGC","TestShell.edenGC","TestShell.quit","TestShell.releaseWeakRefs","TestShell.finalizationRegistryLiveCount","TestShell.finalizationRegistryDeadCount"].contains(name) { return 0 }
    if ["Agent.getReport","Agent.leaving","Agent.monotonicNow"].contains(name) { return 0 }
    if name == "Intl.RelativeTimeFormat.prototype.format" || name == "Intl.RelativeTimeFormat.prototype.formatToParts" { return 2 }
    if name == "TestShell.isFinalTier" || name == "TestShell.drainMicrotasks" { return 0 }
    if name == "SegmentIterator.prototype.next" || name == "Segments.prototype.[Symbol.iterator]" { return 0 }
    if name == "TestShell.createGlobalObject" { return 0 }
    if name == "Intl.DisplayNames" { return 2 }
    if name == "AsyncIterator.prototype.[Symbol.asyncIterator]" { return 0 }
    if name.hasPrefix("Intl.Locale.prototype.") || IntlKind(rawValue: name) != nil || name.hasPrefix("Intl.") && name.hasSuffix(".resolvedOptions") { return 0 }
    if name.hasPrefix("Intl.") && (name.hasSuffix(".selectRange") || name.contains(".formatRange")) { return 2 }
    if name == "Math.random" || name == "Number.prototype.toLocaleString" { return 0 }
    if name == "Math.hypot" { return 2 }
    if ["Object.prototype.__defineGetter__", "Object.prototype.__defineSetter__", "FinalizationRegistry.prototype.register", "JSON.parse"].contains(name) { return 2 }
    if name == "%ThrowTypeError%" || name == "Function.prototype.toString" || name.hasPrefix("Function.prototype.get ") || name == "TestShell.OSRExit" { return 0 }
    if name == "JSON.stringify" { return 3 }
    if let method = extraStringBuiltins[name] {
        if method == "substr" { return 2 }
        return ["anchor","fontcolor","fontsize","link","codePointAt","padStart","padEnd","lastIndexOf","localeCompare"].contains(method) ? 1 : 0
    }
    if name == "Proxy" || name == "Proxy.revocable" { return 2 }
    if ["Iterator", "Iterator.concat", "Iterator.prototype.toArray", "Iterator.prototype.get constructor", "Iterator.prototype.get [Symbol.toStringTag]", "IteratorHelper.prototype.next", "IteratorHelper.prototype.return", "WrapForValidIterator.prototype.next", "WrapForValidIterator.prototype.return", "WeakRef.prototype.deref"].contains(name) { return 0 }
    if name == "Date" || name.hasPrefix("Date.") { return dateArity(name) }
    if CollectionKind(rawValue: name) != nil { return 0 }
    if name == "Map.groupBy" || name == "Object.groupBy" { return 2 }
    if name == "MapIterator.prototype.next" || name == "SetIterator.prototype.next" { return 0 }
    if let owner = name.split(separator: ".").first, CollectionKind(rawValue: String(owner)) != nil {
        switch name.split(separator: ".").last {
        case "set", "getOrInsert", "getOrInsertComputed": return 2
        case "keys", "entries", "values", "get size", "clear": return 0
        default: return 1
        }
    }
    if name.contains(".prototype.get ") || name.hasPrefix("RegExp.get ") { return 0 }
    if ElementKind.allCases.contains(where: { $0.constructor == name }) { return 3 }
    if name.hasPrefix("DataView.prototype.set") { return 2 }
    switch name {
    case "RegExp", "RegExp.prototype.compile", "RegExp.prototype.[Symbol.replace]", "RegExp.prototype.[Symbol.split]", "String.prototype.replace", "String.prototype.replaceAll", "String.prototype.split", "TypedArray.prototype.copyWithin", "TypedArray.prototype.slice", "TypedArray.prototype.subarray", "TypedArray.prototype.with", "ArrayBuffer.prototype.slice", "SharedArrayBuffer.prototype.slice": return 2
    case "Array.prototype.splice","Array.prototype.toSpliced","Array.prototype.with","Array.prototype.copyWithin": return 2
    case "Array.prototype.flat","Array.prototype.shift","Array.prototype.toLocaleString","Array.prototype.toReversed","Object.prototype.toLocaleString": return 0
    case "Uint8Array.prototype.toBase64","Uint8Array.prototype.toHex": return 0
    case "TypedArray", "TypedArray.of", "TypedArray.prototype.values", "TypedArray.prototype.keys", "TypedArray.prototype.entries", "TypedArray.prototype.reverse", "TypedArray.prototype.toReversed", "TypedArray.prototype.toLocaleString", "RegExpStringIterator.prototype.next", "RegExp.prototype.toString", "ArrayBuffer.prototype.transfer", "ArrayBuffer.prototype.transferToFixedLength": return 0
    case "TestShell.makeMasquerader","BigInt.prototype.toLocaleString","Atomics.pause": return 0
    case "TestShell.fiatInt52", "TestShell.ensureArrayStorage", "TestShell.effectful42", "TestShell.preciseTime": return 0
    case "Atomics.load": return 2
    case "Atomics.notify","Atomics.add","Atomics.sub","Atomics.and","Atomics.or","Atomics.xor","Atomics.exchange","Atomics.store": return 3
    case "Atomics.compareExchange","Atomics.wait","Atomics.waitAsync": return 4
    case "Math.atan2", "Object.assign", "Object.defineProperties", "Object.setPrototypeOf", "Function.prototype.apply", "Object.is", "Object.hasOwn", "Object.create", "Object.getOwnPropertyDescriptor",
         "Array.prototype.slice", "String.prototype.slice", "String.prototype.substring", "Math.imul",
         "Math.max", "Math.min", "Math.pow", "parseInt", "BigInt.asIntN", "BigInt.asUintN": return 2
    case "Reflect.apply", "Reflect.defineProperty", "Reflect.set", "Object.defineProperty": return 3
    case "Promise.withResolvers": return 0
    case "AggregateError", "Promise.prototype.then", "Reflect.construct", "Reflect.deleteProperty", "Reflect.get", "Reflect.getOwnPropertyDescriptor", "Reflect.has", "Reflect.setPrototypeOf": return 2
    case "Iterator.prototype.[Symbol.iterator]", "ArrayIterator.prototype.next", "StringIterator.prototype.next",
         "String.prototype.[Symbol.iterator]", "Array.prototype.keys", "Array.prototype.values", "Array.prototype.entries",
         "Symbol", "get description", "Symbol.prototype.valueOf", "Symbol.prototype.toString", "Array.of", "Array.prototype.pop", "Array.prototype.reverse", "Array.prototype.toString",
         "Object.prototype.toString", "Object.prototype.valueOf", "String.prototype.valueOf", "String.prototype.toString",
         "String.prototype.trim", "String.prototype.trimStart", "String.prototype.trimEnd", "Boolean.prototype.valueOf",
         "Boolean.prototype.toString", "Number.prototype.valueOf", "BigInt.prototype.valueOf", "BigInt.prototype.toString": return 0
    default: return 1
    }
}


extension JavaScriptRealm {
    static func extremum(_ n: Double, _ x: Double, largest: Bool) -> Double {
        if n.isNaN || x.isNaN { return .nan }
        if x == n && x == 0 { return x.sign == (largest ? .plus : .minus) ? x : n }
        return (largest ? x > n : x < n) ? x : n
    }
}

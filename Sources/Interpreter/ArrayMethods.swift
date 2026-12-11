extension JavaScriptRealm {
    private static let arrayConstructorKey = Units("constructor".utf16)

    // Prove that ArraySpeciesCreate would invoke this realm's Array. Do not
    // run a getter speculatively. Even a constructor getter that returns the
    // default constructor can change the elements before the first callback.
    func usesIntrinsicArraySpecies(_ id: Int) -> Bool {
        guard case .constructor("Array",let owner) = directDataProperty(id,Self.arrayConstructorKey),
              owner == activeRealm, let ctor = realmRecords[owner].intrinsics["Array"],
              let getter = heap.read(ctor,{ $0.accessors[.symbol(.wellKnown("species"))]?.getter }) else { return false }
        return getter.same(builtin("Array.get [Symbol.species]"))
    }

    func arrayCallback(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        guard !receiver.same(.null), !receiver.same(.undefined) else { throw Problem.js("TypeError") }
        // Retain values the enclosing native operation could already hold.
        // Between elements, the new JS values kept by this loop are precisely
        // the receiver, callback, accumulator, current item and result array.
        let watermark = callbackWatermark
        let base: Value, length: Int
        let ordinaryArray: Int?
        if case .object(let id) = receiver, let count = heap.read(id,{
            $0.proxy == nil && $0.specializedStorage == nil ? $0.arrayLength : nil
        }) {
            ordinaryArray = id
            base = receiver
            length = Int(count)
        } else {
            ordinaryArray = nil
            base = try native("Object", .undefined, [receiver], construct: false)
            length = try toLength(property(base, Units("length".utf16)))
        }
        let fn = args.first ?? .undefined
        guard isCallable(fn) else { throw Problem.js("TypeError") }
        let thisArg = args.count > 1 ? args[1] : .undefined
        let reducing = name.hasSuffix(".reduce") || name.hasSuffix(".reduceRight")
        var accumulator: Value? = reducing && args.count > 1 ? args[1] : nil
        let mapping = name == "Array.prototype.map"
        var result = Value.undefined
        var outputIndex = 0
        var freshMap: Int?
        if mapping, let id = ordinaryArray, usesIntrinsicArraySpecies(id) {
            result = makeArrayWithHoles(length:UInt32(length))
            if case .object(let output) = result { freshMap = output }
        } else if mapping || name.hasSuffix(".filter") {
            result = try arraySpecies(base,count:mapping ? length : 0)
        }
        for step in 0..<length {
            guard step < 1_048_576 else { throw Problem.limit("array iteration length") }
            let i = name.hasSuffix(".reduceRight") ? length - 1 - step : step
            let key = indexedKey(i)
            let item: Value
            // Recheck presence after every callback, including on arrays
            // that had a packed representation at the start of the call.
            if let id = ordinaryArray, let packed = heap.existingArrayElement(id,at:i) {
                item = packed
            } else {
                if !name.hasSuffix(".find"), !name.hasSuffix(".findIndex"), try !hasProperty(base, key) { continue }
                item = try property(base, key)
            }
            if reducing {
                if let acc = accumulator {
                    accumulator = try invokeCallback(fn, receiver: .undefined, arguments: [acc, item, .number(Double(i)), base], watermark:watermark)
                } else { accumulator = item }
                continue
            }
            let v = try invokeCallback(fn, receiver: thisArg, arguments: [item, .number(Double(i)), base], watermark:watermark, holding:result)
            if let output = freshMap {
                if !heap.setPackedArrayElement(output,at:i,to:v,allowGaps:true) {
                    try createDataProperty(output,key,v)
                }
                continue
            }
            if name.hasSuffix(".some") && v.booleanValue(in:self) { return .bool(true) }
            if name.hasSuffix(".every") && !v.booleanValue(in:self) { return .bool(false) }
            if name.hasSuffix(".find") && v.booleanValue(in:self) { return item }
            if name.hasSuffix(".findIndex") && v.booleanValue(in:self) { return .number(Double(i)) }
            if case .object(let id) = result {
                if mapping { try createDataProperty(id, key, v) }
                else if v.booleanValue(in:self) {
                    try createDataProperty(id, Units(String(outputIndex).utf16), item)
                    outputIndex += 1
                }
            }
        }
        if reducing {
            guard let accumulator else { throw Problem.js("TypeError") }
            return accumulator
        }
        if name.hasSuffix(".some") { return .bool(false) }
        if name.hasSuffix(".every") { return .bool(true) }
        if name.hasSuffix(".findIndex") { return .number(-1) }
        return result
    }

    func createDataProperty(_ id: Int, _ key: Units, _ value: Value) throws {
        try createDataProperty(id, .string(key), value)
    }

    func createDataProperty(_ id: Int, _ key: PropertyKey, _ value: Value) throws {
        try defineOwn(id, key, PropertyDescriptor(enumerable: true, configurable: true, writable: true, value: value))
    }
}

extension JavaScriptRealm {
    func indexedArrayMethod(_ method: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let obj = try requireObject(receiver)
        guard let id = objectID(obj) else { throw InterpreterFault.invalidProgram }
        let n = try toLength(property(obj, Units("length".utf16))), a = args.first ?? .undefined
        let b = args.dropFirst().first ?? .undefined
        func key(_ i: Int) -> Units { Units(String(i).utf16) }
        func remove(_ i: Int) throws {
            guard try reflect("Reflect.deleteProperty", [obj, .string(key(i))]).booleanValue(in:self) else { throw typeError("Unable to delete property.") }
        }
        func set(_ i: Int, _ v: Value) throws { try setProperty(id, key(i), v, throwing: true) }
        func size(_ n: Int) throws { try setProperty(id, Units("length".utf16), .number(Double(n)), throwing: true) }
        switch method {
        case "push":
            guard n + args.count <= 9_007_199_254_740_991 else { throw typeError("push cannot produce an array of length larger than (2 ** 53) - 1") }
            if let end = heap.pushPacked(id,count:n,values:args) { return .number(Double(end)) }
            for (i, v) in args.enumerated() { try set(n+i,v) }
            try size(n+args.count)
            return .number(Double(n+args.count))
        case "pop":
            if n == 0 { try size(0); return .undefined }
            if let value = heap.removePacked(id,count:n,first:false) { return value }
            let v = try property(obj, key(n-1))
            try remove(n-1); try size(n-1); return v
        case "at":
            let pos = try numberValue(a).rounded(.towardZero)
            let i = pos.isNaN ? 0 : pos >= 0 ? pos : Double(n)+pos
            guard i >= 0 && i < Double(n) else { return .undefined }
            return try property(obj, key(Int(i)))
        case "reverse":
            for lower in 0..<n/2 {
                guard lower < 1_048_576 else { throw Problem.limit("array reverse length") }
                let upper = n-lower-1
                let hasLower = try hasProperty(obj, key(lower))
                let lo = try hasLower ? property(obj, key(lower)) : .undefined
                let hasUpper = try hasProperty(obj, key(upper))
                let hi = try hasUpper ? property(obj, key(upper)) : .undefined
                if hasLower && hasUpper { try set(lower,hi); try set(upper,lo) }
                else if hasUpper { try set(lower,hi); try remove(upper) }
                else if hasLower { try remove(lower); try set(upper,lo) }
            }
            return obj
        case "slice":
            let start = try relativePosition(a,length:n)
            let end = try b.same(.undefined) ? n : relativePosition(b,length:n), count = max(0,end-start)
            let result = try arraySpecies(obj, count: count)
            guard let dest = objectID(result) else { throw InterpreterFault.invalidProgram }
            // Species construction and argument conversion can mutate either
            // array. Inspect their current elements after both have finished.
            if count > 0, count <= 1_048_576, case .object(let source) = obj, source != dest,
               let elements = heap.existingNumericPrefix(source, writing: false),
               start + count <= elements.count, heap.canWritePackedPrefix(dest, count: 0) {
                let slice = elements.slice(start..<(start + count))
                heap.commitPackedPrefix(dest) { $0 = slice }
            } else {
                for i in 0..<count {
                    guard i < 1_048_576 else { throw Problem.limit("array slice length") }
                    if try hasProperty(obj, key(start+i)) { try createDataProperty(dest, key(i), property(obj, key(start+i))) }
                }
            }
            try setProperty(dest, Units("length".utf16), .number(Double(count)), throwing: true)
            return result
        default:
            let includes = method == "includes"
            guard n > 0 else { return includes ? .bool(false) : .number(-1) }
            let start = try relativePosition(b, length: n)
            // Converting fromIndex can run JavaScript. Check the live array
            // after conversion and search only the original length. The
            // generic path handles oversized searches and partial prefixes.
            if n - start <= 1_048_576, let elements = heap.existingNumericPrefix(id,writing:false),
               elements.count >= n {
                let index = elements.search(a,in:start..<n,includes:includes)
                return includes ? .bool(index != nil) : .number(Double(index ?? -1))
            }
            for i in start..<n {
                guard i-start < 1_048_576 else { throw Problem.limit("array search length") }
                if !includes, try !hasProperty(obj, key(i)) { continue }
                let value = try property(obj,key(i))
                if value.same(a) || includes && sameValue(value,a) { return includes ? .bool(true) : .number(Double(i)) }
            }
            return includes ? .bool(false) : .number(-1)
        }
    }
}

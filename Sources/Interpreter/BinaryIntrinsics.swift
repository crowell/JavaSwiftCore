let binaryConstructors = Set(["ArrayBuffer", "SharedArrayBuffer", "DataView", "TypedArray"] + ElementKind.allCases.map(\.constructor))

extension JavaScriptRealm {
    @discardableResult func installPrototype(_ name: String, parent: Int?, global expose: Bool = true) -> Int {
        let id = heap.count
        appendObject(HeapObject(prototype: parent))
        prototypes[name] = id
        heap[id].hidden("constructor", builtin(name))
        if expose { heap[global].hidden(name, builtin(name)) }
        return id
    }

    func installGetter(_ id: Int, key: PropertyKey, native: String) {
        heap[id].set(key, .undefined)
        heap[id].nonEnumerable.insert(key)
        heap[id].accessors[key] = Accessor(getter: builtin(native))
    }

    func installSpecies(_ id: Int, for constructor: String) {
        installGetter(id, key: .symbol(.wellKnown("species")), native: constructor + ".get [Symbol.species]")
    }

    func installBinary() {
        for name in ["ArrayBuffer", "SharedArrayBuffer", "DataView", "TypedArray"] {
            let id = installPrototype(name, parent: prototypes["Object"], global: name != "TypedArray")
            let getters: [String], methods: [String]
            switch name {
            case "ArrayBuffer": getters = ["byteLength","maxByteLength","resizable","detached"]; methods = ["resize","slice","transfer","transferToFixedLength"]
            case "SharedArrayBuffer": getters = ["byteLength","maxByteLength","growable"]; methods = ["grow","slice"]
            case "DataView":
                getters = ["buffer","byteOffset","byteLength"]
                methods = ElementKind.allCases.filter { $0 != .clamped }.flatMap { ["get"+$0.rawValue, "set"+$0.rawValue] }
            default:
                getters = ["buffer","length","byteLength","byteOffset"]
                methods = ["at","copyWithin","entries","every","fill","filter","find","findIndex","findLast","findLastIndex","forEach","includes","indexOf","join","keys","lastIndexOf","map","reduce","reduceRight","reverse","set","slice","some","sort","subarray","toLocaleString","toReversed","toSorted","values","with"]
            }
            for key in getters { installGetter(id, key: .string(Units(key.utf16)), native: name+".prototype.get "+key) }
            for key in methods { heap[id].hidden(key, builtin(name+".prototype."+key)) }
            if name != "TypedArray" { setTag(id, name) }
            guard let ctor = objectID(builtin(name)) else { continue }
            if name != "DataView" { installSpecies(ctor, for:name) }
            if name == "ArrayBuffer" { heap[ctor].hidden("isView", builtin("ArrayBuffer.isView")) }
            if name == "TypedArray" {
                for k in ["from","of"] { heap[ctor].hidden(k, builtin("TypedArray."+k)) }
                heap[id].hidden("toString", builtin("Array.prototype.toString"))
                let key = PropertyKey.symbol(.wellKnown("iterator"))
                heap[id].set(key, builtin("TypedArray.prototype.values")); heap[id].nonEnumerable.insert(key)
                installGetter(id, key: .symbol(.wellKnown("toStringTag")), native: "TypedArray.prototype.get [Symbol.toStringTag]")
            }
        }
        for kind in ElementKind.allCases {
            let name = kind.constructor, proto = installPrototype(name, parent: prototypes["TypedArray"])
            guard let ctor = objectID(builtin(name)) else { continue }
            heap[ctor].prototype = objectID(builtin("TypedArray"))
            if kind == .uint8 {
                for method in ["fromBase64","fromHex"] { heap[ctor].hidden(method,builtin("Uint8Array."+method)) }
                for method in ["toBase64","toHex","setFromBase64","setFromHex"] { heap[proto].hidden(method,builtin("Uint8Array.prototype."+method)) }
            }
            for id in [proto,ctor] {
                heap[id].hidden("BYTES_PER_ELEMENT", .number(Double(kind.width)))
                heap[id].readOnly.insert(Units("BYTES_PER_ELEMENT".utf16)); heap[id].permanent.insert(Units("BYTES_PER_ELEMENT".utf16))
            }
        }
        if let array = objectID(builtin("Array")) { heap[array].hidden("from", builtin("Array.from")) }
        if let array = prototypes["Array"] { heap[array].hidden("concat", builtin("Array.prototype.concat")) }
    }

    func makeBinary(_ name: String, _ args: [Value], construct: Bool, newTarget: Value? = nil) throws -> Value {
        guard construct else { throw typeError("calling " + name + " constructor without new is invalid") }
        guard name != "TypedArray" else { throw Problem.js("TypeError") }
        if name == "DataView" && args.isEmpty { throw typeError("DataView constructor requires at least one argument.") }
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined, c = args.count > 2 ? args[2] : .undefined
        func prototype() throws -> Int? {
            if let newTarget { return try constructorPrototype(newTarget,default:name) }
            return prototypes[name]
        }
        func inherit(_ value: Value, _ proto: Int?) -> Value {
            if let id = objectID(value) { heap[id].prototype = proto }
            return value
        }
        if name == "ArrayBuffer" || name == "SharedArrayBuffer" {
            let n = try binaryIndex(a)
            let max = try objectID(b) != nil ? property(b, Units("maxByteLength".utf16)) : .undefined
            let maximum = try max.same(.undefined) ? nil : binaryIndex(max)
            if let maximum, n > maximum { throw Problem.js("RangeError") }
            let proto = try prototype()
            return try inherit(.object(newBuffer(n,maxLength:maximum,shared:name == "SharedArrayBuffer")),proto)
        }
        let kind = ElementKind.allCases.first { $0.constructor == name }
        if let kind, objectID(a) == nil {
            let count = try binaryIndex(a)
            let proto = try prototype()
            return try inherit(newTyped(kind, count: count), proto)
        }
        let typedProto = try kind == nil ? nil : prototype()
        let width = kind?.width ?? 1
        if let id = objectID(a), let store = heap[id].byteStore {
            let offset = try binaryIndex(b, parameter:"byteOffset")
            if kind != nil && offset % width != 0 { throw GuestThrow(value:newError("RangeError",message:Units("byteOffset modulo TypedArray.BYTES_PER_ELEMENT must be 0".utf16))) }
            if kind == nil {
                if store.detached { throw typeError("Buffer is already detached") }
                if offset > store.count { throw rangeError("byteOffset exceeds source ArrayBuffer byteLength") }
            }
            let bytes: Int?
            if !c.same(.undefined) {
                let n = try binaryIndex(c, parameter:kind == nil ? "byteLength" : "length")
                guard !store.detached else { throw typeError("Buffer is already detached") }
                guard offset <= store.count, n <= (store.count - offset) / width else { throw rangeError("Length out of range of buffer") }
                bytes = n * width
            } else {
                guard !store.detached else { throw typeError("Buffer is already detached") }
                if store.maximum != nil && offset > store.count { throw rangeError("byteOffset exceeds source ArrayBuffer byteLength") }
                guard offset <= store.count, store.maximum != nil || (store.count - offset) % width == 0 else { throw rangeError("Length out of range of buffer") }
                bytes = store.maximum == nil ? store.count - offset : nil
            }
            let proto = try kind == nil ? prototype() : typedProto
            guard !store.detached else { throw typeError("Buffer is already detached") }
            guard offset <= store.count, c.same(.undefined) || (bytes ?? 0) <= store.count-offset else { throw Problem.js("RangeError") }
            return try inherit(makeView(id,offset:offset,bytes:bytes,kind:kind),proto)
        }
        guard let kind else { throw typeError("Expected ArrayBuffer for the first argument.") }
        if let id = objectID(a), let source = heap[id].view, let srcKind = source.kind {
            guard source.byteCount != nil else { throw typeError("Buffer is already detached") }
            guard srcKind.isBig == kind.isBig else { throw typeError("Content types of source and new typed array are different") }
            let n = source.length, result = try newTyped(kind, count: n)
            if let dest = objectID(result).flatMap({heap[$0].view}) {
                if srcKind == kind {
                    try dest.store.copy(from:source.store, range:source.offset..<source.offset+n*width, to:0)
                } else { try convertElements(from:source, count:n, into:dest) }
            }
            return inherit(result,typedProto)
        }
        return try inherit(typedFrom(builtin(name), source: a, map: .undefined, thisArg: .undefined, constructing: true),typedProto)
    }

    func newTyped(_ kind: ElementKind, count: Int) throws -> Value {
        guard count >= 0, count <= maximumBufferReservation / kind.width else { throw Problem.js("RangeError") }
        let size = count * kind.width
        return try makeView(newBuffer(size), offset: 0, bytes: size, kind: kind)
    }

    func validView(_ value: Value) throws -> BinaryView {
        guard let id = objectID(value), let v = heap[id].view, v.kind != nil, v.byteCount != nil else { throw Problem.js("TypeError") }
        return v
    }

    func typedCreate(_ ctor: Value, args: [Value], minimum: Int, like kind: ElementKind? = nil) throws -> (Value, BinaryView) {
        guard isConstructor(ctor) else { throw Problem.js("TypeError") }
        let obj = try invokeCallback(ctor, receiver: .undefined, arguments: args, newTarget: ctor)
        let view = try validView(obj)
        guard view.length >= minimum, kind == nil || view.kind?.isBig == kind?.isBig else { throw Problem.js("TypeError") }
        return (obj, view)
    }

    func lengthOf(_ value: Value) throws -> Int {
        let n = try numberValue(property(value, Units("length".utf16))).rounded(.towardZero)
        if n.isNaN || n <= 0 { return 0 }
        guard n <= 1_048_576 else { throw Problem.limit("array-like length") }
        return Int(n)
    }

    // Spread consumes all items before the next guest instruction. A dense
    // ordinary array with the built-in iterator has no observable reads here.
    func packedSpread(_ source: Value) -> [Value]? {
        guard case .object(let id) = source, heap[id].arrayLength != nil else { return nil }
        let key = PropertyKey.symbol(.wellKnown("iterator"))
        var owner: Int? = id
        while let current = owner {
            guard heap[current].proxy == nil, heap[current].accessors[key] == nil,
                  heap[current].argumentMap == nil else { return nil }
            if let method = heap[current].values[key] { return packedArrayValues(source,using:method) }
            owner = heap[current].prototype
        }
        return nil
    }

    func packedArrayValues(_ source: Value, using method: Value) -> [Value]? {
        guard method.same(builtin("Array.prototype.values")), case .object(let id) = source,
              let n = heap[id].arrayLength, n <= 1_048_576, Int(n) <= heap[id].values.count,
              heap[id].accessors.isEmpty, let proto = prototypes["Array Iterator"],
              directDataProperty(proto,Units("next".utf16))?.same(builtin("ArrayIterator.prototype.next")) == true else { return nil }
        if let values = heap[id].values.denseValues(length:Int(n)) { return values }
        var values: [Value] = []
        values.reserveCapacity(Int(n))
        for i in 0..<n {
            guard let element = heap[id].values[indexedKey(Int(i))] else { return nil }
            values.append(element)
        }
        return values
    }

    // JSC's constructor snapshots the length property slot before looking up the iterator.
    // Its internal lookup stops at a Proxy or module namespace without invoking guest traps.
    private func typedConstructorLengthSlot(_ source: Value) throws -> PropertyDescriptor? {
        let key = PropertyKey.string(Units("length".utf16))
        var owner = objectID(source)
        while let id = owner {
            guard heap[id].proxy == nil, heap[id].moduleBindings == nil else { return nil }
            if let descriptor = try ownDescriptor(id,key) { return descriptor }
            owner = heap[id].prototype
        }
        return nil
    }

    func typedFrom(_ ctor: Value, source: Value, map: Value, thisArg: Value, constructing: Bool = false) throws -> Value {
        guard isConstructor(ctor) else { throw typeError("TypedArray.from requires |this| to be a constructor") }
        guard map.same(.undefined) || isCallable(map) else {
            throw typeError("TypedArray.from requires that the second argument, when provided, be a function")
        }
        guard !source.same(.null), !source.same(.undefined) else {
            throw typeError("TypedArray.from requires an array-like object - not null or undefined")
        }
        let lengthSlot = constructing ? try typedConstructorLengthSlot(source) : nil
        let method = try property(source, .symbol(.wellKnown("iterator")))
        if map.same(.undefined), method.same(builtin("TypedArray.prototype.values")),
           case .object(let id) = source, let src = heap[id].view, let sourceKind = src.kind, src.byteCount != nil,
           !src.store.shared, case .constructor(let name,let owner) = ctor, owner == activeRealm,
           let kind = ElementKind.allCases.first(where:{ $0.constructor == name }),
           let iterator = prototypes["Array Iterator"],
           directDataProperty(iterator,Units("next".utf16))?.same(builtin("ArrayIterator.prototype.next")) == true {
            guard sourceKind.isBig == kind.isBig else { throw typeError("Content types of source and destination typed arrays are different") }
            let n = src.length, value = try newTyped(kind,count:n)
            guard let dest = objectID(value).flatMap({ heap[$0].view }) else { throw InterpreterFault.invalidProgram }
            if sourceKind == kind {
                let size = n * kind.width
                try dest.store.copy(from:src.store, range:src.offset..<src.offset + size, to:0)
            } else {
                try convertElements(from:src, count:n, into:dest)
            }
            return value
        }
        var items = packedArrayValues(source,using:method)
        let indexedConstructor = constructing && items != nil
        if items == nil && !method.same(.null) && !method.same(.undefined) {
            guard isCallable(method) else {
                throw typeError("TypedArray.from requires that the property of the first argument, items[Symbol.iterator], when exists, be a function")
            }
            let record = try iteration(source, method:method)
            var list: [Value] = []
            while let value = try next(record) {
                guard list.count < 1_048_576 else { throw Problem.limit("typed array iterable") }
                list.append(value)
            }
            items = list
        }
        // For dense arrays with the original iterator JSC converts elements in index order.
        // A valueOf callback on one element can change a later element before it is read.
        if indexedConstructor { items = nil }
        let n: Int
        if let items { n = items.count }
        else if constructing {
            let value = try lengthSlot?.getter.map { try readAccessor($0,receiver:source) } ?? lengthSlot?.value ?? .undefined
            n = try toLength(value)
        } else { n = try toLength(property(source,Units("length".utf16))) }
        let (result,view) = try typedCreate(ctor, args: [.number(Double(n))], minimum: 0)
        guard view.length >= n else { throw typeError("TypedArray.from constructed typed array of insufficient length") }
        let sourceView = items == nil ? objectID(source).flatMap { heap[$0].view } : nil
        for i in 0..<n {
            if let sourceView, sourceView.kind != nil, i >= sourceView.length { break }
            let v = try items?[i] ?? property(source, Units(String(i).utf16))
            let mapped = try map.same(.undefined) ? v : invokeCallback(map, receiver:thisArg, arguments:[v,.number(Double(i))])
            if items == nil, !map.same(.undefined), i >= view.length { break }
            try writeElement(view, i, mapped)
        }
        return result
    }

    func bufferMethod(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let a = args.first ?? .undefined
        if name == "$262.detachArrayBuffer" {
            guard let id = objectID(a), let store = heap[id].byteStore, !store.shared, !store.wasmOwned else { throw Problem.js("TypeError") }
            detachBuffer(store)
            return .undefined
        }
        if name == "ArrayBuffer.isView" { return .bool(objectID(a).flatMap { heap[$0].view } != nil) }
        let shared = name.hasPrefix("Shared")
        guard let id = objectID(receiver), let store = heap[id].byteStore, store.shared == shared else { throw typeError(shared ? "Receiver must be SharedArrayBuffer" : "Receiver must be ArrayBuffer") }
        let method = String(name.split(separator: ".").last ?? "")
        switch method {
        case "get byteLength": return .number(Double(store.count))
        case "get maxByteLength": return .number(Double(store.detached ? 0 : store.maximum ?? store.count))
        case "get growable","get resizable": return .bool(store.maximum != nil)
        case "get detached": return .bool(store.detached)
        case "resize","grow":
            guard let max = store.maximum else { throw Problem.js("TypeError") }
            let n = try binaryIndex(a)
            guard !store.detached else { throw typeError("Receiver is detached") }
            let old = store.count
            if store.wasmOwned && (n < old || n % WasmMemory.pageSize != 0) { throw rangeError("Invalid WebAssembly memory size") }
            let failure = (shared ? "grow" : "ArrayBuffer resize") + " failed with new byte length " + String(n)
            guard n <= max, !shared || n >= old else { throw rangeError(failure) }
            do { try store.resize(n, in:self) }
            catch Problem.js("RangeError", nil) { throw rangeError(failure) }
            return .undefined
        case "slice":
            guard !store.detached else { throw typeError("Receiver is detached") }
            let n = store.count, start = try relativePosition(a, length: n)
            let end = try args.count < 2 || args[1].same(.undefined) ? n : relativePosition(args[1], length: n)
            let size = max(0,end-start)
            let ctor = try species(receiver, defaultName: shared ? "SharedArrayBuffer" : "ArrayBuffer")
            let result = try invokeCallback(ctor, receiver: .undefined, arguments: [.number(Double(size))], newTarget: ctor)
            guard let rid = objectID(result), let dest = heap[rid].byteStore else {
                throw typeError("Species construction does not create ArrayBuffer")
            }
            guard dest.shared == shared else {
                throw typeError(shared ? "SharedArrayBuffer.prototype.slice creates non-shared ArrayBuffer" : "ArrayBuffer.prototype.slice creates SharedArrayBuffer")
            }
            guard !dest.detached else { throw typeError("Created ArrayBuffer is detached") }
            guard rid != id else { throw typeError("Species construction returns same ArrayBuffer to a receiver") }
            guard dest.count >= size else { throw typeError("Species construction returns ArrayBuffer which byteLength is less than requested") }
            guard !store.detached else { throw typeError("Receiver is detached") }
            let available = max(0,min(size,store.count-start))
            if available > 0 { try dest.copy(from:store, range:start..<start+available, to:0) }
            return result
        case "transfer","transferToFixedLength":
            let n = try a.same(.undefined) ? store.count : binaryIndex(a)
            guard !store.detached else { throw Problem.js("TypeError") }
            guard !store.wasmOwned else { throw typeError("Cannot transfer a WebAssembly.Memory buffer") }
            let maximum = method == "transfer" ? store.maximum : nil
            guard n <= (maximum ?? maximumBufferReservation) else {
                throw rangeError("ArrayBuffer transfer failed with new byte length " + String(n))
            }
            let target = try store.transferLocal(to:n, maximum:maximum, in:self)
            return .object(wrapBuffer(target))
        default: throw InterpreterFault.invalidProgram
        }
    }

    func dataViewMethod(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        guard let id = objectID(receiver), let view = heap[id].view, view.kind == nil else { throw Problem.js("TypeError") }
        let method = String(name.split(separator: ".").last ?? "")
        if method == "get buffer" { return .object(view.buffer) }
        if method.hasPrefix("get ") {
            guard let n = view.byteCount else { throw typeError("Underlying ArrayBuffer has been detached from the view or out-of-bounds") }
            return .number(Double(method == "get byteLength" ? n : view.offset))
        }
        guard let kind = ElementKind(rawValue: String(method.dropFirst(3))) else { throw InterpreterFault.invalidProgram }
        let index = try binaryIndex(args.first ?? .undefined), writing = method.hasPrefix("set")
        let bits = writing ? try encodeElement(kind, args.count > 1 ? args[1] : .undefined) : 0
        let endian = writing ? 2 : 1, little = args.count > endian && args[endian].booleanValue(in:self)
        guard let n = view.byteCount else { throw typeError("Underlying ArrayBuffer has been detached from the view or out-of-bounds") }
        guard index <= n - kind.width else { throw rangeError("Out of bounds access") }
        if writing {
            try view.store.write(bits, at: view.offset+index,width: kind.width,little: little)
            return .undefined
        }
        return kind.decode(view.store.read(at: view.offset+index,width: kind.width,little: little))
    }
}

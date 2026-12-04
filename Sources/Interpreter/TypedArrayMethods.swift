extension JavaScriptRealm {
    private func sortElements(_ source: BinaryView, into destination: BinaryView, kind: ElementKind,
                              count: Int, compare: Value) throws {
        let width = kind.width
        func read(_ index: Int) -> UInt64 {
            source.store.read(at:source.offset + index * width, width:width, little:true)
        }
        func write(_ index: Int, _ bits: UInt64) throws {
            try destination.store.write(bits, at:destination.offset + index * width, width:width, little:true)
        }
        if compare.same(.undefined), let chunks = source.store.residentChunks(in:source.offset..<source.offset+count*width), chunks.isEmpty {
            try destination.store.clear(destination.offset..<destination.offset+count*width)
            return
        }
        let sign = UInt64(1) << (width * 8 - 1)
        let mask = UInt64.max >> (64 - width * 8)
        let floating = kind == .float16 || kind == .float32 || kind == .float64
        let signed = kind == .int8 || kind == .int16 || kind == .int32 || kind == .bigInt

        if compare.same(.undefined), !floating, width <= 2 && count > Int(mask) {
            let signMask = signed ? sign : 0
            var counts = [Int](repeating:0, count:Int(mask) + 1)
            for i in 0..<count {
                if i & 16_383 == 0 { try pollNativeTraversal() }
                counts[Int(read(i) ^ signMask)] += 1
            }
            var offset = 0
            for rank in counts.indices where counts[rank] > 0 {
                let bits = UInt64(rank) ^ signMask
                for i in offset..<offset+counts[rank] {
                    if i & 16_383 == 0 { try pollNativeTraversal() }
                    try write(i, bits)
                }
                offset += counts[rank]
            }
            return
        }

        if source.store.isPaged && count > 4_194_304 { throw Problem.limit("materialized sort input") }
        var bits = (0..<count).map(read)
        if compare.same(.undefined) {
            if floating {
                let infinity: UInt64
                let nan: UInt64
                switch kind {
                case .float16: infinity = UInt64(Float16.infinity.bitPattern); nan = UInt64(Float16.nan.bitPattern)
                case .float32: infinity = UInt64(Float.infinity.bitPattern); nan = UInt64(Float.nan.bitPattern)
                default: infinity = Double.infinity.bitPattern; nan = Double.nan.bitPattern
                }
                for i in bits.indices where (bits[i] & ~sign) > infinity { bits[i] = nan }
            }
            func rank(_ value: UInt64) -> UInt64 {
                if floating { return value & sign == 0 ? value ^ sign : (~value & mask) }
                return signed ? value ^ sign : value
            }
            bits.sort { rank($0) < rank($1) }
        } else {
            // The callback observes numbers. The sorted storage keeps the original
            // bit patterns, including NaN payloads, for equal comparisons.
            try jsStableSort(&bits, galloping:false) { a, b in
                try sortPrecedes(compare, kind.decode(a), kind.decode(b))
            }
        }
        // A user comparator can detach or shrink the destination during sorting.
        for i in 0..<min(count,destination.length) { try write(i, bits[i]) }
    }

    private func searchResidentElements(_ chunks: [PagedBytes.Chunk], in view: BinaryView, kind: ElementKind,
                                        count: Int, start: Int, value: Value, includes: Bool, reverse: Bool) throws -> Int? {
        func index(_ position: Int) -> Int { reverse ? count - 1 - position : position }
        func match(_ item: Value) -> Bool {
            if includes, case .number(let x) = value, x.isNaN, case .number(let y) = item { return y.isNaN }
            return item.same(value)
        }
        let zeroMatches = match(kind.decode(0))
        let spans = chunks.map { chunk in
            let begin = chunk.offset / kind.width, end = begin + chunk.bytes.count / kind.width
            return reverse ? (count-end)..<(count-begin) : begin..<end
        }.sorted { $0.lowerBound < $1.lowerBound }
        var position = index(start)
        for span in spans where span.upperBound > position {
            if position < span.lowerBound && zeroMatches { return index(position) }
            for i in max(position,span.lowerBound)..<span.upperBound {
                if i & 16_383 == 0 { try pollNativeTraversal() }
                if match(view.get(index(i))) { return index(i) }
            }
            position = span.upperBound
        }
        return position < count && zeroMatches ? index(position) : nil
    }

    func typedMethod(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        if name == "TypedArray.from" { return try typedFrom(receiver, source: a, map: b, thisArg: args.count > 2 ? args[2] : .undefined) }
        if name == "TypedArray.of" {
            guard isConstructor(receiver) else { throw typeError("TypedArray.of requires |this| to be a constructor") }
            let (obj,dest) = try typedCreate(receiver,args: [.number(Double(args.count))], minimum:0)
            guard dest.length >= args.count else { throw typeError("TypedArray.of constructed typed array of insufficient length") }
            for (i,v) in args.enumerated() { try writeElement(dest,i,v) }
            return obj
        }
        let view = objectID(receiver).flatMap {heap[$0].view}
        if name.hasSuffix("get [Symbol.toStringTag]") { return view?.kind.map { .string(Units($0.constructor.utf16)) } ?? .undefined }
        guard let v = view, let kind = v.kind else {
            throw typeError(objectID(receiver) == nil ? "Receiver should be a typed array view but was not an object" : "Receiver should be a typed array view")
        }
        let method = String(name.split(separator: ".").last ?? "")
        switch method {
        case "get buffer": return .object(v.buffer)
        case "get length": return .number(Double(v.length))
        case "get byteLength": return .number(Double(v.byteCount ?? 0))
        case "get byteOffset": return .number(Double(v.byteCount == nil ? 0 : v.offset))
        default: break
        }
        if ["sort","toSorted"].contains(method), !a.same(.undefined), !isCallable(a) {
            throw typeError(name + " requires the comparator argument to be a function or undefined")
        }
        func invalidView() -> GuestThrow { typeError("Underlying ArrayBuffer has been detached from the view or out-of-bounds") }
        guard v.byteCount != nil || method == "subarray" || method == "set" else { throw invalidView() }
        let n = v.length
        func derived(_ count: Int) throws -> (Value, BinaryView) {
            try typedCreate(species(receiver, defaultName: kind.constructor), args: [.number(Double(count))], minimum: count, like: kind)
        }
        func integer(_ x: Value) throws -> Double {
            let number = try numberValue(x)
            return number.isNaN ? 0 : number.rounded(.towardZero)
        }
        switch method {
        case "values","keys","entries": return try iteratorMethod("Array.prototype."+method, receiver)
        case "at","with":
            var i = try integer(a)
            if i < 0 { i += Double(n) }
            if method == "at" { return i >= 0 && i < Double(n) ? v.get(Int(i)) : .undefined }
            let bits = try encodeElement(kind,b)
            guard i >= 0 && i < Double(v.length) else { throw Problem.js("RangeError") }
            let result = try newTyped(kind,count: n)
            let dest = try validView(result)
            if v.length >= n {
                try dest.store.copy(from: v.store, range:v.offset..<v.offset+n*kind.width, to:dest.offset)
                // Coercion can grow a length-tracking view. The index was
                // validated against the source; the result has its old length.
                if i < Double(n) {
                    try dest.store.write(bits, at:dest.offset+Int(i)*kind.width, width:kind.width, little:true)
                }
            } else {
                for j in 0..<n {
                    if j & 16_383 == 0 { try pollNativeTraversal() }
                    try writeElement(dest,j,j == Int(i) ? kind.decode(bits) : v.get(j))
                }
            }
            return result
        case "set":
            guard !args.isEmpty else { throw typeError("Expected at least one argument") }
            let offset = try integer(b)
            guard offset >= 0 else { throw rangeError("Offset should not be negative") }
            guard v.byteCount != nil else { throw invalidView() }
            if let id = objectID(a), let src = heap[id].view, let sk = src.kind {
                guard src.byteCount != nil else { throw invalidView() }
                let count = src.length
                guard offset <= Double(v.length-count) else { throw rangeError("Range consisting of offset and length are out of bounds") }
                guard sk.isBig == kind.isBig else { throw typeError("Content types of source and destination typed arrays are different") }
                if sk == kind {
                    let dest = v.offset+Int(offset)*kind.width, size = count*kind.width
                    try v.store.copy(from: src.store, range: src.offset..<src.offset+size, to: dest)
                } else {
                    try convertElements(from:src, count:count, into:v, at:Int(offset))
                }
            } else {
                let targetLength = v.length
                let src = try requireObject(a), count = try lengthOf(src)
                guard offset <= Double(targetLength-count) else { throw rangeError("Range consisting of offset and length are out of bounds") }
                for i in 0..<count { try writeElement(v,Int(offset)+i,property(src,Units(String(i).utf16))) }
            }
            return .undefined
        case "fill":
            let bits = try encodeElement(kind,a)
            let start = try relativePosition(b,length: n), end = try args.count < 3 || args[2].same(.undefined) ? n : relativePosition(args[2],length: n)
            guard v.byteCount != nil else { throw invalidView() }
            if start < min(end,v.length) {
                if bits == 0 && v.store.isPaged {
                    try v.store.clear(v.offset+start*kind.width..<v.offset+min(end,v.length)*kind.width)
                } else {
                    for i in start..<min(end,v.length) {
                        if i & 16_383 == 0 { try pollNativeTraversal() }
                        try v.store.write(bits,at: v.offset+i*kind.width,width: kind.width,little: true)
                    }
                }
            }
            return receiver
        case "copyWithin":
            let to = try relativePosition(a,length:n), from = try relativePosition(b,length:n)
            let end = try args.count < 3 || args[2].same(.undefined) ? n : relativePosition(args[2],length:n)
            if min(n-to,end-from) > 0 {
                guard v.byteCount != nil else { throw invalidView() }
                let count = min(n-to, v.length-to, min(end,v.length)-from)
                if count > 0 {
                    let size = count*kind.width, first=v.offset+from*kind.width, dest=v.offset+to*kind.width
                    try v.store.copy(from: v.store, range: first..<first+size, to: dest)
                }
            }
            return receiver
        case "slice","subarray":
            let baseOffset = v.store.detached ? 0 : v.offset
            let start = try relativePosition(a,length:n), end = try b.same(.undefined) ? n : relativePosition(b,length:n)
            let count = max(end-start,0)
            if method == "subarray" {
                var list: [Value] = [.object(v.buffer),.number(Double(baseOffset+start*kind.width))]
                if v.fixedBytes != nil || !b.same(.undefined) { list.append(.number(Double(count))) }
                let ctor = try species(receiver,defaultName:kind.constructor)
                if ctor.same(builtin(kind.constructor)), v.store.detached { throw invalidView() }
                return try typedCreate(ctor,args:list,minimum:0,like:kind).0
            }
            let (result,dest) = try derived(count)
            if count > 0 {
                guard v.byteCount != nil else { throw invalidView() }
                let available = min(count,max(0,v.length-start))
                guard available > 0 else { return result }
                guard let targetKind = dest.kind else { throw InterpreterFault.invalidProgram }
                if kind.copiesBytes(to: targetKind) {
                    let first = v.offset + start*kind.width
                    try dest.store.copy(from: v.store, range:first..<first + available*kind.width, to:dest.offset)
                } else if !v.store.sharesStorage(with: dest.store) {
                    try convertElements(from:v, start:start, count:available, into:dest)
                } else {
                    // JSC converts left to right for an overlapping species result
                    // when the source and destination have different representations.
                    for i in 0..<available {
                        if i & 16_383 == 0 { try pollNativeTraversal() }
                        try writeElement(dest,i,v.get(start+i))
                    }
                }
            }
            return result
        case "sort","toSorted","reverse","toReversed":
            let result = try method.hasPrefix("to") ? newTyped(kind,count:n) : receiver
            let dest = try validView(result)
            if method == "reverse" || method == "toReversed" {
                let width = kind.width
                if let chunks = v.store.residentChunks(in:v.offset..<v.offset + n*width) {
                    var reversed: [PagedBytes.Chunk] = []
                    for (offset, chunk) in chunks {
                        var bytes = [UInt8]()
                        bytes.reserveCapacity(chunk.count)
                        for i in (0..<(chunk.count / width)).reversed() {
                            let index = chunk.startIndex + i * width
                            bytes.append(contentsOf: chunk[index..<index + width])
                        }
                        reversed.append((n*width - offset - chunk.count, bytes[...]))
                    }
                    try dest.store.overwrite(dest.offset..<dest.offset + n*width, chunks: reversed)
                    return result
                }
                for i in 0..<(method == "reverse" ? n / 2 : n) {
                    if i & 16_383 == 0 { try pollNativeTraversal() }
                    let j = n - 1 - i
                    let last = v.store.read(at:v.offset+j*width, width:width, little:true)
                    if method == "reverse" {
                        let first = v.store.read(at:v.offset+i*width, width:width, little:true)
                        try v.store.write(first, at:v.offset+j*width, width:width, little:true)
                    }
                    try dest.store.write(last, at:dest.offset+i*width, width:width, little:true)
                }
            } else {
                try sortElements(v, into:dest, kind:kind, count:n, compare:a)
            }
            return result
        case "toLocaleString": return try localeJoin(receiver,length:n,args:args) { v.get($0) }
        case "join":
            let sep = try a.same(.undefined) ? [44] : textValue(a)
            var joined = StringJoin(separator:sep)
            let live = min(n,v.length)
            if let chunks = v.store.residentChunks(in:v.offset..<v.offset+live*kind.width) {
                var next = 0
                for (byteOffset, bytes) in chunks.sorted(by:{ $0.0 < $1.0 }) {
                    let start = byteOffset/kind.width
                    try joined.append([48],copies:start-next,in:self)
                    let count = bytes.count/kind.width
                    for i in 0..<count {
                        // Snapshot bytes belong to this chunk even for shared storage.
                        let first = bytes.startIndex+i*kind.width
                        var bits: UInt64 = 0
                        for j in 0..<kind.width { bits |= UInt64(bytes[first+j]) << (8*j) }
                        try joined.append(textValue(kind.decode(bits)),in:self)
                    }
                    next = start+count
                    try pollNativeTraversal()
                }
                try joined.append([48],copies:live-next,in:self)
            } else {
                for i in 0..<live {
                    if i & 16_383 == 0 { try pollNativeTraversal() }
                    try joined.append(textValue(v.get(i)),in:self)
                }
            }
            try joined.append([],copies:n-live,in:self)
            return .string(joined.text)
        case "includes","indexOf","lastIndexOf":
            let reverse = method == "lastIndexOf"
            if n != 0 {
                var start = try reverse && args.count < 2 ? Double(n-1) : integer(b)
                if start < 0 { start += Double(n) }
                start = reverse ? min(start,Double(n-1)) : max(0,start)
                if start >= 0 && start < Double(n) {
                    if v.length == n, let chunks = v.store.residentChunks(in:v.offset..<v.offset+n*kind.width) {
                        let index = try searchResidentElements(chunks, in:v, kind:kind, count:n,
                            start:Int(start), value:a, includes:method == "includes", reverse:reverse)
                        return method == "includes" ? .bool(index != nil) : .number(Double(index ?? -1))
                    }
                    var i = Int(start)
                    while i >= 0 && i < n {
                        if i & 16_383 == 0 { try pollNativeTraversal() }
                        let item = v.get(i)
                        var match = a.same(item)
                        if method == "includes", case .number(let x) = a, case .number(let y) = item { match = match || x.isNaN && y.isNaN }
                        if match && (method == "includes" || !item.same(.undefined)) { return method == "includes" ? .bool(true) : .number(Double(i)) }
                        i += reverse ? -1 : 1
                    }
                }
            }
            return method == "includes" ? .bool(false) : .number(-1)
        default:
            guard isCallable(a) else { throw typeError(name + " callback must be a function") }
            var selected: [Value] = []
            let mapped = method == "map" ? try derived(n) : nil
            var acc: Value? = args.count > 1 ? b : nil
            for step in 0..<n {
                let i = ["reduceRight","findLast","findLastIndex"].contains(method) ? n-1-step : step
                let item = v.get(i), index = Value.number(Double(i))
                if method.hasPrefix("reduce") {
                    acc = try acc.map { try invokeCallback(a,receiver:.undefined,arguments:[$0,item,index,receiver]) } ?? item
                    continue
                }
                let r = try invokeCallback(a,receiver:b,arguments:[item,index,receiver])
                switch method {
                case "map": if let mapped { try writeElement(mapped.1,i,r) }
                case "filter": if r.booleanValue(in:self) { selected.append(item) }
                case "find","findLast": if r.booleanValue(in:self) { return item }
                case "findIndex","findLastIndex": if r.booleanValue(in:self) { return index }
                case "some": if r.booleanValue(in:self) { return .bool(true) }
                case "every": if !r.booleanValue(in:self) { return .bool(false) }
                case "forEach": break
                default: throw InterpreterFault.invalidProgram
                }
            }
            if let mapped { return mapped.0 }
            if method == "filter" {
                let (obj,dest) = try derived(selected.count)
                for (i,val) in selected.enumerated() { try writeElement(dest,i,val) }
                return obj
            }
            if method.hasPrefix("reduce") {
                guard let acc else { throw typeError(name + " of empty array with no initial value") }
                return acc
            }
            if method == "every" || method == "some" { return .bool(method == "every") }
            return method.hasSuffix("Index") ? .number(-1) : .undefined
        }
    }

    func arrayFrom(_ receiver: Value, _ args: [Value]) throws -> Value {
        let src = args.first ?? .undefined, fn = args.count > 1 ? args[1] : .undefined
        guard fn.same(.undefined) || isCallable(fn) else { throw Problem.js("TypeError") }
        let method = try property(src,.symbol(.wellKnown("iterator")))
        if receiver.same(builtin("Array")) && fn.same(.undefined),
           let values = packedArrayValues(src,using:method) { return makeArray(values) }
        let iterable = !method.same(.undefined) && !method.same(.null)
        if iterable && !isCallable(method) {
            throw typeError("Array.from requires that the property of the first argument, items[Symbol.iterator], when exists, be a function")
        }
        let length = iterable ? 0 : try toLength(property(src,Units("length".utf16)))
        if !iterable && !isConstructor(receiver) && length > Int(UInt32.max) { throw Problem.js("RangeError") }
        let obj = try isConstructor(receiver) ? invokeCallback(receiver,receiver:.undefined,arguments:iterable ? [] : [.number(Double(length))],newTarget:receiver) : makeArray([])
        guard let id = objectID(obj) else { throw InterpreterFault.invalidProgram }
        var it: Iteration?
        if iterable {
            let iterator = try invokeCallback(method,receiver:src,arguments:[])
            guard objectID(iterator) != nil else { throw Problem.js("TypeError") }
            it = try Iteration(source:.protocolIterator(iterator,property(iterator,Units("next".utf16))))
        }
        var i = 0
        while it != nil || i < length {
            let item: Value
            if let it { guard let v = try next(it) else { break }; item = v }
            else { item = try property(src,Units(String(i).utf16)) }
            do {
                guard i < 1_048_576 else { throw Problem.limit("array length") }
                let v = try fn.same(.undefined) ? item : invokeCallback(fn,receiver:args.count > 2 ? args[2] : .undefined,arguments:[item,.number(Double(i))])
                try createDataProperty(id,Units(String(i).utf16),v)
            } catch { if let it { _ = try captureGuestError { try close(it); return .undefined } }; throw error }
            i += 1
        }
        try setProperty(id,Units("length".utf16),.number(Double(i)),throwing:true)
        return obj
    }

    func arrayConcat(_ receiver: Value, _ args: [Value]) throws -> Value {
        let obj = try requireObject(receiver)
        let ctor = try isArray(obj) ? species(obj,defaultName:"Array") : builtin("Array")
        let result = try invokeCallback(ctor,receiver:.undefined,arguments:[.number(0)],newTarget:ctor)
        guard let id = objectID(result) else { throw InterpreterFault.invalidProgram }
        var n = 0
        for item in [obj]+args {
            var spread = false
            if objectID(item) != nil {
                let flag = try property(item,.symbol(.wellKnown("isConcatSpreadable")))
                spread = try flag.same(.undefined) ? isArray(item) : flag.booleanValue(in:self)
            }
            if spread {
                let count = try toLength(property(item,Units("length".utf16)))
                guard count <= 9_007_199_254_740_991 - n else { throw Problem.js("TypeError") }
                for j in 0..<count {
                    guard j < 1_048_576 else { throw Problem.limit("array concatenation length") }
                    let key = Units(String(j).utf16)
                    if try hasProperty(item,key) { try createDataProperty(id,Units(String(n).utf16),property(item,key)) }
                    n += 1
                }
            } else {
                guard n < 9_007_199_254_740_991 else { throw Problem.js("TypeError") }
                try createDataProperty(id,Units(String(n).utf16),item); n += 1
            }
        }
        try setProperty(id,Units("length".utf16),.number(Double(n)),throwing:true)
        return result
    }
}

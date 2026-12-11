let additionalArrayMethods = ["copyWithin","fill","findLast","findLastIndex","flat","flatMap","lastIndexOf",
    "shift","sort","splice","toLocaleString","toReversed","toSorted","toSpliced","unshift","with"]

extension JavaScriptRealm {
    func arraySpecies(_ object: Value, count: Int) throws -> Value {
        if try isArray(object) {
            let ctor = try species(object,defaultName:"Array")
            return try invokeCallback(ctor,receiver:.undefined,arguments:[.number(Double(count))],newTarget:ctor)
        }
        return try native("Array",.undefined,[.number(Double(count))],construct:true)
    }

    func arrayOperation(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        if (name == "sort" || name == "toSorted") && !a.same(.undefined) && !isCallable(a) { throw Problem.js("TypeError") }
        if name == "copyWithin", receiver.same(.null) || receiver.same(.undefined) {
            throw typeError("Array.prototype.copyWithin requires that |this| not be null or undefined")
        }
        let obj = try requireObject(receiver)
        let n = try toLength(property(obj,Units("length".utf16)))
        guard let id = objectID(obj) else { throw InterpreterFault.invalidProgram }
        let maximumOperations = 3_145_728
        var operations = 0
        func spend() throws {
            guard operations < maximumOperations else { throw Problem.limit("array iteration length") }
            operations += 1
        }
        func key(_ i: Int) -> Units { Units(String(i).utf16) }
        func get(_ i: Int) throws -> Value { try spend(); return try property(obj,key(i)) }
        func put(_ i: Int, _ v: Value) throws { try spend(); try setProperty(id,key(i),v,throwing:true) }
        func remove(_ i: Int) throws {
            try spend()
            let k = PropertyKey.string(key(i))
            guard try reflect("Reflect.deleteProperty", [obj, k.value]).booleanValue(in:self) else { throw typeError("Unable to delete property.") }
        }
        func move(_ i: Int, _ dest: Int) throws {
            if try hasProperty(obj,key(i)) { try put(dest,get(i)) } else { try remove(dest) }
        }
        func size(_ len: Int) throws { try setProperty(id,Units("length".utf16),.number(Double(len)),throwing:true) }
        func integer(_ v: Value) throws -> Double {
            let num = try numberValue(v); return num.isNaN ? 0 : num.rounded(.towardZero)
        }
        switch name {
        case "shift":
            if n == 0 { try size(0); return .undefined }
            // The ordinary path charges two operations per dense element.
            if n <= maximumOperations/2, let value = heap.removePacked(id,count:n,first:true) { return value }
            let value = try get(0)
            for j in 1..<n { try move(j,j-1) }
            try remove(n-1); try size(n-1); return value
        case "unshift":
            guard n + args.count <= 9_007_199_254_740_991 else { throw typeError("unshift cannot produce an array of length larger than (2 ** 53) - 1") }
            if !args.isEmpty {
                for j in (0..<n).reversed() { try move(j,j+args.count) }
                for (i,v) in args.enumerated() { try put(i,v) }
            }
            try size(n+args.count); return .number(Double(n+args.count))
        case "fill","copyWithin":
            if name == "fill" {
                let from = try relativePosition(b,length:n)
                let end = try args.count < 3 || args[2].same(.undefined) ? n : relativePosition(args[2],length:n)
                if from < end, end <= 1_048_576, let length = heap[id].arrayLength, end <= Int(length),
                   heap[id].extensible, heap[id].readOnly.isEmpty, heap[id].accessors.isEmpty,
                   hasOrdinaryIndexedPrototypes(id) {
                    if !heap[id].values.fillDense(from..<end, with:a) {
                        for i in from..<end { heap[id].set(indexedKey(i), a) }
                    }
                } else if from < end { for i in from..<end { try put(i,a) } }
            } else {
                let to = try relativePosition(a,length:n), from = try relativePosition(b,length:n)
                let end = try args.count < 3 || args[2].same(.undefined) ? n : relativePosition(args[2],length:n)
                let count = min(end-from,n-to)
                if count > 0 {
                    for j in 0..<count { let i = from < to && to < from+count ? count-1-j : j; try move(from+i,to+i) }
                }
            }
            return obj
        case "lastIndexOf":
            if n == 0 { return .number(-1) }
            let start = try args.count >= 2 ? integer(b) : Double(n-1)
            let k = min(start >= 0 ? start : Double(n)+start,Double(n-1))
            if k >= 0 {
                for i in (0...Int(k)).reversed() {
                    try spend()
                    if try hasProperty(obj,key(i)), try get(i).same(a) { return .number(Double(i)) }
                }
            }
            return .number(-1)
        case "findLast","findLastIndex":
            guard isCallable(a) else { throw Problem.js("TypeError") }
            for i in (0..<n).reversed() {
                let v = try get(i)
                if try invokeCallback(a,receiver:b,arguments:[v,.number(Double(i)),obj]).booleanValue(in:self) { return name == "findLast" ? v : .number(Double(i)) }
            }
            return name == "findLast" ? .undefined : .number(-1)
        case "with","toReversed":
            var index = -1
            if name == "with" {
                let r = try integer(a), j = r >= 0 ? r : Double(n)+r
                guard j >= 0 && j < Double(n) else { throw Problem.js("RangeError") }
                index = Int(j)
            }
            guard n <= Int(UInt32.max) else { throw Problem.js("RangeError") }
            guard n <= 1_048_576 else { throw Problem.limit("array copy length") }
            return try makeArray((0..<n).map { i in i == index ? b : try get(name == "with" ? i : n-1-i) })
        case "sort","toSorted":
            if name == "sort" && n < 2 { return obj }
            var items: [Value] = []
            var undefinedCount = 0
            if name == "toSorted", n > Int(UInt32.max) { throw Problem.js("RangeError") }
            for i in 0..<n {
                try spend()
                if try name == "toSorted" || hasProperty(obj,key(i)) {
                    let item = try get(i)
                    if item.same(.undefined) { undefinedCount += 1 } else { items.append(item) }
                }
            }
            if a.same(.undefined) {
                var entries = try items.map { (value:$0, key:try textValue($0)) }
                entries.sort { $0.key.lexicographicallyPrecedes($1.key) }
                items = entries.map(\.value)
            } else {
                try jsStableSort(&items, galloping:true) { try sortPrecedes(a, $0, $1) }
            }
            items.append(contentsOf:repeatElement(.undefined, count:undefinedCount))
            if name == "toSorted" { return makeArray(items) }
            for (i,item) in items.enumerated() { try put(i,item) }
            for i in items.count..<n { try remove(i) }
            return obj
        case "splice","toSpliced":
            let start = try relativePosition(a,length:n)
            let count = try args.isEmpty ? 0 : args.count == 1 ? n-start : Int(max(0,min(Double(n-start),integer(b))))
            let added = Array(args.dropFirst(2)), delta = added.count-count
            guard n + delta <= 9_007_199_254_740_991 else {
                throw typeError(name == "toSpliced" ? "Array length exceeds 2**53 - 1" : "Splice cannot produce an array of length larger than (2 ** 53) - 1")
            }
            if name == "toSpliced" {
                guard n+delta <= Int(UInt32.max) else { throw Problem.js("RangeError") }
                guard n+delta <= 1_048_576 else { throw Problem.limit("array copy length") }
                var vals = try (0..<start).map(get); vals += added; vals += try ((start+count)..<n).map(get)
                return makeArray(vals)
            }
            let removed = try arraySpecies(obj,count:count)
            guard let dest = objectID(removed) else { throw InterpreterFault.invalidProgram }
            for j in 0..<count {
                try spend()
                if try hasProperty(obj,key(start+j)) { try createDataProperty(dest,key(j),get(start+j)) }
            }
            try setProperty(dest,Units("length".utf16),.number(Double(count)),throwing:true)
            if delta < 0 {
                for j in start+count..<n { try move(j,j+delta) }
                for j in (n+delta..<n).reversed() { try remove(j) }
            } else if delta > 0 { for j in (start+count..<n).reversed() { try move(j,j+delta) } }
            for (i,v) in added.enumerated() { try put(start+i,v) }
            try size(n+delta); return removed
        case "flat","flatMap":
            if name == "flatMap" && !isCallable(a) { throw typeError("Array.prototype.flatMap callback must be a function") }
            let depth = try name == "flat" && !a.same(.undefined) ? max(0,integer(a)) : 1
            let result = try arraySpecies(obj,count:0)
            guard let dest = objectID(result) else { throw InterpreterFault.invalidProgram }
            var output = 0
            func flatten(_ base: Value, _ count: Int, _ remaining: Double, _ level: Int) throws {
                guard level < 48 else { throw Problem.limit("array flatten depth") }
                for i in 0..<count {
                    try spend()
                    if try !hasProperty(base,key(i)) { continue }
                    var v = try property(base,key(i))
                    if level == 0 && name == "flatMap" { v = try invokeCallback(a,receiver:b,arguments:[v,.number(Double(i)),base]) }
                    if remaining > 0, try isArray(v) {
                        try flatten(v,lengthOf(v),remaining-1,level+1)
                    } else {
                        guard output < 1_048_576 else { throw Problem.limit("flattened array length") }
                        try createDataProperty(dest,key(output),v); output += 1
                    }
                }
            }
            try flatten(obj,n,depth,0); return result
        case "toLocaleString":
            return try localeJoin(obj,length:n,args:args) { try get($0) }
        default: throw InterpreterFault.invalidProgram
        }
    }

    func localeJoin(_ obj: Value, length: Int, args: [Value], get: (Int) throws -> Value) throws -> Value {
        guard joining.count < 64 else { throw Problem.limit("array conversion depth") }
        if let id = objectID(obj) {
            if joining.contains(id) { return .string([]) }
            joining.append(id)
        }
        defer { if objectID(obj) != nil { joining.removeLast() } }
        var joined = StringJoin(separator:[44])
        let localeArguments = [args.first ?? .undefined, args.dropFirst().first ?? .undefined]
        for i in 0..<length {
            if i & 16_383 == 0 { try pollNativeTraversal() }
            let value = try get(i)
            var element = Units()
            if !value.same(.null) && !value.same(.undefined) {
                let fn = try property(value,Units("toLocaleString".utf16))
                guard isCallable(fn) else { throw typeError("toLocaleString is not callable") }
                element = try textValue(invokeCallback(fn,receiver:value,arguments:localeArguments))
            }
            try joined.append(element,in:self)
        }
        return .string(joined.text)
    }
}

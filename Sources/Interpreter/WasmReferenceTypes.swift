// Type indices are local to a module. A recursive group's size, index of the
// member within its group, and references to previous groups determine identity.
enum WasmHeapType: Equatable {
    case function, external, exception, noFunction, noExternal, noException, defined(Int)
    case any, equality, i31, structure, array, noInternal
    init?(byte: UInt8) {
        switch byte {
        case 0x6e: self = .any
        case 0x6d: self = .equality
        case 0x6c: self = .i31
        case 0x6b: self = .structure
        case 0x6a: self = .array
        case 0x71: self = .noInternal
        case 0x70: self = .function
        case 0x6f: self = .external
        case 0x69: self = .exception
        case 0x73: self = .noFunction
        case 0x72: self = .noExternal
        case 0x74: self = .noException
        default: return nil
        }
    }
}

enum WasmType: Equatable {
    case i32, i64, f32, f64, v128
    case ref(WasmHeapType, nullable: Bool)
    static let funcref = Self.ref(.function,nullable:true)
    static let externref = Self.ref(.external,nullable:true)
    static let exnref = Self.ref(.exception,nullable:true)
    var reference: Bool { if case .ref = self { return true }; return false }
    var defaultable: Bool { if case .ref(_,false) = self { return false }; return true }
    var exceptionReference: Bool {
        switch self { case .ref(.exception,_),.ref(.noException,_): true; default: false }
    }
    var nonNullable: Self {
        if case .ref(let heap,_) = self { return .ref(heap,nullable:false) }
        return self
    }
    func diagnosticName(in module: WasmModuleData) -> String {
        guard case .ref(let heap,let nullable) = self else { return binaryKind }
        let label: String
        switch heap {
        case .any: label = "any"
        case .equality: label = "eq"
        case .i31: label = "i31"
        case .structure: label = "struct"
        case .array: label = "array"
        case .noInternal: label = "none"
        case .function: label = "func"
        case .external: label = "extern"
        case .exception: label = "exn"
        case .noFunction: label = "nofunc"
        case .noExternal: label = "noextern"
        case .noException: label = "noexn"
        case .defined(let i):
            let kind: String
            switch module.definitions[i].body {
            case .function: kind = "func"
            case .structure: kind = "struct"
            case .array: kind = "array"
            }
            label = "<" + kind + ":" + String(i) + ">"
        }
        return "(ref " + (nullable ? "null " : "") + label + ")"
    }
    var binaryKind: String {
        if case .ref(_,let nullable) = self { return nullable ? "RefNull" : "Ref" }
        return name.uppercased()
    }
    init?(byte: UInt8) {
        switch byte {
        case 0x7f: self = .i32
        case 0x7e: self = .i64
        case 0x7d: self = .f32
        case 0x7c: self = .f64
        case 0x7b: self = .v128
        default:
            guard let heap = WasmHeapType(byte:byte) else { return nil }
            self = .ref(heap,nullable:true)
        }
    }
}

enum WasmFieldStorage: Equatable {
    case i8, i16, full(WasmType)
    var unpacked: WasmType { if case .full(let type) = self { return type }; return .i32 }
    var packed: Bool { if case .full = self { return false }; return true }
}
struct WasmField { let storage: WasmFieldStorage, mutable: Bool }
enum WasmComposite {
    case function(WasmSignature), structure([WasmField]), array(WasmField)
    var kind: WasmHeapType {
        switch self { case .function: .function; case .structure: .structure; case .array: .array }
    }
}
struct WasmTypeDefinition {
    let group: Range<Int>, final: Bool, parent: Int?, body: WasmComposite
}
extension WasmModuleData {
    func arrayField(_ index: Int) throws -> WasmField {
        guard definitions.indices.contains(index), case .array(let field) = definitions[index].body else {
            throw WasmBinaryError(position:0,reason:"type index does not refer to an array")
        }
        return field
    }

    func structFields(_ index: Int) throws -> [WasmField] {
        guard definitions.indices.contains(index), case .structure(let fields) = definitions[index].body else {
            throw WasmBinaryError(position:0,reason:"type index does not refer to a struct")
        }
        return fields
    }

    func signature(_ i: Int) throws -> WasmSignature {
        guard definitions.indices.contains(i), case .function(let sig) = definitions[i].body else {
            throw WasmBinaryError(position:0,reason:"type index does not refer to a function")
        }
        return sig
    }

    func heapTop(_ type: WasmType) -> WasmHeapType? {
        guard case .ref(let heap,_) = type else { return nil }
        switch heap {
        case .defined(let i): return definitions.indices.contains(i) ? (definitions[i].body.kind == .function ? .function : .any) : nil
        case .function,.noFunction: return .function
        case .external,.noExternal: return .external
        case .exception,.noException: return .exception
        default: return .any
        }
    }

    // Use an explicit worklist for comparison. Guest types may reference one
    // another or form deep chains of separately declared groups.
    func sameDefinition(_ lhs: Int, as rhs: Int, in other: WasmModuleData) -> Bool {
        struct Pair: Hashable { let left: Int, right: Int }
        var pending: [Pair] = [], seen: Set<Pair> = []
        func enqueue(_ a: Int, _ b: Int) -> Bool {
            if self === other && a == b { return true }
            guard definitions.indices.contains(a), other.definitions.indices.contains(b) else { return false }
            let g = definitions[a].group, h = other.definitions[b].group
            guard g.count == h.count, a-g.lowerBound == b-h.lowerBound else { return false }
            let pair = Pair(left:g.lowerBound,right:h.lowerBound)
            if seen.insert(pair).inserted { pending.append(pair) }
            return true
        }
        guard enqueue(lhs,rhs) else { return false }
        while let pair = pending.popLast() {
            let a = definitions[pair.left].group, b = other.definitions[pair.right].group
            func equivalentIndex(_ i: Int, _ j: Int) -> Bool {
                if a.contains(i) || b.contains(j) {
                    return a.contains(i) && b.contains(j) && i-a.lowerBound == j-b.lowerBound
                }
                return enqueue(i,j)
            }
            func equivalent(_ left: [WasmType], _ right: [WasmType]) -> Bool {
                guard left.count == right.count else { return false }
                for (x,y) in zip(left,right) {
                    if case .ref(.defined(let i),let n) = x, case .ref(.defined(let j),let m) = y {
                        if n != m || !equivalentIndex(i,j) { return false }
                    } else if x != y { return false }
                }
                return true
            }
            for (i,j) in zip(a,b) {
                let x = definitions[i], y = other.definitions[j]
                guard x.final == y.final else { return false }
                switch (x.parent,y.parent) {
                case (nil,nil): break
                case (let i?,let j?) where equivalentIndex(i,j): break
                default: return false
                }
                func fieldsMatch(_ a: WasmField, _ b: WasmField) -> Bool {
                    guard a.mutable == b.mutable else { return false }
                    if case .full(let x) = a.storage, case .full(let y) = b.storage { return equivalent([x],[y]) }
                    return a.storage == b.storage
                }
                switch (x.body,y.body) {
                case (.function(let a),.function(let b)):
                    guard equivalent(a.parameters,b.parameters), equivalent(a.results,b.results) else { return false }
                case (.structure(let a),.structure(let b)):
                    guard a.count == b.count, zip(a,b).allSatisfy(fieldsMatch) else { return false }
                case (.array(let a),.array(let b)):
                    guard fieldsMatch(a,b) else { return false }
                default: return false
                }
            }
        }
        return true
    }

    func subtype(_ actual: WasmType, of expected: WasmType, in target: WasmModuleData? = nil) -> Bool {
        guard case .ref(let source,let nullable) = actual,
              case .ref(let dest,let allowsNull) = expected else { return actual == expected }
        guard !nullable || allowsNull else { return false }
        switch (source,dest) {
        case (.defined(var i),.defined(let j)):
            while definitions.indices.contains(i) {
                if sameDefinition(i,as:j,in:target ?? self) { return true }
                guard let parent = definitions[i].parent, parent < i else { return false }
                i = parent
            }
            return false
        case (.noInternal,.i31),(.noInternal,.structure),(.noInternal,.array),
             (.noInternal,.equality),(.noInternal,.any),(.i31,.equality),(.structure,.equality),(.array,.equality),
             (.i31,.any),(.structure,.any),(.array,.any),(.equality,.any): return true
        case (.defined(let i),_):
            guard definitions.indices.contains(i) else { return false }
            return subtype(.ref(definitions[i].body.kind,nullable:nullable),of:expected,in:target)
        case (_, .defined(let j)):
            let other = target ?? self
            guard other.definitions.indices.contains(j) else { return false }
            return other.definitions[j].body.kind == .function ? source == .noFunction : source == .noInternal
        case (.noFunction,.function),
             (.noExternal,.external),(.noException,.exception): return true
        default: return source == dest
        }
    }

    func parseTypes(_ reader: inout WasmReader) throws {
        for _ in 0..<(try reader.count()) {
            let explicitGroup = !reader.done && reader.bytes[reader.offset] == 0x4e
            if explicitGroup { _ = try reader.byte() }
            let count = try explicitGroup ? reader.count() : 1
            guard count <= 1_000_000-definitions.count else { throw reader.error("too many types") }
            let group = definitions.count..<definitions.count+count
            reader.typeCount = group.upperBound
            for i in group {
                var kind = try reader.byte(), parent: Int?
                let final = kind != 0x50
                if kind == 0x4f || kind == 0x50 {
                    let supers = try reader.count()
                    guard supers <= 1 else { throw reader.error("multiple supertypes") }
                    if supers == 1 {
                        let index = try reader.index()
                        guard index < i, !definitions[index].final else { throw reader.error("invalid supertype") }
                        parent = index
                    }
                    kind = try reader.byte()
                }
                func field(_ reader: inout WasmReader, at index: Int?) throws -> WasmField {
                    let subject = index.map { String($0) + "th field" } ?? "array's element"
                    let storage: WasmFieldStorage
                    // An invalid signed seven-bit kind fails before consumption.
                    guard !reader.done, reader.bytes[reader.offset] < 128 else { throw reader.error("can't get " + subject + " Type") }
                    if reader.bytes[reader.offset] == 0x78 || reader.bytes[reader.offset] == 0x77 {
                        storage = try reader.byte() == 0x78 ? .i8 : .i16
                    } else {
                        guard let type = try? reader.type() else { throw reader.error("can't get " + subject + " Type") }
                        storage = .full(type)
                    }
                    let flag = try reader.byte()
                    guard flag <= 1 else {
                        let hex = String(flag,radix:16)
                        let category = index == nil ? "array" : "Field's"
                        throw reader.error("invalid " + category + " mutability: 0x" + (hex.count == 1 ? "0" : "") + hex)
                    }
                    return WasmField(storage:storage,mutable:flag == 1)
                }
                let composite: WasmComposite
                switch kind {
                case 0x60: composite = try .function(WasmSignature(parameters:reader.types(),results:reader.types()))
                case 0x5f:
                    var fields: [WasmField] = []
                    let count = try reader.index()
                    guard count <= 10_000 else {
                        throw reader.error("number of fields for struct type at position " + String(i) + " is too big " + String(count) + " maximum 10000")
                    }
                    for fieldIndex in 0..<count { fields.append(try field(&reader,at:fieldIndex)) }
                    composite = .structure(fields)
                case 0x5e: composite = try .array(field(&reader,at:nil))
                default: throw reader.error("invalid composite type")
                }
                definitions.append(WasmTypeDefinition(group:group,final:final,parent:parent,body:composite))
            }
            func fieldSubtype(_ derived: WasmField, _ base: WasmField) -> Bool {
                guard derived.mutable == base.mutable else { return false }
                if case .full(let a) = derived.storage, case .full(let b) = base.storage {
                    return subtype(a,of:b) && (!base.mutable || subtype(b,of:a))
                }
                return derived.storage == base.storage
            }
            for i in group {
                guard let parent = definitions[i].parent else { continue }
                switch (definitions[i].body,definitions[parent].body) {
                case (.function(let derived),.function(let base)):
                    guard base.parameters.count == derived.parameters.count, base.results.count == derived.results.count,
                          zip(base.parameters,derived.parameters).allSatisfy({subtype($0,of:$1)}),
                          zip(derived.results,base.results).allSatisfy({subtype($0,of:$1)}) else { throw reader.error("incompatible function supertype") }
                case (.structure(let derived),.structure(let base)):
                    guard derived.count >= base.count, zip(derived,base).allSatisfy(fieldSubtype) else { throw reader.error("incompatible struct supertype") }
                case (.array(let derived),.array(let base)):
                    guard fieldSubtype(derived,base) else { throw reader.error("incompatible array supertype") }
                default: throw reader.error("incompatible composite supertype")
                }
            }
        }
    }
}

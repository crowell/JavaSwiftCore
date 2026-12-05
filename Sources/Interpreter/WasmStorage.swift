extension Value {
    var wasmI31: Int32? {
        guard case .number(let number) = self, number.bitPattern != (-0.0).bitPattern,
              (-1_073_741_824...1_073_741_823).contains(number) else { return nil }
        return Int32(exactly:number)
    }
}

enum WasmValue {
    case vector(WasmVector), bits(UInt64), reference(Value), exception(Value)
    var vector: WasmVector? { if case .vector(let v) = self { return v }; return nil }
    var raw: UInt64 { if case .bits(let n) = self { return n }; return 0 }
    var index: Int { Int(UInt32(truncatingIfNeeded:raw)) }
    var reference: Value? {
        switch self { case .reference(let v), .exception(let v): return v; case .bits,.vector: return nil }
    }
    var isNull: Bool { if case .reference(let v) = self { return v.same(.null) }; return false }
    static func i31(_ bits: UInt64) -> Self {
        let signed = Int32(bitPattern:UInt32(truncatingIfNeeded:bits) << 1) >> 1
        return .reference(.number(Double(signed)))
    }
    static func zero(_ type: WasmType) -> WasmValue { type.reference ? .reference(.null) : type == .v128 ? .vector(WasmVector()) : .bits(0) }
    func javascript(_ type: WasmType) -> Value {
        switch type {
        case .v128: .undefined // Rejected at the JavaScript boundary.
        case .i32: ElementKind.int32.decode(raw)
        case .i64: ElementKind.bigInt.decode(raw)
        case .f32: ElementKind.float32.decode(raw)
        case .f64: ElementKind.float64.decode(raw)
        case .ref: reference ?? .null
        }
    }
}
extension WasmType {
    var name: String {
        switch self {
        case .ref(.function,_),.ref(.defined,_): "funcref"
        case .ref(.external,_): "externref"
        case .ref(.exception,_): "exnref"
        case .ref(.noFunction,_): "nullfuncref"
        case .ref(.noExternal,_): "nullexternref"
        case .ref(.noException,_): "nullexnref"
        case .ref(.any,_): "anyref"
        case .ref(.equality,_): "eqref"
        case .ref(.i31,_): "i31ref"
        case .ref(.structure,_): "structref"
        case .ref(.array,_): "arrayref"
        case .ref(.noInternal,_): "nullref"
        case .i32: "i32"; case .i64: "i64"; case .f32: "f32"; case .f64: "f64"; case .v128: "v128"
        }
    }
    init?(spelling: String) {
        switch spelling {
        case "i32": self = .i32
        case "i64": self = .i64
        case "f32": self = .f32
        case "f64": self = .f64
        case "externref": self = .externref
        case "anyfunc","funcref": self = .funcref
        default: return nil
        }
    }
    func convert(_ value: Value, in realm: JavaScriptRealm, module: WasmModuleData? = nil) throws -> WasmValue {
        switch self {
        case .v128: throw realm.typeError("WebAssembly vectors cannot cross the JavaScript boundary")
        case .ref(let type,let nullable):
            guard !exceptionReference else { throw realm.typeError("WebAssembly exception references cannot cross the JavaScript boundary") }
            if value.same(.null) {
                guard nullable else { throw realm.typeError(type == .external ? "Non-null Externref cannot be null" : "Argument value did not match the reference type") }
                return .reference(.null)
            }
            guard realm.wasmMatches(value,heapType:type,module:module) else {
                throw realm.typeError("Argument value did not match the reference type")
            }
            return .reference(value)
        case .i32: return try .bits(realm.encodeElement(.int32,value))
        case .i64: return try .bits(realm.encodeElement(.bigInt,value))
        case .f32: return try .bits(realm.encodeElement(.float32,value))
        case .f64: return try .bits(realm.encodeElement(.float64,value))
        }
    }
}
final class WasmGlobal {
    var module: WasmModuleData?
    let descriptor: WasmGlobalType
    var value: WasmValue
    init(_ descriptor: WasmGlobalType, _ value: WasmValue) { self.descriptor = descriptor; self.value = value }
}
final class WasmTable {
    var module: WasmModuleData?
    let descriptor: WasmTableType
    var entries: [Value]
    init(_ type: WasmTableType, value: Value) throws {
        guard type.limits.minimum <= 1_000_000 else { throw Problem.limit("WebAssembly table size") }
        descriptor = type
        entries = Array(repeating:value,count:type.limits.minimum)
    }
    func grow(_ count: Int, filling value: Value) -> Int? {
        let old = entries.count, limit = min(descriptor.limits.maximum ?? Int.max,1_000_000)
        guard count <= limit-old else { return nil }
        entries.append(contentsOf:repeatElement(value,count:count))
        return old
    }
}
final class WasmMemory {
    static let pageSize = 65536
    let limits: WasmLimits
    var buffer: Int
    init(_ limits: WasmLimits, realm: JavaScriptRealm) throws {
        self.limits = limits
        let size = limits.minimum * Self.pageSize
        if limits.shared {
            guard let backing = makeSharedStorage(size:size,maximum:(limits.maximum ?? 65536)*Self.pageSize) else {
                throw Problem.limit("shared WebAssembly storage")
            }
            buffer = realm.wrapBuffer(ByteStore(wasmShared:backing, fixed:size))
        } else {
            let storage = try ByteStore(size:size,maximum:nil,shared:false,owner:realm,sparse:true)
            buffer = realm.wrapBuffer(storage)
        }
        realm.heap[buffer].byteStore?.wasmOwned = true
    }
    init(sharing backing: any SharedByteStorage, limits: WasmLimits, realm: JavaScriptRealm) {
        self.limits = limits
        buffer = realm.wrapBuffer(ByteStore(wasmShared:backing,fixed:backing.count))
    }
    func storage(_ realm: JavaScriptRealm) throws -> ByteStore {
        guard let store = realm.heap.read(buffer, { $0.byteStore }), !store.detached else { throw InterpreterFault.invalidProgram }
        if let backing = store.backing, store.maximum == nil, store.count != backing.count {
            let replacement = ByteStore(wasmShared:backing,fixed:backing.count)
            buffer = realm.wrapBuffer(replacement)
            return replacement
        }
        return store
    }
    func view(resizable: Bool, realm: JavaScriptRealm) throws -> Value {
        let old = try storage(realm)
        if (old.maximum != nil) == resizable { return .object(buffer) }
        let length = old.count, maximum = resizable ? (limits.maximum ?? 65536)*Self.pageSize : nil
        let store: ByteStore
        if let backing = old.backing { store = ByteStore(wasmShared:backing,fixed:resizable ? nil : length) }
        else { store = try old.transferLocal(to:length,maximum:maximum,in:realm) }
        store.wasmOwned = true
        buffer = realm.wrapBuffer(store)
        return .object(buffer)
    }
    func grow(_ delta: Int, realm: JavaScriptRealm) throws -> Int? {
        let old = try storage(realm)
        guard delta >= 0, delta <= (limits.maximum ?? 65536) else { return nil }
        if let backing = old.backing {
            // All agents must receive distinct previous sizes from concurrent growth.
            guard let previous = backing.grow(by:delta*Self.pageSize) else { return nil }
            if delta > 0, old.maximum == nil {
                buffer = realm.wrapBuffer(ByteStore(wasmShared:backing,fixed:previous+delta*Self.pageSize))
            }
            return previous/Self.pageSize
        }
        let pages = old.count / Self.pageSize
        guard delta <= (limits.maximum ?? 65536)-pages else { return nil }
        let size = (pages+delta)*Self.pageSize
        do {
            if old.maximum != nil { try old.resize(size,in:realm) }
            else {
                let result = try old.transferLocal(to:size,maximum:nil,in:realm)
                result.wasmOwned = true
                buffer = realm.wrapBuffer(result)
            }
        } catch Problem.limit { return nil } catch Problem.js("RangeError", nil) { return nil }
        return pages
    }
}

struct WasmFunctionAddress { let instance: Int, index: Int }
final class WasmInstance {
    let module: WasmModuleData
    var functions: [Value] = [], imports: [Value] = []
    var tags: [Int] = [], globals: [Int] = [], tables: [Int] = [], memories: [Int] = []
    var elements: [[Value]] = [], data: [ArraySlice<UInt8>] = []
    var exports: Value = .undefined
    init(_ module: WasmModuleData) { self.module = module }
    func eval(_ expr: WasmConstant, realm: JavaScriptRealm) throws -> WasmValue {
        var values: [WasmValue] = []
        for op in expr.instructions {
            switch op {
            case .vector(let v): values.append(.vector(v))
            case .number(_,let n): values.append(.bits(n))
            case .null: values.append(.reference(.null))
            case .function(let i): values.append(.reference(functions[i]))
            case .global(let i):
                guard globals.indices.contains(i), let g = realm.heap[globals[i]].wasmGlobal else { throw InterpreterFault.invalidProgram }
                values.append(g.value)
            case .aggregate(let opcode,let index,let count):
                let object: WasmAggregate
                if opcode <= 1 {
                    let fields = try module.structFields(index)
                    let initial: [WasmValue]
                    if opcode == 0 {
                        guard fields.count <= values.count else { throw InterpreterFault.invalidProgram }
                        initial = zip(fields,values.suffix(fields.count)).map { $0.storage.store($1) }
                        values.removeLast(fields.count)
                    } else { initial = fields.map { .zero($0.storage.unpacked) } }
                    object = WasmAggregate(structure:initial,module:module,type:index)
                } else {
                    let storage = try module.arrayField(index).storage
                    if opcode == 8 {
                        guard count <= values.count else { throw InterpreterFault.invalidProgram }
                        object = try WasmAggregate(array:count,initial:.zero(storage.unpacked),element:storage,module:module,type:index)
                        for (i,v) in values.suffix(count).enumerated() { object.setElement(i,storage.store(v)) }
                        values.removeLast(count)
                    } else {
                        guard let size = values.popLast() else { throw InterpreterFault.invalidProgram }
                        let initial: WasmValue
                        if opcode == 6 {
                            guard let v = values.popLast() else { throw InterpreterFault.invalidProgram }; initial = v
                        } else { initial = .zero(storage.unpacked) }
                        object = try WasmAggregate(array:size.index,initial:initial,element:storage,module:module,type:index)
                    }
                }
                values.append(.reference(realm.wasmGCObject(object)))
            case .i31:
                guard let operand = values.popLast() else { throw InterpreterFault.invalidProgram }
                values.append(.i31(operand.raw))
            case .convertReference: break
            case .arithmetic(let opcode):
                guard let rhs = values.popLast(), let lhs = values.popLast() else { throw InterpreterFault.invalidProgram }
                values.append(try .bits(wasmNumeric(opcode,lhs.raw,rhs.raw)))
            }
        }
        guard values.count == 1, let value = values.last else { throw InterpreterFault.invalidProgram }
        return value
    }
}
func wasmRange(_ start: Int, _ length: Int, limit: Int, message: String) throws -> Range<Int> {
    guard start >= 0, start <= limit, length >= 0, length <= limit-start else { throw WasmTrap(message) }
    return start..<start+length
}

// The JavaScript wrapper has no public fields. Wasm accesses its contents
// through the field or element types from the defining module.
final class WasmAggregate {
    let module: WasmModuleData, typeIndex: Int, count: Int
    private var fields: [WasmValue]
    private var repeated: WasmValue
    private var pages: [Int:[WasmValue]] = [:]
    private static let pageSize = 256

    init(structure fields: [WasmValue], module: WasmModuleData, type: Int) {
        self.module = module; self.typeIndex = type; self.fields = fields
        count = fields.count; repeated = .bits(0)
    }
    init(array size: Int, initial: WasmValue, element: WasmFieldStorage, module: WasmModuleData, type: Int) throws {
        guard size <= (1 << 30) / element.byteWidth else { throw WasmTrap("Failed to allocate new array") }
        self.module = module; self.typeIndex = type; self.count = size
        fields = []; repeated = element.store(initial)
    }
    func field(_ i: Int) -> WasmValue { fields[i] }
    func setField(_ i: Int, _ value: WasmValue) { fields[i] = value }
    func element(_ i: Int) -> WasmValue { pages[i / Self.pageSize]?[i % Self.pageSize] ?? repeated }
    func setElement(_ i: Int, _ value: WasmValue) {
        let page = i / Self.pageSize
        pages[page,default:Array(repeating:repeated,count:min(Self.pageSize,count-page*Self.pageSize))][i % Self.pageSize] = value
    }
    func fill(_ range: Range<Int>, with value: WasmValue) {
        if range == 0..<count { repeated = value; pages.removeAll(); return }
        for i in range { setElement(i,value) }
    }
    func trace(_ visit: (Value?) -> Void) {
        visit(repeated.reference)
        for field in fields { visit(field.reference) }
        for page in pages.values { for element in page { visit(element.reference) } }
    }
}

extension WasmFieldStorage {
    var byteWidth: Int {
        switch self {
        case .i8: 1; case .i16: 2
        case .full(.v128): 16
        case .full(.i32),.full(.f32): 4
        default: 8
        }
    }
    func store(_ value: WasmValue) -> WasmValue {
        switch self { case .i8: .bits(value.raw & 255); case .i16: .bits(value.raw & 65535); case .full: value }
    }
    func load(_ value: WasmValue, signed: Bool) -> WasmValue {
        if !signed { return value }
        switch self {
        case .i8: return .bits(UInt64(UInt32(bitPattern:Int32(Int8(truncatingIfNeeded:value.raw)))))
        case .i16: return .bits(UInt64(UInt32(bitPattern:Int32(Int16(truncatingIfNeeded:value.raw)))))
        case .full: return value
        }
    }
}

extension JavaScriptRealm {
    func wasmGCObject(_ aggregate: WasmAggregate) -> Value {
        var object = HeapObject()
        object.wasmAggregate = aggregate
        object.extensible = false
        return allocate(object)
    }

    func wasmMatches(_ value: Value, heapType: WasmHeapType, module: WasmModuleData?) -> Bool {
        let id = objectID(value)
        let aggregate = id.flatMap { heap[$0].wasmAggregate }
        switch heapType {
        case .any,.external: return true
        case .equality: return aggregate != nil || value.wasmI31 != nil
        case .i31: return value.wasmI31 != nil
        case .structure,.array:
            guard let aggregate else { return false }
            return aggregate.module.definitions[aggregate.typeIndex].body.kind == heapType
        case .function: return id.flatMap { heap[$0].wasmFunction } != nil
        case .defined(let expected):
            guard let module else { return false }
            let owner: WasmModuleData, index: Int
            if let aggregate { owner = aggregate.module; index = aggregate.typeIndex }
            else if let address = id.flatMap({heap[$0].wasmFunction}), let instance = heap[address.instance].wasmInstance {
                owner = instance.module; index = owner.functions[address.index]
            } else { return false }
            return owner.subtype(.ref(.defined(index),nullable:false),of:.ref(.defined(expected),nullable:false),in:module)
        case .exception,.noException,.noFunction,.noExternal,.noInternal: return false
        }
    }
}

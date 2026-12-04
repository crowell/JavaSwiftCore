// WebAssembly binary values and sections. Every offset stays inside its section.
struct WasmFeatures: Sendable {
    var simd = true, relaxedSIMD = false, multiMemory = false, wideArithmetic = false, tailCalls = true
}
struct WasmSignature: Equatable {
    var parameters: [WasmType] = []
    var results: [WasmType] = []
}
struct WasmLimits: Sendable { let minimum: Int, maximum: Int?, shared: Bool }
struct WasmTableType { let element: WasmType, limits: WasmLimits }
struct WasmGlobalType { let type: WasmType, mutable: Bool }
enum WasmExternal {
    case function(Int), table(WasmTableType), memory(WasmLimits), global(WasmGlobalType), tag(Int)
    var kind: String {
        switch self { case .function: "function"; case .table: "table"; case .memory: "memory"; case .global: "global"; case .tag: "tag" }
    }
}
struct WasmConstant {
    enum Instruction {
        case aggregate(opcode: Int, type: Int, count: Int)
        case vector(WasmVector), number(WasmType,UInt64), null(WasmType), function(Int), global(Int), arithmetic(Int), i31, convertReference(toExternal: Bool)
    }
    let instructions: [Instruction]
    static func function(_ index: Int) -> Self { Self(instructions:[.function(index)]) }
    var declaredFunction: Int? {
        guard instructions.count == 1, case .function(let index) = instructions[0] else { return nil }
        return index
    }
}
struct WasmBinaryError: Error {
    let position: Int, reason: String
    var function: Int? = nil
    var isValidation = true
}
struct WasmReader {
    let bytes: ArraySlice<UInt8>
    let features: WasmFeatures
    var typeCount = 0
    var offset: Int
    init(_ data: ArraySlice<UInt8>, features: WasmFeatures) {
        bytes = data; self.features = features; offset = data.startIndex
    }
    var done: Bool { offset == bytes.endIndex }
    func error(_ reason: String) -> WasmBinaryError { WasmBinaryError(position:offset,reason:reason) }
    mutating func byte() throws -> UInt8 {
        guard offset < bytes.endIndex else { throw error("unexpected end of section") }
        let result = bytes[offset]
        offset += 1
        return result
    }
    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= bytes.endIndex-offset else { throw error("section extends past the end of the module") }
        let start = offset
        offset += count
        return bytes[start..<offset]
    }
    mutating func leb(_ width: Int, signed: Bool) throws -> UInt64 {
        var result: UInt64 = 0
        for shift in stride(from:0,to:width,by:7) {
            let b = try byte(), payload = UInt64(b & 127), bits = min(7,width-shift)
            let mask = (UInt64(1)<<bits)-1
            let negative = signed && payload & (UInt64(1)<<(bits-1)) != 0
            if b & 128 == 0 {
                let upper = payload & ~mask
                guard upper == (negative ? UInt64(127) & ~mask : 0) else { throw error("integer representation too large") }
                result |= (payload & mask)<<shift
                if negative && shift+bits < 64 { result |= UInt64.max<<(shift+bits) }
                return result
            }
            result |= (payload & mask)<<shift
        }
        throw error("integer representation too long")
    }
    mutating func index() throws -> Int { try Int(leb(32,signed:false)) }
    mutating func count() throws -> Int {
        let n = try index()
        guard n <= 1_000_000, n <= bytes.endIndex-offset else { throw error("invalid vector length") }
        return n
    }
    mutating func name() throws -> String {
        let n = try index(), slice = try take(n)
        let text = String(decoding:slice,as:UTF8.self)
        guard text.utf8.elementsEqual(slice) else { throw error("invalid UTF-8 name") }
        return text
    }
    mutating func heapType() throws -> WasmHeapType {
        let n = Int64(bitPattern:try leb(33,signed:true))
        if n >= 0 {
            guard n < typeCount else { throw error("invalid heap type index") }
            return .defined(Int(n))
        }
        guard n >= -64, let type = WasmHeapType(byte:UInt8(128+n)) else { throw error("unknown heap type") }
        return type
    }
    mutating func type() throws -> WasmType {
        let code = try byte()
        if code == 0x63 || code == 0x64 { return try .ref(heapType(),nullable:code == 0x63) }
        guard let t = WasmType(byte:code), t != .v128 || features.simd else { throw error("unknown value type") }
        return t
    }
    mutating func types() throws -> [WasmType] {
        let n = try count()
        return try (0..<n).map { _ in try type() }
    }
    mutating func limits(memory: Bool) throws -> WasmLimits {
        let flags = try byte()
        guard flags == 0 || flags == 1 || memory && flags == 3 else { throw error("unsupported limits flags") }
        let lo = try index(), hi = try flags & 1 != 0 ? index() : nil
        guard lo <= (hi ?? Int.max), !memory || (hi ?? lo) <= 65536 else { throw error("invalid limits") }
        return WasmLimits(minimum:lo,maximum:hi,shared:flags==3)
    }
    mutating func table(requiresDefault: Bool = false) throws -> WasmTableType {
        guard let t = try? type() else { throw error("can't parse Table type") }
        guard t.reference else { throw error("Table type should be a ref type, got " + t.binaryKind) }
        guard !requiresDefault || t.defaultable else { throw error("Table's type must be defaultable") }
        return try WasmTableType(element:t,limits:limits(memory:false))
    }
    mutating func globalType() throws -> WasmGlobalType {
        let t = try type(), m = try byte()
        guard m <= 1 else { throw error("invalid global mutability") }
        return WasmGlobalType(type:t,mutable:m==1)
    }
    mutating func tag() throws -> Int {
        guard try byte() == 0 else { throw error("invalid tag attribute") }
        return try index()
    }
    mutating func fixed(_ n: Int) throws -> UInt64 {
        var bits: UInt64 = 0
        for (i,b) in try take(n).enumerated() { bits |= UInt64(b)<<(i*8) }
        return bits
    }
    mutating func constant() throws -> WasmConstant {
        var instructions: [WasmConstant.Instruction] = []
        while true {
            let opcode = try byte()
            let instruction: WasmConstant.Instruction
            switch opcode {
            case 0x0b: return WasmConstant(instructions:instructions)
            case 0x41: instruction = try .number(.i32,leb(32,signed:true) & 0xffff_ffff)
            case 0x42: instruction = try .number(.i64,leb(64,signed:true))
            case 0x43: instruction = try .number(.f32,fixed(4))
            case 0x44: instruction = try .number(.f64,fixed(8))
            case 0xfd:
                guard features.simd, try index() == 12 else { throw error("invalid vector constant") }
                instruction = try .vector(WasmVector(low:fixed(8),high:fixed(8)))
            case 0xfb:
                let sub = try index()
                switch sub {
                case 0,1,6,7,8:
                    let type = try index(), count = try sub == 8 ? index() : 0
                    guard count <= 10_000 else { throw error("too many fixed array elements") }
                    instruction = .aggregate(opcode:sub,type:type,count:count)
                case 26: instruction = .convertReference(toExternal:false)
                case 27: instruction = .convertReference(toExternal:true)
                case 28: instruction = .i31
                default: throw error("invalid reference constant")
                }
            case 0x23: instruction = try .global(index())
            case 0xd0:
                instruction = try .null(.ref(heapType(),nullable:true))
            case 0xd2: instruction = try .function(index())
            case 0x6a...0x6c, 0x7c...0x7e: instruction = .arithmetic(Int(opcode))
            default: throw error("unsupported constant expression")
            }
            instructions.append(instruction)
        }
    }
}
struct WasmExport { let name: String, kind: UInt8, index: Int }
struct WasmImport { let module: String, name: String, external: WasmExternal }
struct WasmDataSegment { let memory: Int?, offset: WasmConstant?, bytes: ArraySlice<UInt8> }
struct WasmElementSegment { let table: Int?, offset: WasmConstant?, type: WasmType, items: [WasmConstant], declarative: Bool }
struct WasmBody { let locals: [WasmType], code: [WasmOp] }
final class WasmModuleData {
    let binary: [UInt8]
    var definitions: [WasmTypeDefinition] = []
    var functions: [Int] = [], bodies: [WasmBody] = []
    var declaredFunctions: Set<Int> = []
    var imports: [WasmImport] = [], exports: [WasmExport] = []
    var memories: [WasmLimits] = [], tables: [WasmTableType] = [], globals: [WasmGlobalType] = []
    var initialTables: [WasmConstant?] = []
    var initialGlobals: [WasmConstant] = [], data: [WasmDataSegment] = [], elements: [WasmElementSegment] = []
    var custom: [(String,ArraySlice<UInt8>)] = []
    var start: Int?, dataCount: Int?
    var tags: [Int] = [], importedTags = 0
    var importedFunctions = 0, importedTables = 0, importedMemories = 0, importedGlobals = 0

    let features: WasmFeatures
    init(_ bytes: [UInt8], features: WasmFeatures = WasmFeatures()) throws {
        binary = bytes
        self.features = features
        var r = WasmReader(bytes[...],features:features)
        guard try r.take(8).elementsEqual([0,97,115,109,1,0,0,0]) else { throw r.error("invalid magic number or version") }
        var previous = 0, totalLocals = 0, totalInstructions = 0
        while !r.done {
            let section = try r.byte(), length = try r.index()
            var s = try WasmReader(r.take(length),features:features)
            s.typeCount = definitions.count
            if section != 0 {
                let orderBySection = [0,1,2,3,4,5,7,8,9,10,12,13,11,6]
                guard orderBySection.indices.contains(Int(section)) else { throw s.error("unknown section") }
                let order = orderBySection[Int(section)]
                guard order > previous else { throw s.error("duplicate or out-of-order section") }
                previous = order
            }
            switch section {
            case 0:
                let name = try s.name()
                custom.append((name,try s.take(s.bytes.endIndex-s.offset)))
            case 1:
                try parseTypes(&s)
            case 2:
                for _ in 0..<(try s.count()) {
                    let module = try s.name(), name = try s.name(), item: WasmExternal
                    switch try s.byte() {
                    case 0:
                        let i = try s.index()
                        functions.append(i); importedFunctions += 1; item = .function(i)
                    case 1:
                        let t = try s.table()
                        tables.append(t); importedTables += 1; item = .table(t)
                    case 2:
                        let t = try s.limits(memory:true)
                        memories.append(t); importedMemories += 1; item = .memory(t)
                    case 3:
                        let t = try s.globalType()
                        globals.append(t); importedGlobals += 1; item = .global(t)
                    case 4:
                        let t = try s.tag()
                        tags.append(t); importedTags += 1; item = .tag(t)
                    default: throw s.error("invalid import kind")
                    }
                    imports.append(WasmImport(module:module,name:name,external:item))
                }
            case 3: for _ in 0..<(try s.count()) { functions.append(try s.index()) }
            case 4:
                for _ in 0..<(try s.count()) {
                    let initialized = !s.done && s.bytes[s.offset] == 0x40
                    if initialized {
                        _ = try s.byte()
                        guard try s.byte() == 0 else { throw s.error("invalid table initializer prefix") }
                    }
                    tables.append(try s.table(requiresDefault:!initialized))
                    initialTables.append(try initialized ? s.constant() : nil)
                }
            case 5: for _ in 0..<(try s.count()) { memories.append(try s.limits(memory:true)) }
            case 13: for _ in 0..<(try s.count()) { tags.append(try s.tag()) }
            case 6:
                for _ in 0..<(try s.count()) {
                    globals.append(try s.globalType())
                    let initial = try s.constant()
                    if let index = initial.declaredFunction { declaredFunctions.insert(index) }
                    initialGlobals.append(initial)
                }
            case 7:
                var names = Set<[UInt8]>()
                for _ in 0..<(try s.count()) {
                    let name = try s.name(), kind = try s.byte(), index = try s.index()
                    guard names.insert(Array(name.utf8)).inserted, kind <= 4 else { throw s.error("invalid export") }
                    exports.append(WasmExport(name:name,kind:kind,index:index))
                    if kind == 0 { declaredFunctions.insert(index) }
                }
            case 8: start = try s.index()
            case 9:
                for _ in 0..<(try s.count()) {
                    let flags = try s.index()
                    guard flags < 8 else { throw s.error("invalid element segment") }
                    let active = flags & 1 == 0
                    let table = try active ? (flags & 2 != 0 ? s.index() : 0) : nil
                    let offset = try active ? s.constant() : nil
                    var t = WasmType.funcref
                    if flags & 3 != 0 {
                        if flags & 4 != 0 { t = try s.type() }
                        else if try s.byte() != 0 { throw s.error("invalid element kind") }
                    }
                    guard t.reference else { throw s.error("invalid element reference type") }
                    var items: [WasmConstant] = []
                    for _ in 0..<(try s.count()) { items.append(try flags & 4 != 0 ? s.constant() : .function(s.index())) }
                    for item in items { if let index = item.declaredFunction { declaredFunctions.insert(index) } }
                    elements.append(WasmElementSegment(table:table,offset:offset,type:t,items:items,declarative:flags & 3 == 3))
                }
            case 12: dataCount = try s.index()
            case 10:
                let n = try s.count()
                guard n == functions.count-importedFunctions else { throw s.error("function and code section lengths differ") }
                for i in 0..<n {
                    let function = functions[importedFunctions+i]
                    guard let signature = try? signature(function) else { throw s.error("invalid function type") }
                    let size = try s.index()
                    var body = try WasmReader(s.take(size),features:features)
                    body.typeCount = definitions.count
                    var locals: [WasmType] = []
                    for _ in 0..<(try body.count()) {
                        let count = try body.index(), type = try body.type()
                        guard count <= 65536-locals.count, count <= 1_000_000-totalLocals else { throw body.error("too many locals") }
                        totalLocals += count
                        locals.append(contentsOf:repeatElement(type,count:count))
                    }
                    let ops = try decodeWasmCode(&body,module:self,signature:signature,locals:locals)
                    totalInstructions += ops.count
                    guard totalInstructions <= 2_000_000 else { throw body.error("module instruction limit exceeded") }
                    guard body.done else { throw body.error("trailing bytes after function end") }
                    bodies.append(WasmBody(locals:locals,code:ops))
                }
            case 11:
                for _ in 0..<(try s.count()) {
                    let mode = try s.index()
                    guard mode <= 2 else { throw s.error("invalid data segment") }
                    let mem = try mode == 0 ? 0 : mode == 2 ? s.index() : nil
                    let offset = try mem == nil ? nil : s.constant(), n = try s.index()
                    data.append(try WasmDataSegment(memory:mem,offset:offset,bytes:s.take(n)))
                }
            default: throw s.error("unsupported section")
            }
            guard s.done else { throw s.error("trailing bytes in section") }
        }
        guard functions.allSatisfy({ (try? signature($0)) != nil }), bodies.count == functions.count-importedFunctions,
              dataCount == nil || dataCount == data.count, memories.count <= (features.multiMemory ? 100 : 1) else { throw r.error("invalid module declarations") }
        guard tags.allSatisfy({ (try? signature($0).results.isEmpty) == true }) else { throw r.error("invalid tag type") }
        if let start {
            guard functions.indices.contains(start), (try? signature(functions[start])) == WasmSignature() else { throw r.error("invalid start function") }
        }
        for e in exports {
            guard e.index < [functions.count,tables.count,memories.count,globals.count,tags.count][Int(e.kind)] else { throw r.error("invalid export index") }
        }
        func validate(_ constant: WasmConstant, as type: WasmType, availableGlobals: Int, initializer: String? = nil) throws {
            var stack: [WasmType] = []
            for op in constant.instructions {
                switch op {
                case .vector: stack.append(.v128)
                case .number(let t,_), .null(let t): stack.append(t)
                case .function(let i):
                    guard functions.indices.contains(i) else { throw r.error("invalid function reference") }
                    stack.append(.ref(.defined(functions[i]),nullable:false))
                case .global(let i):
                    guard i < availableGlobals, !globals[i].mutable else { throw r.error("invalid constant global") }
                    stack.append(globals[i].type)
                case .aggregate(let opcode,let index,let count):
                    func take(_ expected: WasmType) throws {
                        guard let actual = stack.popLast(), subtype(actual,of:expected) else { throw r.error("constant operand type mismatch") }
                    }
                    if opcode <= 1 {
                        let fields = try structFields(index)
                        if opcode == 0 { for f in fields.reversed() { try take(f.storage.unpacked) } }
                        else if fields.contains(where:{!$0.storage.unpacked.defaultable}) { throw r.error("struct field is not defaultable") }
                    } else {
                        let item = try arrayField(index).storage.unpacked
                        if opcode == 8 { for _ in 0..<count { try take(item) } }
                        else {
                            try take(.i32)
                            if opcode == 6 { try take(item) }
                            else if !item.defaultable { throw r.error("array element is not defaultable") }
                        }
                    }
                    stack.append(.ref(.defined(index),nullable:false))
                case .i31:
                    guard stack.popLast() == .i32 else { throw r.error("constant operand type mismatch") }
                    stack.append(.ref(.i31,nullable:false))
                case .convertReference(let external):
                    guard let source = stack.popLast(), case .ref(_,let nullable) = source,
                          subtype(source,of:.ref(external ? .any : .external,nullable:true)) else { throw r.error("constant reference type mismatch") }
                    stack.append(.ref(external ? .external : .any,nullable:nullable))
                case .arithmetic(let opcode):
                    let number: WasmType = opcode < 0x7c ? .i32 : .i64
                    guard stack.popLast() == number, stack.popLast() == number else { throw r.error("constant operand type mismatch") }
                    stack.append(number)
                }
            }
            guard stack.count == 1, let result = stack.last else { throw r.error("constant type mismatch") }
            if !subtype(result,of:type) {
                if let initializer {
                    let section = initializer.prefix(1).uppercased() + initializer.dropFirst()
                    throw r.error(section + " init_expr opcode of type " + result.binaryKind + " doesn't match " + initializer + "'s type " + type.binaryKind)
                }
                throw r.error("constant type mismatch")
            }
        }
        for (table,initial) in zip(tables.dropFirst(importedTables),initialTables) {
            if let initial { try validate(initial,as:table.element,availableGlobals:importedGlobals,initializer:"table") }
            else if !table.element.defaultable { throw r.error("non-null table requires an initializer") }
        }
        for (i,v) in initialGlobals.enumerated() {
            let index = i+importedGlobals
            try validate(v,as:globals[index].type,availableGlobals:index,initializer:"global")
        }
        for d in data {
            if let index = d.memory, let offset = d.offset {
                guard memories.indices.contains(index) else { throw r.error("invalid data memory") }
                try validate(offset,as:.i32,availableGlobals:globals.count)
            }
        }
        for e in elements {
            if let index = e.table, let offset = e.offset {
                guard tables.indices.contains(index), subtype(e.type,of:tables[index].element) else { throw r.error("invalid element table") }
                try validate(offset,as:.i32,availableGlobals:globals.count)
            }
            for item in e.items { try validate(item,as:e.type,availableGlobals:globals.count) }
        }
    }
}

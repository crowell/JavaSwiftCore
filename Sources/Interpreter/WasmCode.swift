struct WasmHandler {
    let tag: Int?, destination: Int
    var reference = false
}
struct WasmOp {
    let opcode: Int
    var numericArity: UInt8 = 0
    var scalarPair: WasmScalarPair?
    var memoryAccess: (width: Int, signed: Bool, returnsI32: Bool)?
    var refType: WasmType?
    var functionType = 0
    var a = 0, b = 0, memory = 0, bits: UInt64 = 0, high: UInt64 = 0
    var labels: [Int] = []
    var handlers: [WasmHandler] = [], delegate: Int?
    var signature = WasmSignature()
    var alternate = -1, end = -1
}
private struct WasmValidationFrame {
    let opcode: Int, start: Int, height: Int, signature: WasmSignature
    var initializationHeight = 0
    var unreachable = false, sawElse = false, sawCatchAll = false
    var branch: [WasmType] { opcode == 0x03 ? signature.parameters : signature.results }
}
func wasmNumericType(_ op: Int) -> (arity: Int,input: WasmType,output: WasmType)? {
    switch op {
    case 0x45: (1,.i32,.i32)
    case 0x46...0x4f: (2,.i32,.i32)
    case 0x50: (1,.i64,.i32)
    case 0x51...0x5a: (2,.i64,.i32)
    case 0x5b...0x60: (2,.f32,.i32)
    case 0x61...0x66: (2,.f64,.i32)
    case 0x67...0x69,0xc0...0xc1: (1,.i32,.i32)
    case 0x6a...0x78: (2,.i32,.i32)
    case 0x79...0x7b,0xc2...0xc4: (1,.i64,.i64)
    case 0x7c...0x8a: (2,.i64,.i64)
    case 0x8b...0x91: (1,.f32,.f32)
    case 0x92...0x98: (2,.f32,.f32)
    case 0x99...0x9f: (1,.f64,.f64)
    case 0xa0...0xa6: (2,.f64,.f64)
    case 0xa7: (1,.i64,.i32)
    case 0xa8...0xa9,0xbc,0xfc00...0xfc01: (1,.f32,.i32)
    case 0xaa...0xab,0xfc02...0xfc03: (1,.f64,.i32)
    case 0xac...0xad: (1,.i32,.i64)
    case 0xae...0xaf,0xfc04...0xfc05: (1,.f32,.i64)
    case 0xb0...0xb1,0xbd,0xfc06...0xfc07: (1,.f64,.i64)
    case 0xb2...0xb3,0xbe: (1,.i32,.f32)
    case 0xb4...0xb5: (1,.i64,.f32)
    case 0xb6: (1,.f64,.f32)
    case 0xb7...0xb8: (1,.i32,.f64)
    case 0xb9...0xba,0xbf: (1,.i64,.f64)
    case 0xbb: (1,.f32,.f64)
    default: nil
    }
}
func wasmMemoryType(_ op: Int) -> (type: WasmType,width: Int,signed: Bool)? {
    switch op {
    case 0x28,0x36: (.i32,4,false)
    case 0x29,0x37: (.i64,8,false)
    case 0x2a,0x38: (.f32,4,false)
    case 0x2b,0x39: (.f64,8,false)
    case 0x2c,0x2d,0x3a: (.i32,1,op==0x2c)
    case 0x2e,0x2f,0x3b: (.i32,2,op==0x2e)
    case 0x30,0x31,0x3c: (.i64,1,op==0x30)
    case 0x32,0x33,0x3d: (.i64,2,op==0x32)
    case 0x34,0x35,0x3e: (.i64,4,op==0x34)
    default: nil
    }
}

func decodeWasmCode(_ reader: inout WasmReader, module: WasmModuleData, signature: WasmSignature, locals: [WasmType]) throws -> [WasmOp] {
    let slots = signature.parameters+locals
    var code: [WasmOp] = [], stack: [WasmType?] = []
    var frames = [WasmValidationFrame(opcode:-1,start:-1,height:0,signature:WasmSignature(results:signature.results))]
    var initialized: Set<Int> = [], initializedHere: [Int] = []
    func restoreLocals(_ frame: WasmValidationFrame) {
        while initializedHere.count > frame.initializationHeight { initialized.remove(initializedHere.removeLast()) }
    }
    func parseError(_ message: String) -> WasmBinaryError {
        WasmBinaryError(position:reader.offset-reader.bytes.startIndex,reason:message,function:module.bodies.count,isValidation:false)
    }
    func pop(_ expected: WasmType? = nil, instruction: String? = nil) throws -> WasmType? {
        guard let frame = frames.last else { throw reader.error("unexpected end of function") }
        if stack.count == frame.height && frame.unreachable { return expected }
        guard stack.count > frame.height else {
            if let instruction { throw parseError("can't pop empty stack in " + instruction) }
            throw reader.error("stack underflow")
        }
        let type = stack.removeLast()
        if let expected, let type, !module.subtype(type,of:expected) { throw reader.error("operand type mismatch") }
        return type ?? expected
    }
    func popTypes(_ list: [WasmType]) throws { for t in list.reversed() { _ = try pop(t) } }
    func unreachable() {
        let i = frames.count-1
        stack.removeLast(stack.count-frames[i].height)
        frames[i].unreachable = true
    }
    func label(_ depth: Int) throws -> [WasmType] {
        guard depth < frames.count else { throw parseError("br / br_if's target " + String(depth) + " exceeds control stack size " + String(frames.count)) }
        return frames[frames.count-1-depth].branch
    }
    func index(_ n: Int, _ size: Int) throws -> Int {
        guard n < size else { throw reader.error("index outside its address space") }
        return n
    }
    func memoryArgument(_ op: inout WasmOp, width: Int) throws {
        let flags = try reader.index()
        guard flags < 128 else { throw reader.error("invalid memory flags") }
        if flags & 64 != 0 {
            guard module.features.multiMemory else { throw reader.error("multiple memories disabled") }
            op.memory = try reader.index()
        }
        _ = try index(op.memory,module.memories.count)
        op.a = flags & 63; op.b = try reader.index()
        guard op.a <= width.trailingZeroBitCount else { throw reader.error("invalid memory alignment") }
    }
    func tagSignature(_ index: Int) throws -> WasmSignature {
        guard module.tags.indices.contains(index), module.definitions.indices.contains(module.tags[index]) else { throw reader.error("invalid exception tag") }
        return try module.signature(module.tags[index])
    }
    func invalid(_ message: String) -> WasmBinaryError {
        WasmBinaryError(position:reader.offset,reason:message,function:module.bodies.count)
    }
    func checkBranch(_ depth: Int) throws {
        let types = try label(depth), frame = frames[frames.count-1-depth]
        let available = stack.count - frames[frames.count-1].height
        if available < types.count && !frames[frames.count-1].unreachable {
            let sig = frame.opcode == -1 ? signature : frame.signature
            let display = "(" + sig.parameters.map(\.binaryKind).joined(separator:", ") + ") -> [" + sig.results.map(\.binaryKind).joined(separator:", ") + "]"
            throw invalid((frame.opcode == -1 ? "branch out of function" : "branch to block") + " on expression stack of size " + String(available) + ", but block, " + display + " expects " + String(types.count) + " values")
        }
        try popTypes(types)
        stack += types.map(Optional.some)
    }
    func close(_ frame: WasmValidationFrame) throws {
        for expected in frame.signature.results.reversed() {
            if let type = try pop(), !module.subtype(type,of:expected) {
                throw invalid("control flow returns with unexpected type. " + type.diagnosticName(in:module) + " is not a " + expected.diagnosticName(in:module))
            }
        }
        guard stack.count == frame.height else { throw reader.error("unexpected values at end of block") }
    }
    while !frames.isEmpty {
        guard code.count < 1_000_000, frames.count <= 65536, stack.count <= 1_000_000 else { throw reader.error("function too large") }
        var opcode = Int(try reader.byte())
        if opcode == 0xfb {
            let sub = try reader.index()
            guard (0...30).contains(sub) else { throw reader.error("unsupported reference instruction") }
            opcode = 0xfb00 + sub
        } else if opcode == 0xfc {
            let sub = try reader.index()
            guard sub <= 17 || module.features.wideArithmetic && (19...22).contains(sub) else { throw reader.error("unsupported extended opcode") }
            opcode = 0xfc00+sub
        } else if opcode == 0xfd {
            let sub = try reader.index()
            guard module.features.simd, sub < 256 || module.features.relaxedSIMD, wasmVectorOpcode(sub) != nil else { throw reader.error("invalid SIMD opcode") }
            opcode = 0xfd0000+sub
        } else if opcode == 0xfe {
            let sub = try reader.index()
            guard WasmAtomic(sub) != nil else { throw reader.error("invalid atomic opcode") }
            opcode = 0xfe0000+sub
        }
        var op = WasmOp(opcode:opcode)
        if let numeric = wasmNumericType(opcode) {
            op.numericArity = UInt8(numeric.arity)
            for _ in 0..<numeric.arity { _ = try pop(numeric.input) }
            stack.append(numeric.output)
        } else if opcode >= 0xfe0000, let atomic = WasmAtomic(opcode-0xfe0000) {
            if atomic.action == .fence {
                guard try reader.byte() == 0 else { throw reader.error("invalid atomic fence flags") }
            } else {
                try memoryArgument(&op,width:atomic.width)
                guard op.a == atomic.width.trailingZeroBitCount else { throw reader.error("atomic alignment must be natural") }
            }
            try popTypes(atomic.signature.parameters)
            stack += atomic.signature.results.map(Optional.some)
        } else if opcode >= 0xfd0000, let d = wasmVectorOpcode(opcode-0xfd0000) {
            let sub = opcode-0xfd0000
            if let width = d.memoryWidth { try memoryArgument(&op,width:width) }
            if (0x54...0x5b).contains(sub), let w = d.memoryWidth {
                let lane = Int(try reader.byte())
                guard lane < 16/w else { throw reader.error("invalid lane index") }
                op.labels = [lane]
            } else if d.action == .extractLane || d.action == .replaceLane {
                op.a = Int(try reader.byte())
                guard op.a < 16/d.width else { throw reader.error("invalid lane index") }
            } else if d.action == .const { op.bits = try reader.fixed(8); op.high = try reader.fixed(8) }
            else if d.action == .shuffle {
                op.labels = try reader.take(16).map(Int.init)
                guard op.labels.allSatisfy({ $0 < 32 }) else { throw reader.error("invalid shuffle index") }
            }
            let signature = d.signature
            try popTypes(signature.parameters); stack += signature.results.map(Optional.some)
        } else if (0xfc13...0xfc16).contains(opcode) {
            try popTypes(Array(repeating:.i64,count:opcode <= 0xfc14 ? 4 : 2))
            stack += [.i64,.i64]
        } else if let memory = wasmMemoryType(opcode) {
            op.memoryAccess = (memory.width, memory.signed, memory.type == .i32)
            try memoryArgument(&op,width:memory.width)
            if opcode >= 0x36 { _ = try pop(memory.type) }
            _ = try pop(.i32)
            if opcode < 0x36 { stack.append(memory.type) }
        } else {
            switch opcode {
            case 0x00: unreachable()
            case 0x01: break
            case 0x02...0x04,0x06,0x1f:
                let start = reader.offset, t = try reader.byte()
                if t == 0x40 { op.signature = WasmSignature() }
                else if t == 0x63 || t == 0x64 || WasmType(byte:t) != nil {
                    reader.offset = start
                    op.signature = try WasmSignature(results:[reader.type()])
                }
                else {
                    reader.offset = start
                    let n = Int64(bitPattern:try reader.leb(33,signed:true))
                    guard n >= 0, n < module.definitions.count else { throw reader.error("invalid block type") }
                    op.signature = try module.signature(Int(n))
                }
                if opcode == 0x1f {
                    for _ in 0..<(try reader.count()) {
                        let kind = try reader.byte()
                        guard kind < 4 else { throw reader.error("invalid exception handler") }
                        let tag = try kind < 2 ? reader.index() : nil
                        var values: [WasmType] = try tag.map { try tagSignature($0).parameters } ?? []
                        if kind & 1 != 0 { values.append(.exnref) }
                        let depth = try reader.index()
                        guard try label(depth) == values else { throw reader.error("exception handler branch type mismatch") }
                        op.handlers.append(WasmHandler(tag:tag,destination:depth,reference:kind & 1 != 0))
                    }
                }
                if opcode == 0x04 { _ = try pop(.i32) }
                try popTypes(op.signature.parameters)
                frames.append(WasmValidationFrame(opcode:opcode,start:code.count,height:stack.count,signature:op.signature,initializationHeight:initializedHere.count))
                stack.append(contentsOf:op.signature.parameters.map(Optional.some))
            case 0x05:
                let i = frames.count-1, f = frames[i]
                guard f.opcode == 0x04, !f.sawElse else { throw reader.error("unexpected else") }
                try close(f); restoreLocals(f)
                code[f.start].alternate = code.count
                frames[i].sawElse = true; frames[i].unreachable = false
                stack.append(contentsOf:f.signature.parameters.map(Optional.some))
            case 0x07,0x19:
                let i = frames.count-1, f = frames[i]
                guard f.opcode == 0x06, !f.sawCatchAll else { throw reader.error("unexpected catch") }
                try close(f); restoreLocals(f)
                let tag = try opcode == 0x07 ? reader.index() : nil
                if let tag { stack.append(contentsOf:try tagSignature(tag).parameters.map(Optional.some)) }
                code[f.start].handlers.append(WasmHandler(tag:tag,destination:code.count))
                frames[i].sawElse = true; frames[i].sawCatchAll = tag == nil; frames[i].unreachable = false
            case 0x08:
                op.a = try reader.index()
                try popTypes(tagSignature(op.a).parameters)
                unreachable()
            case 0x09:
                op.a = try reader.index()
                guard op.a < frames.count else { throw reader.error("invalid rethrow depth") }
                let f = frames[frames.count-1-op.a]
                guard f.opcode == 6 && f.sawElse else { throw reader.error("rethrow outside a catch") }
                unreachable()
            case 0x0a: _ = try pop(.exnref); unreachable()
            case 0x18:
                let f = frames[frames.count-1]
                guard f.opcode == 6 && !f.sawElse else { throw reader.error("delegate outside try") }
                op.a = try reader.index()
                guard op.a < frames.count-1 else { throw reader.error("invalid delegate depth") }
                let target = frames[frames.count-2-op.a]
                guard target.opcode == 6 || target.opcode == -1 else { throw reader.error("invalid delegate target") }
                try close(f); restoreLocals(f); frames.removeLast()
                code[f.start].delegate = op.a; code[f.start].end = code.count
                stack.append(contentsOf:f.signature.results.map(Optional.some))
            case 0x0b:
                let f = frames[frames.count-1]
                if f.opcode == 0x04 && !f.sawElse && f.signature.parameters != f.signature.results { throw reader.error("invalid implicit else type") }
                try close(f); restoreLocals(f); frames.removeLast()
                if f.start >= 0 {
                    code[f.start].end = code.count
                    let alternate = code[f.start].alternate
                    if alternate >= 0 { code[alternate].end = code.count }
                }
                stack.append(contentsOf:f.signature.results.map(Optional.some))
            case 0x0c,0x0d:
                op.a = try reader.index()
                if opcode == 0x0d { _ = try pop(.i32) }
                try checkBranch(op.a)
                if opcode == 0x0c { unreachable() }
            case 0x0e:
                let n = try reader.count()
                op.labels = try (0..<n).map { _ in try reader.index() }
                op.a = try reader.index()
                let target = try label(op.a)
                for i in op.labels where try label(i) != target { throw reader.error("branch table type mismatch") }
                _ = try pop(.i32); try popTypes(target); unreachable()
            case 0x0f: try popTypes(signature.results); unreachable()
            case 0x10...0x15:
                guard ![0x12,0x13,0x15].contains(opcode) || module.features.tailCalls else { throw reader.error("tail calls disabled") }
                let indirect = opcode & 1 != 0
                let i = try reader.index()
                if opcode >= 0x14 {
                    op.a = try index(i,module.definitions.count)
                    op.functionType = i
                    guard case .function = module.definitions[i].body else {
                        throw invalid("invalid type index (not a function signature) for call_ref, got " + String(i))
                    }
                    let expected = WasmType.ref(.defined(i),nullable:true)
                    if let type = try pop(), !module.subtype(type,of:expected) {
                        throw invalid("invalid type for call_ref value, expected " + expected.diagnosticName(in:module) + " got " + type.diagnosticName(in:module))
                    }
                    op.signature = try module.signature(i)
                } else if indirect {
                    op.functionType = i
                    op.a = try index(i,module.definitions.count)
                    op.b = try index(reader.index(),module.tables.count)
                    guard module.subtype(module.tables[op.b].element,of:.funcref) else { throw reader.error("indirect call requires a function table") }
                    _ = try pop(.i32)
                    op.signature = try module.signature(i)
                } else {
                    op.a = try index(i,module.functions.count)
                    let t = try index(module.functions[i],module.definitions.count)
                    op.functionType = t
                    op.signature = try module.signature(t)
                }
                let call = opcode >= 0x14 ? "call_ref" : indirect ? "call_indirect" : "call"
                for expected in op.signature.parameters.reversed() {
                    if let actual = try pop(instruction:call), !module.subtype(actual,of:expected) {
                        throw invalid("argument type mismatch in " + call + ", got " + actual.diagnosticName(in:module) + ", expected " + expected.diagnosticName(in:module))
                    }
                }
                if [0x12,0x13,0x15].contains(opcode) {
                    guard op.signature.results.count == signature.results.count, zip(op.signature.results,signature.results).allSatisfy({module.subtype($0,of:$1)}) else { throw reader.error("invalid tail call result") }
                    unreachable()
                } else { stack.append(contentsOf:op.signature.results.map(Optional.some)) }
            case 0x1a: _ = try pop()
            case 0x1b,0x1c:
                var expected: WasmType?
                if opcode == 0x1c {
                    guard try reader.count()==1 else { throw reader.error("invalid select type") }
                    expected = try reader.type()
                }
                _ = try pop(.i32)
                let a = try pop(expected), b = try pop(expected ?? a)
                guard expected != nil || (a ?? b)?.reference != true else { throw reader.error("untyped select with references") }
                stack.append(expected ?? a ?? b)
            case 0x20...0x22:
                op.a = try index(reader.index(),slots.count)
                let type = slots[op.a]
                if opcode != 0x20 {
                    if let value = try pop(), !module.subtype(value,of:type) {
                        throw invalid("set_local to type " + value.diagnosticName(in:module) + " expected " + type.diagnosticName(in:module))
                    }
                    if !type.defaultable && op.a >= signature.parameters.count && initialized.insert(op.a).inserted { initializedHere.append(op.a) }
                } else if !type.defaultable && op.a >= signature.parameters.count && !initialized.contains(op.a) {
                    throw WasmBinaryError(position:reader.offset,reason:"non-defaultable function local " + String(op.a) + " is accessed before initialization",function:module.bodies.count)
                }
                if opcode != 0x21 { stack.append(slots[op.a]) }
            case 0x23,0x24:
                op.a = try index(reader.index(),module.globals.count)
                let g = module.globals[op.a]
                if opcode == 0x23 { stack.append(g.type) }
                else {
                    guard g.mutable else { throw reader.error("immutable global") }
                    _ = try pop(g.type)
                }
            case 0x25,0x26:
                op.a = try index(reader.index(),module.tables.count)
                let type = module.tables[op.a].element
                if opcode == 0x26 { _ = try pop(type) }
                _ = try pop(.i32)
                if opcode == 0x25 { stack.append(type) }
            case 0x3f,0x40:
                op.a = try index(reader.index(),module.memories.count)
                if opcode == 0x40 { _ = try pop(.i32) }
                stack.append(.i32)
            case 0x41: op.bits = try reader.leb(32,signed:true) & 0xffff_ffff; stack.append(.i32)
            case 0x42: op.bits = try reader.leb(64,signed:true); stack.append(.i64)
            case 0x43: op.bits = try reader.fixed(4); stack.append(.f32)
            case 0x44: op.bits = try reader.fixed(8); stack.append(.f64)
            case 0xd0:
                stack.append(try .ref(reader.heapType(),nullable:true))
            case 0xd1:
                guard try pop()?.reference != false else { throw reader.error("expected reference") }
                stack.append(.i32)
            case 0xd2:
                op.a = try index(reader.index(),module.functions.count)
                if !frames[frames.count-1].unreachable && !module.declaredFunctions.contains(op.a) {
                    throw invalid("ref.func index " + String(op.a) + " isn't declared")
                }
                stack.append(.ref(.defined(module.functions[op.a]),nullable:false))
            case 0xd4:
                let type = try pop()
                guard type?.reference != false else { throw reader.error("expected reference") }
                stack.append(type?.nonNullable)
            case 0xd5,0xd6:
                op.a = try reader.index()
                let name = opcode == 0xd5 ? "br_on_null" : "br_on_non_null"
                let target = try label(op.a), value = try pop(instruction:name)
                if let value, !value.reference { throw invalid(name + " ref to type " + value.diagnosticName(in:module) + " expected a reference type") }
                if opcode == 0xd5 {
                    try checkBranch(op.a); stack.append(value?.nonNullable)
                } else {
                    guard let last = target.last, last.reference, value.map({module.subtype($0.nonNullable,of:last)}) != false
                    else { throw reader.error("branch does not accept the reference") }
                    let rest = Array(target.dropLast()); try popTypes(rest); stack += rest.map(Optional.some)
                }
            case 0xfb00...0xfb05:
                op.a = try reader.index()
                let fields = try module.structFields(op.a), ref = WasmType.ref(.defined(op.a),nullable:true)
                if opcode == 0xfb00 || opcode == 0xfb01 {
                    if opcode == 0xfb00 { for f in fields.reversed() { _ = try pop(f.storage.unpacked) } }
                    else if fields.contains(where:{!$0.storage.unpacked.defaultable}) { throw invalid("struct field is not defaultable") }
                    stack.append(ref.nonNullable)
                } else {
                    op.b = try index(reader.index(),fields.count)
                    let field = fields[op.b]
                    if opcode == 0xfb05 {
                        guard field.mutable else { throw invalid("struct field is immutable") }
                        _ = try pop(field.storage.unpacked); _ = try pop(ref)
                    } else {
                        guard field.storage.packed == (opcode != 0xfb02) else { throw invalid("incompatible packed struct field access") }
                        _ = try pop(ref); stack.append(field.storage.unpacked)
                    }
                }
            case 0xfb0f:
                _ = try pop(.ref(.array,nullable:true)); stack.append(.i32)
            case 0xfb06...0xfb0e,0xfb10...0xfb13:
                op.a = try reader.index()
                let field = try module.arrayField(op.a), item = field.storage.unpacked
                let ref = WasmType.ref(.defined(op.a),nullable:true)
                switch opcode {
                case 0xfb06:
                    try popTypes([item,.i32]); stack.append(ref.nonNullable)
                case 0xfb07:
                    guard item.defaultable else { throw invalid("array element is not defaultable") }
                    _ = try pop(.i32); stack.append(ref.nonNullable)
                case 0xfb08:
                    op.b = try reader.index()
                    guard op.b <= 10_000 else { throw invalid("array_new_fixed can take at most 10000 operands. Got " + String(op.b)) }
                    for _ in 0..<op.b { _ = try pop(item) }
                    stack.append(ref.nonNullable)
                case 0xfb09,0xfb0a,0xfb12,0xfb13:
                    let data = opcode == 0xfb09 || opcode == 0xfb12
                    op.b = try reader.index()
                    if data {
                        guard !item.reference, op.b < (module.dataCount ?? 0) else { throw invalid("invalid array data segment") }
                    } else {
                        guard module.elements.indices.contains(op.b), module.subtype(module.elements[op.b].type,of:item) else { throw invalid("invalid array element segment") }
                    }
                    if opcode <= 0xfb0a { try popTypes([.i32,.i32]); stack.append(ref.nonNullable) }
                    else {
                        guard field.mutable else { throw invalid("array element is immutable") }
                        try popTypes([ref,.i32,.i32,.i32])
                    }
                case 0xfb0b...0xfb0d:
                    guard field.storage.packed == (opcode != 0xfb0b) else { throw invalid("incompatible packed array access") }
                    try popTypes([ref,.i32]); stack.append(item)
                case 0xfb0e,0xfb10:
                    let name = opcode == 0xfb0e ? "array.set" : "array.fill"
                    guard field.mutable else { throw invalid(name + " index " + String(op.a) + " does not reference a mutable array definition") }
                    var operands: [(String, WasmType)] = [("arrayref",ref), (opcode == 0xfb0e ? "index" : "offset",.i32), ("value",item)]
                    if opcode == 0xfb10 { operands.append(("size",.i32)) }
                    let actual = try operands.map { _ in try pop(instruction:name) }.reversed()
                    for ((operand, expected), value) in zip(operands,actual) {
                        if let value, !module.subtype(value,of:expected) {
                            throw invalid(name + " " + operand + " to type " + value.diagnosticName(in:module) + " expected " + expected.diagnosticName(in:module))
                        }
                    }
                default:
                    op.b = try reader.index()
                    let source = try module.arrayField(op.b)
                    guard field.mutable else { throw invalid("array.copy index " + String(op.a) + " does not reference a mutable array definition") }
                    let compatible = field.storage.packed || source.storage.packed ? field.storage == source.storage : module.subtype(source.storage.unpacked,of:item)
                    guard compatible else { throw invalid("array.copy src index " + String(op.b) + " does not reference a subtype of dst index " + String(op.a)) }
                    try popTypes([ref,.i32,.ref(.defined(op.b),nullable:true),.i32,.i32])
                }
            case 0xd3:
                let right = try pop(instruction:"ref.eq"), left = try pop(instruction:"ref.eq")
                for (index, operand) in [right,left].enumerated() {
                    if let operand, !module.subtype(operand,of:.ref(.equality,nullable:true)) {
                        throw invalid("ref.eq ref" + String(index) + " to type " + operand.binaryKind + " expected Eqref")
                    }
                }
                stack.append(.i32)
            case 0xfb1a,0xfb1b:
                let external = opcode == 0xfb1b
                let source = try pop(.ref(external ? .any : .external,nullable:true))
                let nullable: Bool
                if case .ref(_,let allowsNull) = source { nullable = allowsNull } else { nullable = false }
                stack.append(.ref(external ? .external : .any,nullable:nullable))
            case 0xfb1c:
                if let input = try pop(), input != .i32 { throw invalid("ref.i31 value to type " + input.binaryKind + " expected I32") }
                stack.append(.ref(.i31,nullable:false))
            case 0xfb1d,0xfb1e:
                let name = opcode == 0xfb1d ? "i31.get_s" : "i31.get_u"
                if let type = try pop(instruction:name), !module.subtype(type,of:.ref(.i31,nullable:true)) {
                    throw invalid(name + " ref to type " + type.diagnosticName(in:module) + " expected I31ref")
                }
                stack.append(.i32)
            case 0xfb18,0xfb19:
                let flags = try reader.byte()
                guard flags < 4 else { throw invalid("invalid branch cast flags") }
                op.a = try reader.index()
                _ = try label(op.a)
                let sourceHeap = try reader.heapType(), targetHeap = try reader.heapType()
                let source = WasmType.ref(sourceHeap,nullable:flags & 1 != 0)
                let target = WasmType.ref(targetHeap,nullable:flags & 2 != 0)
                guard module.subtype(target,of:source) else { throw invalid("branch cast target is not a subtype of its source") }
                _ = try pop(source)
                op.refType = target
                let difference = WasmType.ref(sourceHeap,nullable:flags & 3 == 1)
                stack.append(opcode == 0xfb18 ? target : difference)
                try checkBranch(op.a)
                _ = try pop()
                stack.append(opcode == 0xfb18 ? difference : target)
            case 0xfb14...0xfb17:
                let name = opcode <= 0xfb15 ? "ref.test" : "ref.cast"
                guard let heap = try? reader.heapType() else { throw parseError("can't get heap type for " + name) }
                let target = WasmType.ref(heap,nullable:opcode & 1 != 0)
                if let source = try pop(), module.heapTop(source) != module.heapTop(target) { throw invalid("incompatible heap types for reference cast") }
                op.refType = target
                stack.append(opcode <= 0xfb15 ? .i32 : target)
            case 0xfc08...0xfc11:
                op.a = try reader.index()
                switch opcode {
                case 0xfc08,0xfc09:
                    _ = try index(op.a,module.dataCount ?? 0)
                    if opcode == 0xfc08 { op.b = try index(reader.index(),module.memories.count); try popTypes([.i32,.i32,.i32]) }
                case 0xfc0a,0xfc0b:
                    _ = try index(op.a,module.memories.count)
                    if opcode == 0xfc0a { op.b = try index(reader.index(),module.memories.count) }
                    try popTypes([.i32,.i32,.i32])
                case 0xfc0c,0xfc0d:
                    _ = try index(op.a,module.elements.count)
                    if opcode == 0xfc0c {
                        op.b = try index(reader.index(),module.tables.count)
                        guard module.subtype(module.elements[op.a].type,of:module.tables[op.b].element) else { throw reader.error("table element type mismatch") }
                        try popTypes([.i32,.i32,.i32])
                    }
                default:
                    _ = try index(op.a,module.tables.count)
                    let t = module.tables[op.a].element
                    if opcode == 0xfc0e {
                        op.b = try index(reader.index(),module.tables.count)
                        guard t == module.tables[op.b].element else { throw reader.error("table copy type mismatch") }
                        try popTypes([.i32,.i32,.i32])
                    } else if opcode == 0xfc0f { try popTypes([t,.i32]); stack.append(.i32) }
                    else if opcode == 0xfc10 { stack.append(.i32) }
                    else { try popTypes([.i32,t,.i32]) }
                }
            default: throw reader.error("unsupported instruction " + String(opcode,radix:16))
            }
        }
        code.append(op)
    }
    for pc in code.indices where code[pc].opcode == 0x20 {
        if let pair = WasmScalarPair(code,at:pc) { code[pc].scalarPair = pair }
    }
    return code
}

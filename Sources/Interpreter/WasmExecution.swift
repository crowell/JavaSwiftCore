private struct WasmLabel {
    let opcode: Int, start: Int, end: Int, height: Int, branchArity: Int
    var caught: Value?
}

private final class WasmFrame {
    let instance: WasmInstance, code: [WasmOp], resultCount: Int
    var pc = 0
    var locals: [WasmValue], stack: [WasmValue] = []
    var labels: [WasmLabel]
    init(_ instance: WasmInstance, function: Int, arguments: [WasmValue]) throws {
        self.instance = instance
        let module = instance.module, body = module.bodies[function-module.importedFunctions]
        resultCount = try module.signature(module.functions[function]).results.count
        code = body.code
        locals = arguments + body.locals.map(WasmValue.zero)
        labels = [WasmLabel(opcode:-1,start:-1,end:body.code.count-1,height:0,branchArity:resultCount)]
    }
    func pop() throws -> WasmValue {
        guard let v = stack.popLast() else { throw InterpreterFault.invalidProgram }
        return v
    }
    func take(_ n: Int) throws -> [WasmValue] {
        guard n <= stack.count else { throw InterpreterFault.invalidProgram }
        let values = Array(stack.suffix(n))
        stack.removeLast(n)
        return values
    }
    func branch(_ depth: Int) throws {
        guard labels.indices.contains(depth) else { throw InterpreterFault.invalidProgram }
        let label = labels[labels.count-1-depth]
        let firstResult = stack.count - label.branchArity
        guard label.height <= firstResult else { throw InterpreterFault.invalidProgram }
        if label.height < firstResult {
            for result in 0..<label.branchArity {
                stack[label.height+result] = stack[firstResult+result]
            }
            stack.removeLast(firstResult-label.height)
        }
        labels.removeLast(depth)
        pc = label.opcode == 3 ? label.start+1 : label.end
    }
}

extension JavaScriptRealm {
    func wasmInvoke(_ function: WasmFunctionAddress, arguments: [Value]) throws -> Value {
        guard let instance = heap[function.instance].wasmInstance else { throw InterpreterFault.invalidProgram }
        let sig = try instance.module.signature(instance.module.functions[function.index])
        guard !sig.results.contains(.v128), !sig.results.contains(where: \.exceptionReference) else { throw typeError("WebAssembly function signature cannot be called from JavaScript") }
        let inputs = try sig.parameters.enumerated().map { i,type in
            try type.convert(i < arguments.count ? arguments[i] : .undefined,in:self,module:instance.module)
        }
        do {
            let results = try wasmRun(function,inputs)
            let values = zip(results,sig.results).map { $0.javascript($1) }
            if values.isEmpty { return .undefined }
            return values.count == 1 ? values[0] : makeArray(values)
        } catch let trap as WasmTrap { throw GuestThrow(value:newError("WebAssembly.RuntimeError",message:Units((trap.message+wasmCallSite).utf16))) }
    }

    private func wasmRun(_ entry: WasmFunctionAddress, _ inputs: [WasmValue]) throws -> [WasmValue] {
        var frames: [WasmFrame] = [], result: [WasmValue] = [], localCount = 0
        func deliver(_ values: [WasmValue]) {
            if let caller = frames.last { caller.stack.append(contentsOf:values) }
            else { result = values }
        }
        func removeFrame() {
            if let frame = frames.popLast() { localCount -= frame.locals.count }
        }
        func call(_ addr: WasmFunctionAddress, _ inputs: [WasmValue]) throws {
            guard let instance = heap[addr.instance].wasmInstance else { throw InterpreterFault.invalidProgram }
            let module = instance.module, index = addr.index
            if index < module.importedFunctions {
                let sig = try module.signature(module.functions[index])
                guard !sig.parameters.contains(.v128), !sig.parameters.contains(where: \.exceptionReference) else { throw typeError("WebAssembly function signature cannot call JavaScript") }
                let args = zip(inputs,sig.parameters).map { $0.javascript($1) }
                let value = try invokeCallback(instance.imports[index],receiver:.undefined,arguments:args)
                if sig.results.count <= 1 {
                    if let type = sig.results.first, !type.defaultable, value.same(.null) {
                        throw typeError("Host function incorrectly returned null for a nonnullable reference type")
                    }
                    deliver(try sig.results.map { try $0.convert(value,in:self,module:module) })
                } else {
                    let it = try iteration(value,keys:false)
                    var values: [Value] = []
                    while let v = try next(it) {
                        guard values.count < 1_000_000 else { throw Problem.limit("WebAssembly imported results") }
                        values.append(v)
                    }
                    guard values.count == sig.results.count else { throw typeError("Incorrect number of WebAssembly function results") }
                    deliver(try zip(values,sig.results).map { try $1.convert($0,in:self,module:module) })
                }
            } else {
                let size = module.bodies[index-module.importedFunctions].locals.count + inputs.count
                guard frames.count < 16_384, size <= 1_000_000-localCount else { throw rangeError("Maximum call stack size exceeded.") }
                localCount += size
                frames.append(try WasmFrame(instance,function:index,arguments:inputs))
            }
        }
        func handle(_ thrown: Value) throws {
            let payload = objectID(thrown).flatMap { heap[$0].wasmException }
            while let frame = frames.last {
                var i = frame.labels.count-1
                while i >= 0 {
                    let label = frame.labels[i]
                    guard (label.opcode == 6 || label.opcode == 0x1f) && label.caught == nil else { i -= 1; continue }
                    let op = frame.code[label.start]
                    if let skip = op.delegate { i -= skip+1; continue }
                    for h in op.handlers {
                        var args: [WasmValue] = []
                        if let index = h.tag {
                            let tag = frame.instance.tags[index]
                            if let payload {
                                guard payload.tag == tag else { continue }
                                args = payload.arguments
                            } else {
                                guard realmRecords.contains(where:{ $0.wasmJSTag == tag }) else { continue }
                                args = [.reference(thrown)]
                            }
                        }
                        guard label.height <= frame.stack.count else { throw InterpreterFault.invalidProgram }
                        frame.stack.removeLast(frame.stack.count-label.height)
                        frame.stack.append(contentsOf:args)
                        if h.reference { frame.stack.append(.exception(thrown)) }
                        frame.labels.removeLast(frame.labels.count-1-i)
                        if label.opcode == 0x1f {
                            frame.labels.removeLast()
                            try frame.branch(h.destination)
                        } else {
                            frame.labels[i].caught = thrown
                            frame.pc = h.destination+1
                        }
                        return
                    }
                    i -= 1
                }
                removeFrame()
            }
            throw GuestThrow(value:thrown)
        }
        try call(entry,inputs)
        var tick = 0
        while let frame = frames.last {
            if tick & 255 == 0 { try pollNativeTraversal() }
            tick &+= 1
            let pc = frame.pc
            guard frame.code.indices.contains(pc) else { throw InterpreterFault.invalidProgram }
            frame.pc += 1
            // Most instructions use only scalar fields. Copying the full op
            // here would retain its signature, labels and exception handlers.
            let code = frame.code[pc].opcode, arity = frame.code[pc].numericArity
            if arity != 0 {
                let b = arity == 2 ? try frame.pop().raw : 0
                guard let index = frame.stack.indices.last else { throw InterpreterFault.invalidProgram }
                frame.stack[index] = try .bits(wasmNumeric(code,frame.stack[index].raw,b))
                continue
            }
            switch code {
            case 0x0c:
                try frame.branch(frame.code[pc].a)
                continue
            case 0x0d:
                if try frame.pop().index != 0 { try frame.branch(frame.code[pc].a) }
                continue
            case 0x20:
                if let pair = frame.code[pc].scalarPair, (tick-1)&255 <= 256-pair.length {
                    let rhs: UInt64
                    switch pair.right {
                    case .local(let i): rhs = frame.locals[i].raw
                    case .constant(let n): rhs = n
                    }
                    let bits = try wasmNumeric(pair.operation,frame.locals[pair.left].raw,rhs)
                    frame.pc += pair.length-1
                    tick &+= pair.length-1
                    switch pair.destination {
                    case .stack: frame.stack.append(.bits(bits))
                    case .local(let i): frame.locals[i] = .bits(bits)
                    case .tee(let i): frame.locals[i] = .bits(bits); frame.stack.append(.bits(bits))
                    case .branch(let depth): if UInt32(truncatingIfNeeded:bits) != 0 { try frame.branch(depth) }
                    }
                } else { frame.stack.append(frame.locals[frame.code[pc].a]) }
                continue
            case 0x21:
                frame.locals[frame.code[pc].a] = try frame.pop()
                continue
            case 0x22:
                guard let value = frame.stack.last else { throw InterpreterFault.invalidProgram }
                frame.locals[frame.code[pc].a] = value
                continue
            case 0x41...0x44:
                frame.stack.append(.bits(frame.code[pc].bits))
                continue
            default: break
            }
            if let access = frame.code[pc].memoryAccess {
                guard let memory = heap.read(frame.instance.memories[frame.code[pc].memory], { $0.wasmMemory }) else { throw InterpreterFault.invalidProgram }
                let store = try memory.storage(self), value = code >= 0x36 ? try frame.pop().raw : 0
                let offset = try frame.pop().index + frame.code[pc].b
                _ = try wasmRange(offset,access.width,limit:store.count,message:"Out of bounds memory access")
                if code >= 0x36 { try store.write(value,at:offset,width:access.width,little:true) }
                else {
                    var bits = store.read(at:offset,width:access.width,little:true)
                    if access.signed {
                        let shift = 64-access.width*8
                        bits = UInt64(bitPattern:Int64(bitPattern:bits<<shift)>>shift)
                        if access.returnsI32 { bits &= 0xffff_ffff }
                    }
                    frame.stack.append(.bits(bits))
                }
                continue
            }
            let op = frame.code[pc], instance = frame.instance
            if code >= 0xfe0000, let atomic = WasmAtomic(code-0xfe0000) {
                if atomic.action == .fence { continue }
                guard let memory = heap[instance.memories[op.memory]].wasmMemory else { throw InterpreterFault.invalidProgram }
                let values = try frame.take(atomic.signature.parameters.count)
                if let result = try wasmAtomic(atomic,offset:op.b,inputs:values,store:memory.storage(self)) {
                    frame.stack.append(result)
                }
                continue
            }
            if code >= 0xfd0000, let descriptor = wasmVectorOpcode(code-0xfd0000) {
                let values = try frame.take(descriptor.signature.parameters.count)
                if descriptor.memoryWidth != nil {
                    guard let memory = heap[instance.memories[op.memory]].wasmMemory else { throw InterpreterFault.invalidProgram }
                    if let value = try wasmVectorMemory(op,descriptor:descriptor,args:values,store:memory.storage(self)) { frame.stack.append(value) }
                } else { frame.stack.append(try wasmVectorResult(op,descriptor:descriptor,args:values)) }
                continue
            }
            if (0xfc13...0xfc16).contains(code) {
                if code <= 0xfc14 {
                    let n = try frame.take(4), add = code == 0xfc13
                    let lo = add ? n[0].raw.addingReportingOverflow(n[2].raw) : n[0].raw.subtractingReportingOverflow(n[2].raw)
                    let hi = add ? n[1].raw &+ n[3].raw &+ (lo.overflow ? 1 : 0) : n[1].raw &- n[3].raw &- (lo.overflow ? 1 : 0)
                    frame.stack += [.bits(lo.partialValue),.bits(hi)]
                } else {
                    let b = try frame.pop().raw, a = try frame.pop().raw
                    if code == 0xfc15 {
                        let p = Int64(bitPattern:a).multipliedFullWidth(by:Int64(bitPattern:b))
                        frame.stack += [.bits(p.low),.bits(UInt64(bitPattern:p.high))]
                    } else {
                        let p = a.multipliedFullWidth(by:b)
                        frame.stack += [.bits(p.low),.bits(p.high)]
                    }
                }
                continue
            }
            switch code {
            case 0x00: throw WasmTrap("Unreachable code should not be executed")
            case 0x01: break
            case 0x02...0x04,0x06,0x1f:
                let condition = code == 4 ? try frame.pop().index != 0 : true
                let params = op.signature.parameters.count
                guard frame.stack.count >= params else { throw InterpreterFault.invalidProgram }
                frame.labels.append(WasmLabel(opcode:code,start:pc,end:op.end,height:frame.stack.count-params,
                                              branchArity:code == 3 ? params : op.signature.results.count))
                if !condition { frame.pc = op.alternate < 0 ? op.end : op.alternate+1 }
            case 0x05: frame.pc = op.end
            case 0x07,0x19:
                guard let label = frame.labels.last else { throw InterpreterFault.invalidProgram }
                frame.pc = label.end
            case 0x08:
                let tag = instance.tags[op.a]
                guard let types = heap[tag].wasmTag else { throw InterpreterFault.invalidProgram }
                let args = try frame.take(types.count)
                if realmRecords.contains(where:{ $0.wasmJSTag == tag }), let raw = args.first?.reference {
                    try handle(raw)
                } else {
                    let e = allocate(HeapObject(slots: .init(wasmException:WasmException(tag:tag,arguments:args)),prototype:prototypes["WebAssembly.Exception"]))
                    try handle(e)
                }
            case 0x09:
                guard op.a < frame.labels.count, let caught = frame.labels[frame.labels.count-1-op.a].caught else { throw InterpreterFault.invalidProgram }
                try handle(caught)
            case 0x0a:
                guard case .exception(let thrown) = try frame.pop() else { throw WasmTrap("null exception reference") }
                try handle(thrown)
            case 0x18: _ = frame.labels.popLast()
            case 0x0b:
                guard frame.labels.popLast() != nil else { throw InterpreterFault.invalidProgram }
                if frame.labels.isEmpty { let values = try frame.take(frame.resultCount); removeFrame(); deliver(values) }
            case 0x0e:
                let selector = try frame.pop().index
                try frame.branch(selector < op.labels.count ? op.labels[selector] : op.a)
            case 0x0f:
                let values = try frame.take(frame.resultCount)
                removeFrame(); deliver(values)
            case 0x10...0x15:
                let target: Value
                if code >= 0x14 {
                    let operand = try frame.pop()
                    guard !operand.isNull, let value = operand.reference else { throw WasmTrap("call_ref to a null reference") }
                    target = value
                } else if code & 1 != 0 {
                    let index = try frame.pop().index
                    guard let table = heap[instance.tables[op.b]].wasmTable, index < table.entries.count else { throw WasmTrap("Out of bounds call_indirect") }
                    target = table.entries[index]
                } else { target = instance.functions[op.a] }
                guard let addr = objectID(target).flatMap({heap[$0].wasmFunction}),
                      let owner = heap[addr.instance].wasmInstance,
                      owner.module.subtype(.ref(.defined(owner.module.functions[addr.index]),nullable:false),of:.ref(.defined(op.functionType),nullable:false),in:instance.module) else { throw WasmTrap("call_indirect signature mismatch") }
                let args = try frame.take(op.signature.parameters.count)
                if [0x12,0x13,0x15].contains(code) { removeFrame() }
                do { try call(addr,args) }
                catch let error as GuestThrow { try handle(error.value) }
                catch Problem.js(let name, let detail) { try handle(newError(name,detail:detail)) }
            case 0x1a: _ = try frame.pop()
            case 0x1b,0x1c:
                let cond = try frame.pop().index, second = try frame.pop(), first = try frame.pop()
                frame.stack.append(cond == 0 ? second : first)
            case 0x23,0x24:
                guard let g = heap[instance.globals[op.a]].wasmGlobal else { throw InterpreterFault.invalidProgram }
                if code == 0x23 { frame.stack.append(g.value) } else { g.value = try frame.pop() }
            case 0x25,0x26:
                guard let t = heap[instance.tables[op.a]].wasmTable else { throw InterpreterFault.invalidProgram }
                let value = code == 0x26 ? try frame.pop().reference : nil
                let index = try frame.pop().index
                guard index < t.entries.count else { throw WasmTrap("Out of bounds table access") }
                if let value { t.entries[index] = value } else { frame.stack.append(.reference(t.entries[index])) }
            case 0x3f,0x40:
                guard let m = heap[instance.memories[op.a]].wasmMemory else { throw InterpreterFault.invalidProgram }
                if code == 0x3f { frame.stack.append(try .bits(UInt64(m.storage(self).count/WasmMemory.pageSize))) }
                else {
                    let n = try m.grow(frame.pop().index,realm:self)
                    frame.stack.append(.bits(n.map(UInt64.init) ?? 0xffff_ffff))
                }
            case 0xd0: frame.stack.append(.reference(.null))
            case 0xd1: frame.stack.append(try .bits(frame.pop().isNull ? 1 : 0))
            case 0xd2: frame.stack.append(.reference(instance.functions[op.a]))
            case 0xd4:
                guard let value = frame.stack.last, !value.isNull else { throw WasmTrap("ref.as_non_null to a null reference") }
            case 0xd5,0xd6:
                let value = try frame.pop()
                if !value.isNull { frame.stack.append(value) }
                if (code == 0xd5) == value.isNull { try frame.branch(op.a) }
            case 0xfb00...0xfb13: try wasmAggregateInstruction(op,frame:frame)
            case 0xd3:
                let rhs = try frame.pop(), lhs = try frame.pop()
                guard let a = lhs.reference, let b = rhs.reference else { throw InterpreterFault.invalidProgram }
                frame.stack.append(.bits(a.same(b) ? 1 : 0))
            case 0xfb1a,0xfb1b:
                // Both heaps use guest Values. Crossing the boundary preserves
                // object identity, including external objects and negative zero.
                break
            case 0xfb1c: frame.stack.append(try .i31(frame.pop().raw))
            case 0xfb1d,0xfb1e:
                let input = try frame.pop()
                if input.isNull { throw WasmTrap("i31.get_<sx> to a null reference") }
                guard let value = input.reference?.wasmI31 else { throw InterpreterFault.invalidProgram }
                let bits = UInt32(bitPattern:value)
                frame.stack.append(.bits(UInt64(code == 0xfb1d ? bits : bits & 0x7fff_ffff)))
            case 0xfb14...0xfb19:
                let value = try frame.pop(), matches: Bool
                guard let target = op.refType, case .ref(let type,let nullable) = target else { throw InterpreterFault.invalidProgram }
                if value.isNull { matches = nullable }
                else if type == .exception, case .exception = value { matches = true }
                else { matches = value.reference.map { wasmMatches($0,heapType:type,module:instance.module) } ?? false }
                if code <= 0xfb15 { frame.stack.append(.bits(matches ? 1 : 0)) }
                else if code == 0xfb18 || code == 0xfb19 {
                    frame.stack.append(value)
                    if (code == 0xfb18) == matches { try frame.branch(op.a) }
                } else {
                    guard matches else {
                        if value.isNull, case .defined = type { throw WasmTrap("access to a null reference") }
                        throw WasmTrap("ref.cast failed to cast reference to target heap type")
                    }
                    frame.stack.append(value)
                }
            case 0xfc08...0xfc11: try wasmBulk(op,frame:frame)
            default: throw InterpreterFault.invalidProgram
            }
        }
        return result
    }

    private func wasmAggregateInstruction(_ op: WasmOp, frame: WasmFrame) throws {
        let code = op.opcode, instance = frame.instance, module = instance.module
        func target(_ message: String = "access to a null reference") throws -> WasmAggregate {
            let ref = try frame.pop()
            if ref.isNull { throw WasmTrap(message) }
            guard let object = ref.reference.flatMap(objectID), let value = heap[object].wasmAggregate else { throw InterpreterFault.invalidProgram }
            return value
        }
        if code <= 0xfb05 {
            let fields = try module.structFields(op.a)
            if code == 0xfb00 || code == 0xfb01 {
                let values = try code == 0xfb00 ? zip(fields,frame.take(fields.count)).map { $0.storage.store($1) } : fields.map { .zero($0.storage.unpacked) }
                frame.stack.append(.reference(wasmGCObject(WasmAggregate(structure:values,module:module,type:op.a))))
            } else if code == 0xfb05 {
                let value = try frame.pop()
                try target().setField(op.b,fields[op.b].storage.store(value))
            } else { frame.stack.append(try fields[op.b].storage.load(target().field(op.b),signed:code == 0xfb03)) }
            return
        }
        if code == 0xfb0f { frame.stack.append(try .bits(UInt64(target().count))); return }
        let storage = try module.arrayField(op.a).storage
        switch code {
        case 0xfb06...0xfb0a:
            let count = try code == 0xfb08 ? op.b : frame.pop().index
            let initial = try code == 0xfb06 ? frame.pop() : WasmValue.zero(storage.unpacked)
            let array = try WasmAggregate(array:count,initial:initial,element:storage,module:module,type:op.a)
            if code == 0xfb08 {
                for (i,v) in try frame.take(count).enumerated() { array.setElement(i,storage.store(v)) }
            } else if code == 0xfb09 || code == 0xfb0a {
                let offset = try frame.pop().index
                try initializeWasmArray(array,range:0..<count,from:offset,segment:op.b,data:code == 0xfb09,storage:storage,instance:instance,
                                        error:code == 0xfb09 ? "Out of bounds or failed to allocate in array.new_data" : "Out of bounds or failed to allocate in array.new_elem")
            }
            frame.stack.append(.reference(wasmGCObject(array)))
        case 0xfb0b...0xfb0d:
            let i = try frame.pop().index, array = try target()
            guard i < array.count else { throw WasmTrap("Out of bounds array.get") }
            frame.stack.append(storage.load(array.element(i),signed:code == 0xfb0c))
        case 0xfb0e:
            let v = try frame.pop(), i = try frame.pop().index, array = try target()
            guard i < array.count else { throw WasmTrap("Out of bounds array.set") }
            array.setElement(i,storage.store(v))
        case 0xfb10:
            let count = try frame.pop().index, v = try frame.pop(), start = try frame.pop().index
            let array = try target("array.fill to a null reference")
            try array.fill(wasmRange(start,count,limit:array.count,message:"Out of bounds array.fill"),with:storage.store(v))
        case 0xfb11:
            let count = try frame.pop().index, src = try frame.pop().index, source = try target("array.copy to a null reference")
            let dst = try frame.pop().index, destination = try target("array.copy to a null reference")
            _ = try wasmRange(src,count,limit:source.count,message:"Out of bounds array.copy")
            _ = try wasmRange(dst,count,limit:destination.count,message:"Out of bounds array.copy")
            if source === destination && dst == src { return }
            if source === destination && dst > src {
                for i in (0..<count).reversed() { destination.setElement(dst+i,source.element(src+i)) }
            } else { for i in 0..<count { destination.setElement(dst+i,source.element(src+i)) } }
        default:
            let count = try frame.pop().index, src = try frame.pop().index, dst = try frame.pop().index, data = code == 0xfb12
            let opname = data ? "array.init_data" : "array.init_elem", error = "Out of bounds " + opname
            let array = try target(opname + " to a null reference"), range = try wasmRange(dst,count,limit:array.count,message:error)
            try initializeWasmArray(array,range:range,from:src,segment:op.b,data:data,storage:storage,instance:instance,error:error)
        }
    }

    private func initializeWasmArray(_ array: WasmAggregate, range: Range<Int>, from offset: Int, segment: Int, data: Bool,
                                     storage: WasmFieldStorage, instance: WasmInstance, error: String) throws {
        if !data {
            let values = instance.elements[segment]
            _ = try wasmRange(offset,range.count,limit:values.count,message:error)
            for (i,j) in range.enumerated() { array.setElement(j,.reference(values[offset+i])) }
            return
        }
        let bytes = instance.data[segment], width = storage.byteWidth
        _ = try wasmRange(offset,range.count*width,limit:bytes.count,message:error)
        var cursor = bytes.startIndex+offset
        func read(_ n: Int) -> UInt64 {
            var bits: UInt64 = 0
            for i in 0..<n { bits |= UInt64(bytes[cursor]) << (8*i); cursor += 1 }
            return bits
        }
        for i in range {
            if width == 16 { array.setElement(i,.vector(WasmVector(low:read(8),high:read(8)))) }
            else { array.setElement(i,.bits(read(width))) }
        }
    }

    private func wasmBulk(_ op: WasmOp, frame: WasmFrame) throws {
        let instance = frame.instance, oob = "Out of bounds memory access", tableOOB = "Out of bounds table access"
        func memory(_ i: Int) throws -> ByteStore {
            guard let memory = heap[instance.memories[i]].wasmMemory else { throw InterpreterFault.invalidProgram }
            return try memory.storage(self)
        }
        func table(_ i: Int) throws -> WasmTable {
            guard let t = heap[instance.tables[i]].wasmTable else { throw InterpreterFault.invalidProgram }
            return t
        }
        switch op.opcode {
        case 0xfc09: instance.data[op.a] = []
        case 0xfc0d: instance.elements[op.a] = []
        case 0xfc0f:
            let n = try frame.pop().index
            guard let v = try frame.pop().reference else { throw InterpreterFault.invalidProgram }
            let old = try table(op.a).grow(n,filling:v)
            frame.stack.append(.bits(old.map(UInt64.init) ?? 0xffff_ffff))
        case 0xfc10: frame.stack.append(try .bits(UInt64(table(op.a).entries.count)))
        default:
            let n = try frame.pop().index, src = try frame.pop(), dst = try frame.pop().index
            switch op.opcode {
            case 0xfc08:
                let store = try memory(op.b), data = instance.data[op.a]
                let source = try wasmRange(src.index,n,limit:data.count,message:oob)
                let target = try wasmRange(dst,n,limit:store.count,message:oob)
                try store.replace(target,with:Array(data[data.startIndex+source.lowerBound..<data.startIndex+source.upperBound]))
            case 0xfc0a:
                let a = try memory(op.a), b = try memory(op.b)
                let source = try wasmRange(src.index,n,limit:b.count,message:oob)
                _ = try wasmRange(dst,n,limit:a.count,message:oob)
                try a.copy(from:b,range:source,to:dst)
            case 0xfc0b:
                let store = try memory(op.a), target = try wasmRange(dst,n,limit:store.count,message:oob)
                let byte = UInt8(truncatingIfNeeded:src.raw)
                if byte == 0 { try store.clear(target) }
                else {
                    var i = dst
                    while i < target.upperBound {
                        try pollNativeTraversal()
                        let end = min(i+65536,target.upperBound)
                        try store.replace(i..<end,with:Array(repeating:byte,count:end-i)); i = end
                    }
                }
            case 0xfc0c,0xfc0e:
                let values = try op.opcode == 0xfc0c ? instance.elements[op.a] : table(op.b).entries
                let target = try table(op.opcode == 0xfc0c ? op.b : op.a)
                let sr = try wasmRange(src.index,n,limit:values.count,message:tableOOB)
                let dr = try wasmRange(dst,n,limit:target.entries.count,message:tableOOB)
                target.entries.replaceSubrange(dr,with:values[sr])
            case 0xfc11:
                let t = try table(op.a), r = try wasmRange(dst,n,limit:t.entries.count,message:tableOOB)
                guard let v = src.reference else { throw InterpreterFault.invalidProgram }
                for i in r { t.entries[i] = v }
            default: throw InterpreterFault.invalidProgram
            }
        }
    }
}

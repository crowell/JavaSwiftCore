// Register bytecode for ordinary synchronous guest functions. The compiler
// records the VM operand layout at each reachable instruction. A failed
// guard can reconstruct the activation at that exact instruction.
final class RegisterFunction {
    // Ordinary bytecode supplies an array. Nested register calls read their
    // inputs in place until control returns to the suspended caller.
    enum Arguments {
        case values([Value])
        case registers(RegisterBank, start: Int, count: Int)

        var count: Int {
            switch self {
            case .values(let array): array.count
            case .registers(_,_,let count): count
            }
        }

        subscript(_ index: Int) -> Value {
            switch self {
            case .values(let array): array[index]
            case .registers(let file,let start,_): file[start+index]!
            }
        }
    }
    // The register interpreter never enters guest code at a failed guard.
    // Keep every already executed caller prefix until the ordinary VM owns
    // the chain. A getter is speculative and can only return a value.
    final class PendingChild {
        let closure: Closure
        let state: Suspension
        let cost: Int
        init(_ closure: Closure, _ state: Suspension, _ cost: Int) {
            self.closure = closure
            self.state = state
            self.cost = cost
        }
    }

    // Allocate a continuation only on a VM exit. It owns the live
    // register window between exits and is reused by the same activation.
    final class Suspension {
        fileprivate var registers: [Value?] = []
        fileprivate(set) var pc = 0, resumePC = -1
        fileprivate var prefix = 0
        fileprivate(set) var completion = Value.undefined
        fileprivate var localsChanged = false
        fileprivate var hasResult = false
        let program: RegisterFunction
        var child: PendingChild?
        fileprivate(set) var iterator: Iteration?

        fileprivate init(_ program: RegisterFunction) { self.program = program }

        // A normal return replaces the callee at the base of its argument
        // window. A VM fallback must also see the value in that position.
        func acceptReturn(_ value: Value) -> Bool {
            guard canPassCall, !hasResult else { return false }
            registers[program.words[pc]!.a] = value
            hasResult = true
            return true
        }

        // The register file already contains the live operands. Rebuild each
        // VM operand once, at the point where its real lexical parent exists.
        func install(in environment: ScopeHandle, scope: inout Scope, stack: inout [Operand], enteringChild: Bool) {
            if localsChanged {
                scope.layoutWatch?.invalidate()
                scope.values.restoreRegisterLocals((0..<program.locals).map { registers[$0] })
            }
            stack.removeAll(keepingCapacity:true)
            let count = program.code[pc]!.stack.count
            if iterator != nil {
                // Hand an open loop back to ordinary dispatch, including its
                // close handler. An installed child already consumed its call.
                appendOperands(0..<(enteringChild ? prefix : count),environment:environment,to:&stack)
            } else if !canPassCall {
                appendOperands(prefix..<count,environment:environment,to:&stack)
            }
        }

        // If a poll, an exception, or a guard sends control back to ordinary
        // dispatch, reconstitute precisely the live stack below the result.
        func restorePrefix(in environment: ScopeHandle, stack: inout [Operand]) {
            if hasResult { stack.append(.value(registers[program.words[pc]!.a]!)) }
            guard prefix > 0 else { return }
            var full: [Operand] = []
            full.reserveCapacity(prefix+stack.count)
            appendOperands(0..<prefix,environment:environment,to:&full)
            full.append(contentsOf:stack)
            stack = full
        }

        var canPassCall: Bool { resumePC >= 0 && program.code[pc]!.argumentCount != nil }

        func pendingArguments() -> (target: Value,receiver: Value,arguments: [Value])? {
            guard let count = program.code[pc]!.argumentCount else { return nil }
            return callArguments(count)
        }

        func callArguments(_ count: Int) -> (target: Value,receiver: Value,arguments: [Value])? {
            guard canPassCall, program.code[pc]!.argumentCount == count else { return nil }
            let target = program.words[pc]!.a
            var args: [Value] = []
            args.reserveCapacity(count)
            for i in 0..<count { args.append(registers[target+2+i]!) }
            return (registers[target]!,registers[target+1]!,args)
        }

        func visitLiveOperands(beforeCall: Bool, _ visit: (Value) -> Void) {
            if hasResult { visit(registers[program.words[pc]!.a]!) }
            let kinds = program.code[pc]!.stack
            var pos = program.locals
            for kind in kinds.prefix(beforeCall ? kinds.count : prefix) {
                defer { pos += kind.width }
                switch kind {
                case .iterator: break // Installed directly on the ordinary stack.
                case .value, .pattern: visit(registers[pos]!)
                case .method, .property: visit(registers[pos]!); visit(registers[pos+1]!)
                case .callback: preconditionFailure("Cannot suspend a borrowed callback")
                case .reference: break // The frame already roots its scope.
                }
            }
        }

        private func appendOperands(_ range: Range<Int>, environment: ScopeHandle, to stack: inout [Operand]) {
            let kinds = program.code[pc]!.stack
            var pos = program.locals + kinds.prefix(range.lowerBound).reduce(0) { $0 + $1.width }
            for kind in kinds[range] {
                defer { pos += kind.width }
                switch kind {
                case .iterator: stack.append(.iterator(iterator!))
                case .value: stack.append(.value(registers[pos]!))
                case .property(let pc):
                    stack.append(.property(registers[pos]!,registers[pos+1]!,program.sources[pc]))
                case .method: stack.append(.callee(registers[pos]!,registers[pos+1]!,directEval:false))
                case .callback: preconditionFailure("Cannot materialize a borrowed callback")
                case .reference(let slot): stack.append(.name(program.names[slot],environment))
                case .pattern(let keys):
                    let pattern = ObjectPatternSource(registers[pos]!)
                    pattern.excluded = Set(keys.map(PropertyKey.string))
                    stack.append(.objectPattern(pattern))
                }
            }
        }
    }
    enum Outcome { case returned(Value, Int), resume(Suspension, Int), untouched }

    // VM stack indices count logical operands. Register offsets count
    // physical cells. Methods and property references preserve their receiver.
    private enum Kind: Equatable {
        case value, method, callback, iterator, reference(Int), property(Int), pattern([Units])
        var width: Int { switch self { case .method, .property: 2; default: 1 } }
    }
    private enum Op {
        case shortCircuit(Int, Int, Bool)
        case dispatch(Int, SwitchTable)
        case arrayConstructor(Int), packedDot(PackedDotLoop)
        case array(Int), arrayElement(Int), arrayIterator(Int), advance(Int,Int), close
        case pattern(Int), patternMember(Int,Int,Units), reset([Int])
        case call(Int,Int,Int), relay(Int,Int,Int)
        indirect case closure(Int,FunctionCode)
        case exit, barrier, nop, literal(Int,Value), local(Int,Int), captured(Int,Units)
        case receiver(Int), argumentCount(Int), localMethod(Int,Int), capturedMethod(Int,Units)
        case localType(Int,Int), capturedType(Int,Units)
        case member(Int,Units,Bool), indexed(Int,Int), storeElement(Int), updateField(Int,Int,Bool)
        case binary(Int,Int,NumericOperation), negate(Int), logicalNot(Int)
        case write(Int,Int,Bool), assign(Int,Int), update(Int,Int,Int,Bool), copy(Int,Int)
        case whenFalse(Int,Int), complete(Int), clear, returned(Int), end
    }
    private struct BuilderEntry { let op: Op, next: Int, stack: [Kind], charge: Int, effectInputs: Int?, argumentCount: Int? }
    private enum Opcode: UInt8 {
        case shortCircuit
        case dispatch
        case packedDot, array, arrayElement, arrayIterator, advance, close
        case pattern, patternMember, reset, call, relay, closure
        case exit, barrier, nop, literal, local, captured, receiver, argumentCount, localMethod, capturedMethod, localType, capturedType
        case member, indexed, storeElement, updateField, binary, negate, logicalNot, write, assign, update, copy
        case whenFalse, complete, clear, returned, end
    }
    // The dispatch loop reads an integer instruction. Guest Values, strings,
    // functions and the layout needed to resume the VM live in side tables.
    private struct Word {
        let opcode: Opcode
        private let first, second, cost: UInt8
        private let operand, successor: UInt16
        let flag: Bool
        let arithmetic: NumericOperation?
        var a: Int { Int(first) }
        var b: Int { Int(second) }
        var index: Int { Int(operand) }
        var next: Int { Int(successor) }
        var charge: Int { Int(cost) }

        init?(_ opcode: Opcode, _ source: BuilderEntry, a: Int = 0, b: Int = 0,
              index: Int = 0, flag: Bool = false, arithmetic: NumericOperation? = nil) {
            guard let first = UInt8(exactly:a), let second = UInt8(exactly:b),
                  let cost = UInt8(exactly:source.charge), let operand = UInt16(exactly:index),
                  let successor = UInt16(exactly:source.next) else { return nil }
            self.opcode = opcode
            self.first = first
            self.second = second
            self.cost = cost
            self.operand = operand
            self.successor = successor
            self.flag = flag
            self.arithmetic = arithmetic
        }
    }
    private struct Entry {
        let stack: [Kind], next: Int, effectInputs: Int?, argumentCount: Int?
    }
    private struct Constants {
        var tables: [SwitchTable] = []
        var dots: [PackedDotLoop] = []
        var bindings: [ScopeStorage.ReadSite] = []
        var values: [Value] = []
        var keys: [Units] = []
        var members: [HeapStorage.MemberSite] = []
        var writes: [HeapStorage.WriteSite] = []
        var functions: [FunctionCode] = []
        var resets: [[Int]] = []

        mutating func encode(_ e: BuilderEntry) -> Word? {
            switch e.op {
            case .shortCircuit(let source,let target,let truth):
                return Word(.shortCircuit,e,a:source,index:target,flag:truth)
            case .arrayIterator(let source):
                return Word(.arrayIterator,e,a:source)
            case .advance(let dest,let end):
                return Word(.advance,e,a:dest,index:end)
            case .close: return Word(.close,e)
            case .dispatch(let source,let table):
                tables.append(table)
                return Word(.dispatch,e,a:source,index:tables.count-1)
            case .pattern(let dest):
                return Word(.pattern,e,a:dest)
            case .patternMember(let dest,let base,let key):
                keys.append(key)
                return Word(.patternMember,e,a:dest,b:base,index:keys.count-1)
            case .reset(let slots):
                resets.append(slots)
                return Word(.reset,e,index:resets.count-1)
            case .relay(let dest,let count,let index):
                return Word(.relay,e,a:dest,b:count,index:index)
            case .call(let dest,let count,let mode):
                return Word(.call,e,a:dest,b:count,index:mode)
            case .closure(let dest,let function):
                functions.append(function)
                return Word(.closure,e,a:dest,index:functions.count-1)
            case .packedDot(let loop):
                dots.append(loop)
                return Word(.packedDot,e,index:dots.count-1)
            case .arrayConstructor(let dest): return Word(.array,e,a:dest,flag:true)
            case .array(let dest): return Word(.array,e,a:dest)
            case .arrayElement(let dest): return Word(.arrayElement,e,a:dest)
            case .exit:
                return Word(.exit,e)
            case .barrier:
                return Word(.barrier,e)
            case .nop:
                return Word(.nop,e)
            case .literal(let dest,let value):
                values.append(value)
                return Word(.literal,e,a:dest,index:values.count-1)
            case .local(let dest,let slot):
                return Word(.local,e,a:dest,b:slot)
            case .captured(let dest,let key):
                bindings.append(ScopeStorage.ReadSite(key))
                return Word(.captured,e,a:dest,index:bindings.count-1)
            case .receiver(let dest):
                return Word(.receiver,e,a:dest)
            case .argumentCount(let dest):
                return Word(.argumentCount,e,a:dest)
            case .localType(let dest,let slot):
                return Word(.localType,e,a:dest,b:slot)
            case .capturedType(let dest,let key):
                bindings.append(ScopeStorage.ReadSite(key))
                return Word(.capturedType,e,a:dest,index:bindings.count-1)
            case .localMethod(let dest,let slot):
                return Word(.localMethod,e,a:dest,b:slot)
            case .capturedMethod(let dest,let key):
                bindings.append(ScopeStorage.ReadSite(key))
                return Word(.capturedMethod,e,a:dest,index:bindings.count-1)
            case .member(let dest,let key,let method):
                members.append(HeapStorage.MemberSite(key))
                return Word(.member,e,a:dest,index:members.count-1,flag:method)
            case .updateField(let base,let delta,let prefix):
                guard delta == 1 || delta == -1 else { return nil }
                writes.append(HeapStorage.WriteSite())
                return Word(.updateField,e,a:base,b:delta == 1 ? 1 : 0,index:writes.count-1,flag:prefix)
            case .storeElement(let base):
                writes.append(HeapStorage.WriteSite())
                return Word(.storeElement,e,a:base,index:writes.count-1)
            case .indexed(let dest,let key):
                return Word(.indexed,e,a:dest,b:key)
            case .binary(let dest,let src,let op):
                return Word(.binary,e,a:dest,b:src,arithmetic:op)
            case .negate(let dest):
                return Word(.negate,e,a:dest)
            case .logicalNot(let dest):
                return Word(.logicalNot,e,a:dest)
            case .write(let slot,let src,let initialize):
                return Word(.write,e,a:slot,b:src,flag:initialize)
            case .assign(let slot,let src):
                return Word(.assign,e,a:slot,b:src)
            case .update(let dest,let slot,let delta,let prefix):
                guard delta == 1 || delta == -1 else { return nil }
                return Word(.update,e,a:dest,b:slot,index:delta==1 ? 1 : 0,flag:prefix)
            case .copy(let dest,let from):
                return Word(.copy,e,a:dest,b:from)
            case .whenFalse(let src,let target):
                return Word(.whenFalse,e,a:src,index:target)
            case .complete(let src):
                return Word(.complete,e,a:src)
            case .clear:
                return Word(.clear,e)
            case .returned(let src):
                return Word(.returned,e,a:src)
            case .end:
                return Word(.end,e)
            }
        }
    }

    private let words: [Word?]
    private let sloppyReceiver: Bool
    private let sources: [Int:Slice<Units>]
    private let constants: Constants
    private let code: [Entry?], initial: [Value?], names: [String], parameters: [Int]
    private let locals: Int
    // The saved caller owns only a return address and activation metadata.
    // Its locals, arguments and operand prefix stay in the same register bank.
    struct ReturnSite {
        let program: RegisterFunction
        let closure: Closure
        let receiver: Value?
        let base, pc, cost: Int
        let completion: Value
        let changed: Bool
        let iterator: Iteration?
    }

    // A conditional exit may not need a register window at all. Link
    // only the straight path that tests an argument and returns a literal
    // or falls off the end. All other paths still enter the full body.
    private struct ArgumentExit {
        let argument, charge: Int
        let truth: Bool
        let value: Value

        init?(_ words: [Word?], _ parameters: [Int], _ constants: Constants) {
            var pc = 0, cost = 0, negate = false
            while let word = words[pc], word.opcode == .clear {
                cost += word.charge
                pc = word.next
            }
            guard let read = words[pc], read.opcode == .local,
                  let index = parameters.lastIndex(of:read.b) else { return nil }
            cost += read.charge
            pc = read.next
            while let word = words[pc], word.opcode == .logicalNot {
                negate.toggle()
                cost += word.charge
                pc = word.next
            }
            guard let branch = words[pc], branch.opcode == .whenFalse else { return nil }
            cost += branch.charge
            for (dest, required) in [(branch.index,negate),(branch.next,!negate)] {
                var cursor = dest, spent = cost
                while let step = words[cursor], step.opcode == .clear {
                    cursor = step.next
                    spent += step.charge
                }
                guard let step = words[cursor] else { continue }
                if step.opcode == .end {
                    value = .undefined
                } else if step.opcode == .literal, let ret = words[step.next], ret.opcode == .returned {
                    value = constants.values[step.index]
                    spent += ret.charge
                } else { continue }
                argument = index
                charge = spent + step.charge
                truth = required
                return
            }
            return nil
        }
    }
    private let argumentExit: ArgumentExit?
    private let projections: [Int:ForwardingCall.Projection]
    private let delegated: Bool
    let startsWithCapture: Bool
    let startsWithMap: Bool

    // Callback probes execute only paths that cannot publish their activation.
    // An unobserved function declaration therefore needs no closure, prototype
    // or lexical scope. Fall back before the first use of such a binding.
    private let callbackProbe: Bool

    init?(_ fn: FunctionCode, callbackProbe: Bool = false, relayParameter: Int? = nil, generatorLoop: Bool = false, delegated: Bool = false) {
        self.delegated = delegated
        self.callbackProbe = callbackProbe
        let body = fn.body
        var raw = body.code
        if case .forwardingCall(_,let first) = raw.first { raw[0] = first }
        // Sloppy indexed and type-checking functions can use the same slots
        // when arguments cannot alias them. Borrowed callbacks stay strict.
        guard body.strict || (!callbackProbe && relayParameter == nil && raw.contains {
            switch $0 { case .indexedValue, .unary("typeof"): true; default: false }
        }), fn.generator == (generatorLoop || delegated), !fn.asynchronous, fn.parameters.simple, !body.needsArgumentsObject,
              callbackProbe || body.declarations.isEmpty, let layout = body.activation, !raw.isEmpty,
              raw.count <= 32_768, layout.slots.count <= 128 else { return nil }
        let relaySlot: Int?
        if let relayParameter {
            guard layout.parameterSlots.indices.contains(relayParameter) else { return nil }
            relaySlot = layout.parameterSlots[relayParameter]
        } else { relaySlot = nil }
        var deferred = Set<Int>()
        if callbackProbe {
            for declaration in body.declarations {
                guard let slot = layout.slots[Units(declaration.name.utf16)],
                      !layout.parameterSlots.contains(slot) else { return nil }
                deferred.insert(slot)
            }
        }
        if generatorLoop && !body.generatorLoopEligible { return nil }
        if delegated {
            guard body.strict, !generatorLoop, !raw.contains(where: {
                switch $0 { case .yieldValue, .yieldDelegate: true; default: false }
            }) else { return nil }
        }
        let startAtCases = raw.count > 1024
        var caseEntries: [Int] = []
        if startAtCases {
            for (pc,op) in raw.enumerated() {
                if case .dispatchSwitch(let table) = op {
                    table.visitDestinations { caseEntries.append(pc+$0) }
                    guard caseEntries.count <= 2048 else { return nil }
                }
            }
            guard !caseEntries.isEmpty else { return nil }
        }
        let locals = layout.slots.count
        var work: [(Int,[Kind])] = [(0,[])], entries = [BuilderEntry?](repeating:nil,count:raw.count+1)
        // Also keep independent VM entry points for cases reached after a
        // dynamic label or a side effect in the discriminant.
        work.append(contentsOf:caseEntries.map { ($0,[]) })
        if generatorLoop {
            // A spread call or a yield before the loop may be unsupported.
            // Back edges start with an empty operand stack, checked on entry.
            work = raw.enumerated().compactMap { pc, op in
                guard case .jump(let target) = op, target < pc else { return nil }
                return (target, [])
            }
        }
        var maximumDepth = 0, supported = 0
        while let (pc,incoming) = work.popLast() {
            guard (0...raw.count).contains(pc), incoming.count <= 48 else { return nil }
            if let existing = entries[pc] {
                guard existing.stack == incoming else { return nil }
                continue
            }
            let depth = incoming.reduce(0) { $0 + $1.width }
            maximumDepth = max(maximumDepth,depth)
            if pc == raw.count { entries[pc] = BuilderEntry(op:generatorLoop ? .exit : .end,next:pc,stack:incoming,charge:0,effectInputs:nil,argumentCount:nil); continue }
            var stack = incoming, next = pc+1, charge = 1, op = Op.exit
            let dest = locals + depth
            let top = dest - (stack.last?.width ?? 0)
            switch raw[pc] {
            case .dispatchSwitch(let table) where stack.last == .value && table.acceptsActivation(layout):
                stack.removeLast()
                op = .dispatch(top,table)
                table.visitDestinations { work.append((pc+$0,stack)) }
            case .packedDotLoop(let loop) where !callbackProbe && relaySlot == nil && stack.isEmpty:
                op = .packedDot(loop)
                next = loop.test
            case .call(0,true) where !callbackProbe && relaySlot == nil && stack.last == .method:
                op = .arrayConstructor(top)
                stack[stack.count-1] = .value
            case .array where !callbackProbe && relaySlot == nil:
                op = .array(dest)
                stack.append(.value)
            case .arrayElement(true) where !callbackProbe && relaySlot == nil
                    && stack.suffix(2).elementsEqual([.value,.value]):
                op = .arrayElement(top-1)
                stack.removeLast()
            case .iterate(false) where stack == [.value] && !callbackProbe && relaySlot == nil:
                // One loop at the base of this activation. A nested loop or
                // destructuring pattern continues in the general interpreter.
                guard next < raw.count, case .advanceIterator = raw[next] else { break }
                stack[0] = .iterator
                op = .arrayIterator(top)
            case .advanceIterator(let end) where stack == [.iterator]:
                op = .advance(dest,end)
                work.append((end,stack))
                stack.append(.value)
            case .closeIteration where stack == [.iterator]:
                op = .close
                stack.removeLast()
            case .resetBlockLocals(let slots): op = .reset(slots)
            case .patternObject where stack.last == .value:
                op = .pattern(top); stack[stack.count-1] = .pattern([])
            case .push(let v):
                if case .string(let key) = v, case .pattern(let excluded) = stack.last,
                   excluded.count < 32, pc+2 < raw.count, case .patternKey = raw[pc+1],
                   case .patternProperty(false,false,nil) = raw[pc+2] {
                    op = .patternMember(dest,top,key)
                    stack[stack.count-1] = .pattern(excluded+[key])
                    next += 2
                    charge = 3
                } else { op = .literal(dest,v) }
                stack.append(.value)
            case .argumentCount where relaySlot == nil && pc+4 < raw.count:
                // The parser has proved this is the only use of arguments.
                // Its length is the actual arity, including extra arguments.
                op = .argumentCount(dest)
                next += 4
                stack.append(.value)
            case .thisValue: op = .receiver(dest); stack.append(.value)
            case .localValue(_,_,let slot) where next < raw.count:
                guard case .read = raw[next] else { return nil }
                if slot == relaySlot {
                    // This stack entry has no JavaScript value. Only a relay
                    // call can consume it, at a statically known argument index.
                    op = .literal(dest,.undefined)
                    stack.append(.callback)
                } else {
                    op = .local(dest,slot)
                    stack.append(.value)
                }
                next += 1
            case .readIdentifier(_,let site) where next < raw.count:
                guard case .read = raw[next], layout.slots[site.key] == nil else { return nil }
                op = .captured(dest,site.key); stack.append(.value); next += 1
            case .identifierCallee(let name,let site,let slot) where name != "eval" && next < raw.count:
                guard slot == nil || slot != relaySlot, case .prepareCall = raw[next] else { return nil }
                op = slot.map { .localMethod(dest,$0) } ?? .capturedMethod(dest,site.key)
                stack.append(.method); next += 1
            case .memberValue(let key,let method) where stack.last == .value:
                guard pc+2 < raw.count else { return nil }
                op = .member(top,key,method)
                stack[stack.count-1] = method ? .method : .value
                next += 2
            case .property where stack.suffix(2).elementsEqual([.value,.value]):
                // Keep the unconverted key and original base across the RHS.
                // Even a later fallback must not evaluate either expression twice.
                stack.removeLast()
                stack[stack.count-1] = .property(pc)
                op = .nop
            case .indexedValue where stack.suffix(2).elementsEqual([.value,.value]) && next < raw.count:
                guard case .read = raw[next] else { return nil }
                op = .indexed(top-1,top); stack.removeLast(); next += 1
            case .arithmetic(let arithmetic) where stack.suffix(2).elementsEqual([.value,.value]):
                op = .binary(top-1,top,arithmetic); stack.removeLast()
            case .unary("!") where stack.last == .value: op = .logicalNot(top)
            case .unary("-") where stack.last == .value: op = .negate(top)
            case .bindingReference(_,let site):
                // typeof can read an unresolvable name. Keep the original
                // reference and unary instruction as the fallback for that
                // case, a TDZ, or an effectful environment lookup.
                if next < raw.count, case .unary("typeof") = raw[next] {
                    if let slot = layout.slots[site.key] {
                        guard slot != relaySlot else { break }
                        op = .localType(dest,slot)
                    } else { op = .capturedType(dest,site.key) }
                    next += 1
                    charge = 2
                    stack.append(.value)
                } else if let slot = site.writableLocalSlot, slot != relaySlot { op = .nop; stack.append(.reference(slot)) }
            case .readForUpdate:
                if case .reference(let slot) = stack.last {
                    op = .local(dest,slot)
                    stack.append(.value)
                }
            case .initialize(let name) where stack.last == .value:
                if let slot = layout.slots[Units(name.utf16)], slot != relaySlot {
                    op = .write(slot,top,true); stack.removeLast()
                }
            case .storeName(_,let site) where stack.last == .value:
                if let slot = site.writableLocalSlot, slot != relaySlot { op = .write(slot,top,false); stack.removeLast() }
            case .assign where stack.count >= 2 && stack.last == .value:
                if case .reference(let slot) = stack[stack.count-2] {
                    // The assigned value becomes the expression result.
                    op = .assign(slot,top); stack.removeLast(); stack[stack.count-1] = .value
                } else if case .property = stack[stack.count-2], !callbackProbe, relaySlot == nil {
                    op = .storeElement(top-2)
                    stack.removeLast()
                    stack[stack.count-1] = .value
                }
            case .update(let delta,let prefix) where !callbackProbe && relaySlot == nil:
                if case .property = stack.last {
                    op = .updateField(top,delta,prefix)
                    stack[stack.count-1] = .value
                }
            case .updateIdentifier(_,_,let delta,let prefix,let slot?) where next < raw.count:
                guard slot != relaySlot, case .update = raw[next] else { return nil }
                op = .update(dest,slot,delta,prefix); next += 1; stack.append(.value)
            case .duplicate where stack.last == .value: op = .copy(dest,top); stack.append(.value)
            case .discard where !stack.isEmpty && stack.last != .iterator: op = .nop; stack.removeLast()
            case .clearCompletion: op = .clear
            case .complete where stack.last == .value: op = .complete(top); stack.removeLast()
            case .jump(let target), .branch(let target,0,0): op = .nop; next = target
            case .jumpIfFalse(let target) where stack.last == .value:
                op = .whenFalse(top,target); stack.removeLast(); work.append((target,stack))
            case .shortCircuit(let kind,let target) where stack.last == .value && (kind == "||" || kind == "&&"):
                op = .shortCircuit(top,target,kind == "||")
                work.append((target,stack))
                stack.removeLast()
            case .closure(let function) where !callbackProbe && relaySlot == nil:
                if !function.bindsName, !function.usesComputedName, !function.constructible, !function.generator {
                    op = .closure(dest,function)
                } else { op = .barrier }
                stack.append(.value)
            case .call(let n,false) where !callbackProbe && (0...48).contains(n) && stack.count > n:
                let callee = stack.count-n-1
                if stack[callee] == .method {
                    if relaySlot != nil {
                        let args = stack.suffix(n)
                        guard !body.tailCalls.contains(pc), let position = args.firstIndex(of:.callback),
                              args.lastIndex(of:.callback) == position,
                              args.allSatisfy({ $0 == .value || $0 == .callback }) else { break }
                        op = .relay(dest-n-2,n,position-args.startIndex)
                    } else {
                        guard stack.suffix(n).allSatisfy({ $0 == .value }) else { break }
                        let mode: Int
                        if body.tailCalls.contains(pc) { mode = 1 }
                        else if generatorLoop, next < raw.count, case .yieldDelegate = raw[next] { mode = 2 }
                        else { mode = 0 }
                        op = .call(dest-n-2,n,mode)
                    }
                    stack.removeLast(n+1)
                    stack.append(.value)
                }
            case .yieldDelegate where generatorLoop && stack.last == .value:
                // On the generic path the iterator protocol owns this opcode.
                op = .barrier
            case .finishReturn where !generatorLoop && stack.last == .value && stack.first != .iterator: op = .returned(top)
            default: break
            }
            let effectInputs: Int?
            var argumentCount: Int?
            switch raw[pc] {
            case .call(let count,false) where count >= 0:
                effectInputs = count+1
                // An exit may also correspond to a spread or a dynamic callee.
                if case .call = op { argumentCount = count }
            case .memberValue: effectInputs = 1
            case .assign: effectInputs = 2
            default: effectInputs = nil
            }
            entries[pc] = BuilderEntry(op:op,next:next,stack:incoming,charge:charge,effectInputs:effectInputs,argumentCount:argumentCount)
            switch op {
            case .exit: break
            case .returned, .dispatch: supported += 1
            default: supported += 1; work.append((next,stack))
            }
        }
        guard supported >= 3 else { return nil }
        sloppyReceiver = !fn.arrow && !body.strict
        sources = body.sourceAt
        self.locals = locals
        parameters = layout.parameterSlots
        var names = [String](repeating:"",count:locals)
        for (key,slot) in layout.slots { names[slot] = String(decoding:key,as:UTF16.self) }
        self.names = names
        initial = (0..<locals).map { deferred.contains($0) ? nil : layout.initialValues[slot:$0] } +
            [Value?](repeating:nil,count:maximumDepth)
        var constants = Constants()
        var words = [Word?](repeating:nil,count:entries.count)
        var metadata = [Entry?](repeating:nil,count:entries.count)
        for i in entries.indices {
            guard let e = entries[i] else { continue }
            guard let word = constants.encode(e) else { return nil }
            words[i] = word
            metadata[i] = Entry(stack:e.stack,next:e.next,effectInputs:e.effectInputs,argumentCount:e.argumentCount)
        }
        self.constants = constants
        self.words = words
        var projections: [Int:ForwardingCall.Projection] = [:]
        for (index,callback) in constants.functions.enumerated() {
            let code = callback.body.code
            guard callback.arrow, callback.parameters.simple, callback.body.strict,
                  !callback.asynchronous, !callback.body.needsArgumentsObject,
                  case .forwardingCall(let plan,_) = code.first,
                  plan.callPC+1 < code.count, case .finishReturn = code[plan.callPC+1],
                  let projection = plan.projection(captures:layout.slots), projection.parameter == 0,
                  projection.captures.allSatisfy({ $0 != nil }) else { continue }
            projections[index] = projection
        }
        self.projections = projections
        argumentExit = body.strict && !fn.generator && !callbackProbe && relaySlot == nil
            ? ArgumentExit(words,layout.parameterSlots,constants) : nil
        code = metadata
        // Enter a real environment on the first pass when the straight-line
        // prefix needs an escaping closure. Retrying that prefix inside a
        // speculative child cannot succeed.
        var cursor = 0
        var captures = false
        prefix: while cursor < words.count, let instruction = words[cursor] {
            switch instruction.opcode {
            case .closure: captures = true; break prefix
            case .clear, .local, .receiver, .member, .captured, .literal, .localMethod, .capturedMethod:
                cursor = instruction.next
            default: break prefix
            }
        }
        startsWithCapture = captures
        if captures, let entry = words[cursor], let call = words[entry.next] {
            startsWithMap = call.opcode == .call && call.b == 1 && call.a + 2 == entry.a
        } else { startsWithMap = false }
    }

    struct Input {
        let environment: ScopeHandle
        let pc: Int
        let locals: ScopeValues
        let caller: Suspension?
        let stack: [Operand]
        let completion: Value
    }

    func hasEmptyEntry(at pc: Int) -> Bool {
        guard code.indices.contains(pc), let entry = code[pc], entry.stack.isEmpty else { return false }
        switch words[pc]!.opcode {
        case .exit, .barrier, .end, .returned: return false
        default: return true
        }
    }

    // The resolved target and receiver come from before argument evaluation.
    // Decline coercions: valueOf, getters and proxies require a VM frame.
    private static func primitiveCall(_ name: String, registers: borrowing RegisterBank, base: Int,
                                      count: Int, realm: JavaScriptRealm) -> Value? {
        switch name {
        case "Function.prototype.call":
            guard realm.canRedirectRegisterCall, count >= 1, case .constructor(let target,let owner) = registers[base],
                  owner == realm.activeRealm, case .object(let receiver) = registers[base+1] else { return nil }
            switch target {
            case "Object.prototype.toString": return realm.ordinaryTag(receiver)
            case "Object.prototype.hasOwnProperty":
                guard count == 2 else { return nil }
                let key: PropertyKey
                switch registers[base+2] {
                case .string(let text): key = .string(text)
                case .symbol(let symbol): key = .symbol(symbol)
                default: return nil
                }
                switch realm.heap.ordinaryDataLookup(receiver,key) {
                case .value: return .bool(true)
                case .parent: return .bool(false)
                case .exotic: return nil
                }
            default: return nil
            }
        case "Reflect.get", "Reflect.has":
            guard count == 2, case .object(let receiver) = registers[base+1] else { return nil }
            let key: PropertyKey
            switch registers[base+2] {
            case .string(let s): key = .string(s)
            case .symbol(let s): key = .symbol(s)
            default: return nil
            }
            if name == "Reflect.has" { return realm.heap.ordinaryPresence(receiver,key).map(Value.bool) }
            var cursor: Int? = receiver
            while let id = cursor {
                switch realm.heap.ordinaryDataLookup(id,key) {
                case .value(let value): return value
                case .parent(let next): cursor = next
                case .exotic: return nil
                }
            }
            return .undefined
        case "Array.prototype.indexOf":
            // Bound the native work. Holes may consult the prototype, so
            // only search a prefix of own data without observable reads.
            guard count == 1, case .object(let id) = registers[base],
                  let length = realm.heap.read(id,{ $0.arrayLength }), length <= 32 else { return nil }
            let search = registers[base+1]!
            for index in 0..<Int(length) {
                guard let element = realm.heap.existingArrayElement(id,at:index) else { return nil }
                if element.same(search) { return .number(Double(index)) }
            }
            return .number(-1)
        case "String.prototype.toLowerCase", "String.prototype.toUpperCase":
            guard count == 0, case .string(let text) = registers[base], text.count <= 128 else { return nil }
            let lower = name == "String.prototype.toLowerCase"
            let start: UInt16 = lower ? 65 : 97
            var result = text
            for i in text.indices {
                let c = text[i]
                guard c < 128 else { return nil }
                if c >= start && c < start+26 { result[i] = c ^ 32 }
            }
            return .string(result)
        case "Math.round", "Math.sqrt", "Math.sin", "Math.cos":
            guard count == 1, case .number(let x) = registers[base+1] else { return nil }
            if name == "Math.round" { return .number(roundNumber(x)) }
            if name == "Math.sqrt" { return .number(x.squareRoot()) }
            return try? .number(elementaryMath(name,x,.nan))
        case "Math.floor", "Math.sign", "Math.abs":
            guard count == 1, case .number(let x) = registers[base+1] else { return nil }
            if name == "Math.floor" { return .number(x.rounded(.down)) }
            if name == "Math.abs" { return .number(abs(x)) }
            return .number(x.isNaN || x == 0 ? x : (x < 0 ? -1 : 1))
        case "WeakMap.prototype.get", "WeakMap.prototype.has", "WeakSet.prototype.has":
            guard count == 1, case .object(let id) = registers[base],
                  let store = realm.heap.read(id,{ $0.collection }),
                  store.kind == (name == "WeakSet.prototype.has" ? .weakSet : .weakMap) else { return nil }
            let found = store.lookup(registers[base+1]!)
            return name == "WeakMap.prototype.get" ? (found?.value ?? .undefined) : .bool(found != nil)
        case "Map.prototype.get", "Map.prototype.has", "Set.prototype.has":
            guard count == 1, case .object(let id) = registers[base],
                  let store = realm.heap.read(id,{ $0.collection }),
                  store.kind == (name == "Set.prototype.has" ? .set : .map) else { return nil }
            let found = store.lookup(registers[base+1]!)
            return name == "Map.prototype.get" ? (found?.value ?? .undefined) : .bool(found != nil)
        case "String.prototype.slice", "String.prototype.charCodeAt":
            guard (count == 1 || count == 2), case .string(let text) = registers[base],
                  case .number(let start) = registers[base+1] else { return nil }
            if name == "String.prototype.charCodeAt" { return realm.stringCodeUnit(text,at:start) }
            if count == 1 { return .string(text.slice(from:start,to:nil)) }
            guard case .number(let end) = registers[base+2] else { return nil }
            return .string(text.slice(from:start,to:end))
        case "Math.min", "Math.max":
            let largest = name == "Math.max"
            var result: Double = largest ? -.infinity : .infinity
            for i in 0..<count {
                guard case .number(let number) = registers[base+1+i] else { return nil }
                result = JavaScriptRealm.extremum(result,number,largest:largest)
            }
            return .number(result)
        default: return nil
        }
    }

    // A direct arrow of the form item => item.method(captured, ...) has
    // no observable identity in intrinsic map. Resolve the method for every
    // element and allow only read-only execution. A hole, getter, mutation
    // or budget exit returns to the original map before any guest effect.
    private func mappedValues(_ id: Int, count: Int, callback: Int, registers: borrowing RegisterBank,
                              in realm: JavaScriptRealm, budget: Int, depth: Int, fuel: inout Int) -> ([Value],Int)? {
        if count == 0 { return ([],0) }
        guard depth < 6, let plan = projections[callback], constants.functions[callback].preparation.called else { return nil }
        var arguments: [Value] = []
        for slot in plan.captures {
            guard let slot, let v = registers[slot] else { return nil }
            arguments.append(v)
        }
        var values: [Value] = [], cost = 0
        for i in 0..<count {
            guard let element = realm.heap.existingArrayElement(id,at:i),
                  let (method,base) = plan.target.read(valueAt:{ _ in element },receiver:nil,realm:realm),
                  let fn = realm.registerCallee(method,caller:self),
                  let program = fn.function.preparation.registerFunction,
                  plan.cost <= budget-cost, plan.cost <= fuel else { return nil }
            let receiver = fn.function.arrow ? fn.lexicalThis.receiver : base
            cost += plan.cost
            fuel -= plan.cost
            guard case .returned(let value,let spent) = program.evaluate(in:realm,closure:fn,receiver:receiver,
                arguments:.values(arguments),budget:budget-cost,input:nil,depth:depth+1,fuel:&fuel,speculative:true) else { return nil }
            values.append(value)
            cost += spent
        }
        return (values,cost)
    }

    private static let lengthKey = Units("length".utf16)
    func run(in realm: JavaScriptRealm, closure: Closure, receiver: Value?, arguments: [Value], budget: Int, input: Input? = nil) -> Outcome {
        var fuel = budget
        return evaluate(in:realm,closure:closure,receiver:receiver,arguments:.values(arguments),
                        budget:budget,input:input,depth:0,fuel:&fuel)
    }

    func relay(in realm: JavaScriptRealm, closure: Closure, receiver: Value, arguments: Arguments,
               binding: InlineCallback.Binding, budget: Int, depth: Int) -> Outcome {
        var fuel = budget
        let base = closure.function.arrow ? closure.lexicalThis.receiver : receiver
        return evaluate(in:realm,closure:closure,receiver:base,arguments:arguments,budget:budget,
                        input:nil,depth:depth,fuel:&fuel,binding:binding)
    }

    private func evaluate(in realm: JavaScriptRealm, closure: Closure, receiver: Value?, arguments: Arguments,
                          budget: Int, input: Input?, depth: Int, fuel: inout Int, binding: InlineCallback.Binding? = nil,
                          speculative: Bool = false) -> Outcome {
        // Never box a primitive or cross realms in the register interpreter.
        // Nullish non-strict receivers bind to the current global object.
        var receiver = receiver
        if sloppyReceiver {
            switch receiver {
            case .undefined, .null: receiver = .object(realm.global)
            case .object, .constructor: break
            default: return .untouched
            }
        }
        // Only the active run owns these buffers. A nested getter probe can
        // borrow another bank without invalidating any live caller window.
        var r = RegisterBank()
        var parents: [ReturnSite] = []
        swap(&r,&realm.registerBank)
        swap(&parents,&realm.registerParents)
        defer {
            r.reset()
            parents.removeAll(keepingCapacity:true)
            swap(&r,&realm.registerBank)
            swap(&parents,&realm.registerParents)
        }
        var active = self, closure = closure
        r.open(at:0,size:initial.count)
        for i in 0..<locals { r[i] = initial[i] }
        var iterator: Iteration?
        var pc = 0, cost = 0, completion = Value.undefined
        if let input {
            pc = input.pc
            let prefix = (input.caller?.prefix ?? 0) + (input.caller?.hasResult == true ? 1 : 0)
            guard code.indices.contains(pc), let entry = code[pc], entry.stack.count == prefix+input.stack.count,
                  input.caller.map({ $0.program === self && $0.resumePC == pc }) ?? true else { return .untouched }
            completion = input.completion
            if let caller = input.caller, prefix > 0 {
                let end = locals + entry.stack.prefix(prefix).reduce(0) { $0 + $1.width }
                for i in locals..<end { r[i] = caller.registers[i] }
            }
            for slot in 0..<locals { r[slot] = input.locals[slot:slot] }
            var pos = locals + entry.stack.prefix(prefix).reduce(0) { $0 + $1.width }
            for i in input.stack.indices {
                let kind = entry.stack[i + prefix]
                defer { pos += kind.width }
                switch (kind,input.stack[i]) {
                case (.value,.value(let v)): r[pos] = v
                case (.pattern(let keys),.objectPattern(let pattern)):
                    guard pattern.excluded == Set(keys.map(PropertyKey.string)) else { return .untouched }
                    r[pos] = pattern.value
                case (.property,.property(let base,let key,_)): r[pos] = base; r[pos+1] = key
                case (.method,.callee(let target,let base,false)): r[pos] = target; r[pos+1] = base
                case (.reference(let slot),.name(let name,let environment,_)) where environment == input.environment && name == names[slot]: break
                default: return .untouched
                }
            }
        } else {
            for (i,slot) in parameters.enumerated() { r[slot] = i < arguments.count ? arguments[i] : .undefined }
        }
        guard code[pc] != nil else { return .untouched }
        var localsChanged = false
        func exposeLocals() {
            guard parents.isEmpty, localsChanged, let input else { return }
            realm.scopes[input.environment].layoutWatch?.invalidate()
            realm.scopes[input.environment].values.restoreRegisterLocals((0..<locals).map { r[$0] })
            localsChanged = false
        }
        var left = budget
        dispatch: while let entry = active.words[pc] {
            let depth = depth + parents.count
            let budget = left
            guard entry.charge <= budget-cost, entry.charge <= fuel else { break dispatch }
            fuel -= entry.charge
            var next = entry.next
            switch entry.opcode {
            case .arrayIterator:
                guard case .object(let id) = r[entry.a], let it = realm.ordinaryArrayIterator(id) else { break dispatch }
                it.sourceExpression = active.sources[pc]
                iterator = it
            case .advance:
                guard let it = iterator, case .arrayValues(let id,_) = it.source,
                      let length = realm.heap.read(id,{ $0.arrayLength }) else { break dispatch }
                if it.index >= Int(length) {
                    it.done = true
                    next = entry.index
                } else {
                    // A getter or inherited element must run exactly once,
                    // after the VM has installed the current close handler.
                    guard let value = realm.heap.existingArrayElement(id,at:it.index) else { break dispatch }
                    it.index += 1
                    r[entry.a] = value
                }
            case .close:
                guard iterator?.done == true else { break dispatch }
                iterator = nil
            case .dispatch:
                // No block entry, eval or declaration can be crossed without
                // leaving the register loop. The compiler checked that the
                // activation cannot shadow a case label. The table still
                // validates the captured environment and charges skipped tests.
                let table = active.constants.tables[entry.index]
                let anchor = closure.environment
                guard let target = table.lookup(r[entry.a]!,in:realm,from:anchor,enclosing:anchor),
                      target.cost <= budget-cost, target.cost-1 <= fuel else { break dispatch }
                fuel -= target.cost-1
                cost += target.cost-1
                next = pc+target.offset
            case .exit, .barrier: break dispatch
            case .packedDot:
                let loop = active.constants.dots[entry.index]
                guard !speculative, loop.cost <= budget-cost-entry.charge, loop.cost <= fuel,
                      let last = loop.run(heap:realm.heap,read:{ r[$0] }) else { break dispatch }
                r[loop.counter] = .number(Double(loop.count))
                localsChanged = true
                completion = .number(last)
                cost += loop.cost
                fuel -= loop.cost
            case .arrayElement:
                guard !speculative, case .object(let id) = r[entry.a], let value = r[entry.a+1],
                      realm.heap.appendLiteralElement(id,value) else { break dispatch }
            case .array:
                guard !speculative, realm.canEnterRegisterGetter,
                      realm.heap.collectionOptions.allocationsBetweenCollections == 0 else { break dispatch }
                if entry.flag {
                    guard case .constructor("Array",let owner) = r[entry.a], owner == realm.activeRealm else { break dispatch }
                }
                r[entry.a] = realm.makeArray([])
                if realm.heap.collectionRequested {
                    cost += entry.charge
                    pc = next
                    break dispatch
                }
            case .closure:
                let dest = entry.a, function = active.constants.functions[entry.index]
                // Forward an unobserved final argument through a method
                // without creating the caller's scope or the arrow. A read
                // of that argument rejects the probe at this instruction.
                var attemptedForward = false
                if !speculative, binding == nil, function.arrow,
                   let call = active.words[next], call.opcode == .call, call.b > 0,
                   call.a + call.b + 1 == dest, call.index == 0,
                   call.charge < min(fuel,budget-cost-entry.charge),
                   let fn = realm.relayCallee(r[call.a]!), let plan = fn.function.preparation.inlineCallback {
                    attemptedForward = true
                    exposeLocals()
                    let base = fn.function.arrow ? fn.lexicalThis.receiver : r[call.a+1]
                    // A suspended activation has already tried this exact
                    // forwarding operation before acquiring its environment.
                    if !(depth == 0 && input?.pc == pc && input?.caller?.pc == pc),
                       let spent = plan.run(in:realm,arguments:r.arguments(start:call.a+2,count:call.b-1),
                            receiver:base,budget:min(fuel,budget-cost-entry.charge)-call.charge,
                            depth:depth+1,deferredLast:true) {
                        r[call.a] = .undefined
                        cost += call.charge + spent
                        fuel -= call.charge + spent
                        next = call.next
                        break
                    }
                }
                // The only allocations permitted during a read-only probe
                // are fresh results which cannot escape on a declined path.
                if binding == nil, let call = active.words[next],
                   call.opcode == .call, call.b == 1, call.a + 2 == dest,
                   call.charge <= fuel, call.charge <= budget-cost-entry.charge,
                   case .constructor("Array.prototype.map",let owner) = r[call.a], owner == realm.activeRealm,
                   case .object(let id) = r[call.a+1],
                   let length = realm.heap.read(id,{ $0.proxy == nil && $0.specializedStorage == nil ? $0.arrayLength : nil }),
                   length <= 8, realm.canEnterRegisterGetter, realm.heap.collectionOptions.allocationsBetweenCollections == 0,
                   !realm.heap.collectionOptions.continuous, realm.usesIntrinsicArraySpecies(id) {
                    if length > 0 { exposeLocals() }
                    if let (values,spent) = active.mappedValues(id,count:Int(length),callback:entry.index,registers:r,
                          in:realm,budget:budget-cost-entry.charge-call.charge,depth:depth,fuel:&fuel),
                       realm.canEnterRegisterGetter, fuel >= call.charge {
                        r[call.a] = realm.makeArray(values)
                        cost += call.charge + spent
                        fuel -= call.charge
                        next = call.next
                        if realm.heap.collectionRequested {
                            cost += entry.charge
                            pc = next
                            break dispatch
                        }
                        break
                    }
                }
                guard depth == 0, let input else { break dispatch }
                exposeLocals()
                guard let value = realm.newRegisterClosure(function,in:input.environment) else { break dispatch }
                r[dest] = value
                // The failed guard requires a real callback. Resume at the
                // call with the new identity instead of probing it again.
                if attemptedForward || realm.heap.collectionRequested {
                    cost += entry.charge
                    pc = next
                    break dispatch
                }
            case .relay, .call:
                let dest = entry.a, count = entry.b
                if entry.opcode == .call, case .constructor(let name,let owner) = r[dest], owner == realm.activeRealm,
                   let result = Self.primitiveCall(name,registers:r,base:dest+1,count:count,realm:realm) {
                    r[dest] = result
                    break
                }
                guard count <= 12, depth < 12, fuel > 0 else { break dispatch }
                let fn: Closure
                let callee: RegisterFunction
                let remaining = budget-cost-entry.charge
                if entry.opcode == .relay {
                    guard let binding, depth < 6, let target = realm.relayCallee(r[dest]!),
                          let base = r[dest+1] else { return .untouched }
                    if let predicate = target.function.body.callbackPredicate {
                        guard entry.index == predicate.callback,
                              let spent = realm.skippedCallbackCost(predicate,wrapper:target,receiver:base,
                                arguments:r.arguments(start:dest+2,count:count),
                                budget:min(fuel,remaining),binding:binding) else { return .untouched }
                        r[dest] = .undefined
                        cost += spent
                        fuel -= spent
                        break
                    }
                    // The callback stays borrowed until the innermost
                    // predicate. All forwarding calls share this register
                    // bank and must abandon the entire probe on a miss.
                    guard let program = target.function.preparation.relay(for:target.function,parameter:entry.index)
                        else { return .untouched }
                    fn = target
                    callee = program
                } else if entry.index == 2, remaining >= 1, fuel >= 1,
                   let target = realm.immediateDelegate(r[dest]!), let body = target.function.preparation.delegatedBody {
                    fn = target
                    callee = body
                } else {
                    guard let target = realm.registerCallee(r[dest]!,caller:active) else { break dispatch }
                    fn = target
                    if let plan = fn.function.preparation.inlineCallback {
                        exposeLocals()
                        let args = r.arguments(start:dest+2,count:count)
                        let base = fn.function.arrow ? fn.lexicalThis.receiver : r[dest+1]
                        guard let spent = plan.run(in:realm,arguments:args,receiver:base,
                                                   budget:min(remaining,fuel),depth:depth+1) else { break dispatch }
                        r[dest] = .undefined
                        cost += spent
                        fuel -= spent
                        break
                    }
                    if let callback = fn.function.body.callbackPredicate {
                        exposeLocals()
                        if let spent = realm.skippedCallbackCost(callback,wrapper:fn,receiver:r[dest+1] ?? .undefined,
                                              arguments:r.arguments(start:dest+2,count:count),budget:min(remaining,fuel)) {
                            r[dest] = .undefined
                            cost += spent
                            fuel -= spent
                            break
                        }
                    }
                    guard let body = fn.function.preparation.registerFunction else { break dispatch }
                    callee = body
                }
                if let exit = callee.argumentExit, exit.charge <= remaining, exit.charge <= fuel {
                    let test = exit.argument < count ? r[dest+2+exit.argument]! : Value.undefined
                    if test.booleanValue(in:realm) == exit.truth {
                        r[dest] = exit.value
                        cost += exit.charge
                        fuel -= exit.charge
                        break
                    }
                }
                guard callee.hasEmptyEntry(at:0), !(entry.index == 1 && iterator != nil) else { break dispatch }
                var base = fn.function.arrow ? fn.lexicalThis.receiver : r[dest+1]
                if callee.sloppyReceiver {
                    switch base {
                    case .undefined, .null: base = .object(realm.global)
                    case .object, .constructor: break
                    default: break dispatch
                    }
                }
                exposeLocals()
                parents.append(ReturnSite(program:active,closure:closure,receiver:receiver,base:r.base,
                                          pc:pc,cost:cost,completion:completion,changed:localsChanged,iterator:iterator))
                let arguments = r.base+dest+2
                r.open(at:r.base+active.initial.count,size:callee.initial.count)
                for i in 0..<callee.locals { r[i] = callee.initial[i] }
                for (i,slot) in callee.parameters.enumerated() {
                    if i < count { r.pass(from:arguments+i,to:slot) } else { r[slot] = .undefined }
                }
                active = callee
                closure = fn
                receiver = base
                left = remaining
                if callee.delegated { left -= 1; fuel -= 1 }
                pc = 0
                cost = 0
                completion = .undefined
                localsChanged = false
                iterator = nil
                continue
            case .end, .returned:
                guard iterator == nil else { break dispatch }
                let value: Value = entry.opcode == .end ? .undefined : r[entry.a]!
                cost += entry.charge
                if parents.isEmpty {
                    exposeLocals()
                    return .returned(value,cost)
                }
                let delegatedCost = active.delegated ? 1 : 0
                let parent = parents.removeLast()
                active = parent.program
                let call = active.words[parent.pc]!
                r.base = parent.base
                r[call.a] = value
                closure = parent.closure
                receiver = parent.receiver
                completion = parent.completion
                localsChanged = parent.changed
                iterator = parent.iterator
                pc = call.next + delegatedCost
                let prefix = parent.cost + call.charge + delegatedCost
                left += prefix
                cost += prefix
                continue
            case .nop: break
            case .reset:
                let slots = active.constants.resets[entry.index]
                localsChanged = true
                for slot in slots { r[slot] = nil }
            case .pattern:
                let base = entry.a
                guard let v=r[base], !v.same(.null), !v.same(.undefined) else { break dispatch }
            case .patternMember:
                let dest = entry.a, base = entry.b, key = active.constants.keys[entry.index]
                guard case .object(let id) = r[base], let v=realm.directDataProperty(id,key) else { break dispatch }
                r[dest] = v
            case .literal:
                let dest = entry.a, value = active.constants.values[entry.index]
                r[dest] = value
            case .copy:
                let dest = entry.a, from = entry.b
                r.copy(from,to:dest)
            case .localType:
                guard let value = r[entry.b] else { break dispatch }
                r[entry.a] = realm.typeOf(value)
            case .capturedType:
                let site = active.constants.bindings[entry.index]
                guard let value = realm.scopes.read(site,from:closure.environment,in:realm) else { break dispatch }
                r[entry.a] = realm.typeOf(value)
            case .local, .localMethod:
                let dest = entry.a, slot = entry.b
                guard r.initialized(slot) else { break dispatch }
                r.copy(slot,to:dest)
                if case .localMethod = entry.opcode { r[dest+1] = .undefined }
            case .captured, .capturedMethod:
                let dest = entry.a, site = active.constants.bindings[entry.index]
                guard let value = realm.scopes.read(site,from:closure.environment,in:realm) else { break dispatch }
                r[dest] = value
                if case .capturedMethod = entry.opcode { r[dest+1] = .undefined }
            case .argumentCount:
                let count: Int
                if let parent = parents.last { count = parent.program.words[parent.pc]!.b }
                else { count = arguments.count }
                r[entry.a] = .number(Double(count))
            case .receiver:
                let dest = entry.a
                guard let receiver else { break dispatch }
                r[dest] = receiver
            case .member:
                let dest = entry.a, site = active.constants.members[entry.index], method = entry.flag
                let base = r[dest]!, value: Value?
                if case .object(let id) = base {
                    let remaining = min(128,budget-cost-entry.charge)
                    let member = realm.heap.member(id,at:site,realm:realm.activeRealm) ?? realm.uncachedRegisterMember(id,key:site.key)
                    switch member {
                    case .value(let data): value = data
                    case .receiverField(let data):
                        guard depth < 6, min(fuel,remaining) >= 3, realm.canEnterRegisterGetter else { break dispatch }
                        cost += 3
                        fuel -= 3
                        value = data
                    case .getter(let target):
                        guard depth < 6, fuel > 0, let fn = realm.registerCallee(target), !fn.function.arrow,
                              let program = fn.function.preparation.registerFunction else { break dispatch }
                        if let field = fn.function.body.returnedReceiverField, min(fuel,remaining) >= 3,
                           let data = realm.directDataProperty(id,field) {
                            realm.heap.linkGetter(target,field:field,at:site,realm:realm.activeRealm)
                            value = data
                            cost += 3
                            fuel -= 3
                        } else if callbackProbe || binding != nil {
                            // Arbitrary getter bodies can themselves call back into a probe.
                            return .untouched
                        } else {
                            exposeLocals()
                            if case .returned(let result,let spent) = program.evaluate(in:realm,closure:fn,receiver:base,
                                arguments:.values([]),budget:remaining,input:nil,depth:depth+1,fuel:&fuel,speculative:true) {
                                value = result
                                cost += spent
                            } else { value = nil }
                        }
                    case nil: break dispatch
                    }
                } else if case .constructor(let name,let owner) = base, owner == realm.activeRealm,
                          let id = realm.realmRecords[owner].intrinsics[name] {
                    // An intrinsic is materialized lazily. A cold lookup,
                    // accessor or proxy must still use the original receiver.
                    guard case .value(let data) = realm.heap.member(id,at:site,realm:owner) ??
                        realm.uncachedRegisterMember(id,key:site.key) else { break dispatch }
                    value = data
                } else if case .string(let text) = base, site.key == Self.lengthKey { value = .number(Double(text.count)) }
                else if method, case .string = base, arrayIndex(site.key) == nil,
                        let proto = realm.prototypes["String"] {
                    // Own string indices take priority over the prototype.
                    value = realm.heap.ownMember(proto,at:site)
                } else { value = nil }
                guard let value else { break dispatch }
                r[dest] = value
                if method { r[dest+1] = base }
            case .updateField:
                // Only update a present, ordinary numeric data property. The
                // fallback must see the intact reference before any coercion.
                let base = entry.a
                let delta = entry.b == 1 ? 1.0 : -1.0
                guard !speculative, case .object(let id) = r[base], case .string(let key) = r[base+1],
                      let old = realm.heap.updateField(id,key,by:delta,at:active.constants.writes[entry.index]) else { break dispatch }
                r[base] = .number(entry.flag ? old+delta : old)
            case .storeElement:
                // A getter probe may be abandoned and replayed by the VM.
                // Descendants inherit that restriction before any write.
                let base = entry.a
                guard !speculative, case .object(let id) = r[base], let value = r[base+2] else { break dispatch }
                if case .number(let key) = r[base+1], let index = UInt32(exactly:key), index < UInt32.max {
                    guard realm.heap.setPackedArrayElement(id,at:Int(index),to:value,allowGaps:true) else { break dispatch }
                } else if case .string(let key) = r[base+1] {
                    guard realm.heap.replaceField(id,key,with:value,at:active.constants.writes[entry.index]) else { break dispatch }
                } else { break dispatch }
                r[base] = value
            case .indexed:
                let dest = entry.a, key = entry.b
                guard case .object(let id) = r[dest] else { break dispatch }
                switch r[key] {
                case .number(let number):
                    guard let i = UInt32(exactly:number), i < UInt32.max,
                          let value = realm.heap.indexedValue(id,at:Int(i),allowShared:false) else { break dispatch }
                    r[dest] = value
                case .string(let key):
                    // The key is already a property name. Getters, proxies,
                    // virtual properties and conversions stay with the VM.
                    guard case .value(let value) = realm.uncachedRegisterMember(id,key:key) else { break dispatch }
                    r[dest] = value
                default: break dispatch
                }
            case .binary:
                let dest = entry.a, src = entry.b, op = entry.arithmetic!
                let lhs = r[dest]!, rhs = r[src]!
                if case .number(let a) = lhs, case .number(let b) = rhs { r[dest] = op.evaluate(a,b) }
                else if op == .strictEqual || op == .strictUnequal { r[dest] = .bool(lhs.same(rhs) == (op == .strictEqual)) }
                else if op == .equal || op == .unequal {
                    switch (lhs,rhs) {
                    case (.undefined,.undefined),(.null,.null),(.undefined,.null),(.null,.undefined):
                        r[dest] = .bool(op == .equal)
                    case (.null,_),(.undefined,_):
                        r[dest] = .bool(rhs.masqueradesAsUndefined(in:realm) == (op == .equal))
                    case (_,.null),(_,.undefined):
                        r[dest] = .bool(lhs.masqueradesAsUndefined(in:realm) == (op == .equal))
                    case (.symbol,.symbol),(.string,.string),(.bool,.bool),(.bigint,.bigint),(.object,.object):
                        r[dest] = .bool(lhs.same(rhs) == (op == .equal))
                    default: break dispatch
                    }
                } else { break dispatch }
            case .negate:
                let dest = entry.a
                guard case .number(let n) = r[dest] else { break dispatch }
                r[dest] = .number(-n)
            case .logicalNot:
                let dest = entry.a
                r[dest] = .bool(!r[dest]!.booleanValue(in:realm))
            case .write:
                let slot = entry.a, src = entry.b, initialize = entry.flag
                guard initialize || r.initialized(slot) else { break dispatch }
                localsChanged = true
                r.copy(src,to:slot)
            case .assign:
                let slot = entry.a, src = entry.b
                guard r.initialized(slot) else { break dispatch }
                localsChanged = true
                r.copy(src,to:slot)
                r.copy(src,to:src-1)
            case .update:
                let dest = entry.a, slot = entry.b, delta = entry.index==1 ? 1 : -1, prefix = entry.flag
                guard case .number(let old) = r[slot] else { break dispatch }
                let value = Value.number(old+Double(delta))
                localsChanged = true
                r[slot] = value; r[dest] = prefix ? value : .number(old)
            case .whenFalse:
                let src = entry.a, target = entry.index
                if !r[src]!.booleanValue(in:realm) { next = target }
            case .shortCircuit:
                if r[entry.a]!.booleanValue(in:realm) == entry.flag { next = entry.index }
            case .clear: completion = .undefined
            case .complete:
                let src = entry.a
                completion = r[src]!
            }
            cost += entry.charge
            pc = next
        }
        precondition(active.words[pc] != nil, "Register control flow reached an untranslated instruction")
        // A guard failure or a poll materializes only the live call chain.
        // No prefix is replayed, even if the failed callee has already written.
        guard !speculative, binding == nil, !callbackProbe else { return .untouched }
        var child: PendingChild?
        while true {
            let current = active.code[pc]!
            let word = active.words[pc]!
            var resumePC = -1
            switch word.opcode {
            case .call:
                if word.index != 1 || child != nil {
                    resumePC = current.next + (child?.closure.function.generator == true ? 1 : 0)
                }
            case .barrier, .patternMember, .member, .indexed, .storeElement, .binary, .captured, .capturedMethod, .negate:
                if let successor = active.words[current.next] {
                    switch successor.opcode {
                    case .end, .exit, .barrier, .returned: break
                    default: resumePC = current.next
                    }
                }
            case .closure where !parents.isEmpty || input == nil: resumePC = pc
            default: break
            }
            if cost > 0 || child != nil {
                let state = (parents.isEmpty ? input?.caller : nil) ?? Suspension(active)
                state.pc = pc
                state.resumePC = resumePC
                state.prefix = resumePC >= 0 ? max(0,current.stack.count - (current.effectInputs ?? current.stack.count)) : 0
                state.completion = completion
                state.localsChanged = localsChanged
                state.iterator = iterator
                state.child = child
                state.hasResult = false
                r.export(active.initial.count,to:&state.registers)
                if parents.isEmpty { return .resume(state,cost) }
                child = PendingChild(closure,state,cost)
            }
            guard let parent = parents.popLast() else { return .untouched }
            active = parent.program
            closure = parent.closure
            r.base = parent.base
            pc = parent.pc
            cost = parent.cost
            completion = parent.completion
            localsChanged = parent.changed
            iterator = parent.iterator
        }
    }
}

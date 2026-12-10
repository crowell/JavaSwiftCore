// Register bytecode for ordinary synchronous guest functions. The compiler
// records the VM operand layout at each reachable instruction. A failed
// guard can reconstruct the activation at that exact instruction.
final class RegisterFunction {
    // Ordinary bytecode supplies an array. Nested register calls read their
    // inputs in place until control returns to the suspended caller.
    enum Arguments {
        case values([Value])
        case registers([Value?], start: Int, count: Int)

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
        case arrayIterator(Int), advance(Int,Int), close
        case pattern(Int), patternMember(Int,Int,Units), reset([Int])
        case call(Int,Int), relay(Int,Int,Int)
        indirect case closure(Int,FunctionCode)
        case exit, barrier, nop, literal(Int,Value), local(Int,Int), captured(Int,Units)
        case receiver(Int), localMethod(Int,Int), capturedMethod(Int,Units)
        case member(Int,Units,Bool), indexed(Int,Int), storeElement(Int), updateField(Int,Int,Bool)
        case binary(Int,Int,NumericOperation), negate(Int), logicalNot(Int)
        case write(Int,Int,Bool), assign(Int,Int), update(Int,Int,Int,Bool), copy(Int,Int)
        case whenFalse(Int,Int), complete(Int), clear, returned(Int), end
    }
    private struct BuilderEntry { let op: Op, next: Int, stack: [Kind], charge: Int, effectInputs: Int?, argumentCount: Int? }
    private enum Opcode: UInt8 {
        case shortCircuit
        case dispatch
        case arrayIterator, advance, close
        case pattern, patternMember, reset, call, relay, closure
        case exit, barrier, nop, literal, local, captured, receiver, localMethod, capturedMethod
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
        var bindings: [ScopeStorage.ReadSite] = []
        var values: [Value] = []
        var keys: [Units] = []
        var members: [HeapStorage.MemberSite] = []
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
            case .call(let dest,let count):
                return Word(.call,e,a:dest,b:count)
            case .closure(let dest,let function):
                functions.append(function)
                return Word(.closure,e,a:dest,index:functions.count-1)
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
                return Word(.updateField,e,a:base,index:delta == 1 ? 1 : 0,flag:prefix)
            case .storeElement(let base):
                return Word(.storeElement,e,a:base)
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
    private var spare: [Value?] = []
    let startsWithCapture: Bool

    // Callback probes execute only paths that cannot publish their activation.
    // An unobserved function declaration therefore needs no closure, prototype
    // or lexical scope. Fall back before the first use of such a binding.
    private let callbackProbe: Bool

    init?(_ fn: FunctionCode, callbackProbe: Bool = false, relayParameter: Int? = nil, generatorLoop: Bool = false) {
        self.callbackProbe = callbackProbe
        let body = fn.body, raw = body.code
        // Sloppy indexed code can use the same local slots when arguments
        // cannot alias them. Probes and borrowed callbacks stay strict.
        guard body.strict || (!callbackProbe && relayParameter == nil && raw.contains {
            if case .indexedValue = $0 { true } else { false }
        }), fn.generator == generatorLoop, !fn.asynchronous, fn.parameters.simple, !body.needsArgumentsObject,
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
                if let slot = site.writableLocalSlot, slot != relaySlot { op = .nop; stack.append(.reference(slot)) }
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
            case .update(let delta,let prefix) where generatorLoop:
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
                        op = body.tailCalls.contains(pc) ? .barrier : .call(dest-n-2,n)
                    }
                    stack.removeLast(n+1)
                    stack.append(.value)
                }
            case .finishReturn where !generatorLoop && stack.last == .value && stack.first != .iterator: op = .returned(top)
            default: break
            }
            let effectInputs: Int?
            var argumentCount: Int?
            switch raw[pc] {
            case .call(let count,false) where count >= 0 && !body.tailCalls.contains(pc):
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
    private static func primitiveCall(_ name: String, registers: borrowing [Value?], base: Int,
                                      count: Int, realm: JavaScriptRealm) -> Value? {
        switch name {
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
        // The active interpreter owns the buffer exclusively. Calls borrow
        // a contiguous argument window. A suspended activation takes its
        // buffer back until it can resume, including at a polling boundary.
        var r: [Value?] = []
        if let caller = input?.caller { swap(&r,&caller.registers) }
        else if !spare.isEmpty { swap(&r,&spare) }
        else { r = initial }
        var completed = false, suspended = false
        defer {
            if !suspended {
                if !completed, let caller = input?.caller {
                    swap(&r,&caller.registers)
                } else if spare.isEmpty {
                    for index in r.indices { r[index] = initial[index] }
                    swap(&r,&spare)
                }
            }
        }
        var iterator: Iteration?
        var pc = 0, cost = 0, completion = Value.undefined
        if let input {
            pc = input.pc
            let prefix = (input.caller?.prefix ?? 0) + (input.caller?.hasResult == true ? 1 : 0)
            guard code.indices.contains(pc), let entry = code[pc], entry.stack.count == prefix+input.stack.count,
                  input.caller.map({ $0.program === self && $0.resumePC == pc }) ?? true else { return .untouched }
            completion = input.completion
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
            guard localsChanged, let input else { return }
            realm.scopes[input.environment].layoutWatch?.invalidate()
            realm.scopes[input.environment].values.restoreRegisterLocals((0..<locals).map { r[$0] })
            localsChanged = false
        }
        func suspend(child: PendingChild? = nil) -> Outcome {
            guard binding == nil, !callbackProbe, cost > 0 || child != nil else { return .untouched }
            var resumePC = -1
            // The ordinary VM may run arbitrary guest code here. Reenter
            // only after an operation with a known normal successor, using
            // the live activation and the actual returned value.
            if let entry = code[pc] {
                switch words[pc]!.opcode {
                case .call, .barrier, .patternMember, .member, .indexed, .storeElement, .binary, .captured, .capturedMethod, .negate:
                    if let successor = words[entry.next] {
                        switch successor.opcode {
                        case .end, .exit, .barrier, .returned: break
                        default: resumePC = entry.next
                        }
                    }
                default: break
                }
            }
            let current = code[pc]!
            // Closure creation requires a real lexical environment. Complete
            // frame creation first, then enter at the still-unexecuted opcode.
            if case .closure = words[pc]!.opcode, input == nil { resumePC = pc }
            if current.argumentCount != nil { resumePC = current.next }
            let prefix = resumePC >= 0 ? current.effectInputs.map { current.stack.count - $0 } ?? 0 : 0
            let state = input?.caller ?? Suspension(self)
            state.pc = pc
            state.resumePC = resumePC
            state.prefix = max(0,prefix)
            state.completion = completion
            state.localsChanged = localsChanged
            state.iterator = iterator
            state.child = child
            state.hasResult = false
            swap(&r,&state.registers)
            suspended = true
            return .resume(state,cost)
        }
        while let entry = words[pc] {
            guard entry.charge <= budget-cost, entry.charge <= fuel else { return suspend() }
            fuel -= entry.charge
            var next = entry.next
            switch entry.opcode {
            case .arrayIterator:
                guard case .object(let id) = r[entry.a], let it = realm.ordinaryArrayIterator(id) else { return suspend() }
                it.sourceExpression = sources[pc]
                iterator = it
            case .advance:
                guard let it = iterator, case .arrayValues(let id,_) = it.source,
                      let length = realm.heap.read(id,{ $0.arrayLength }) else { return suspend() }
                if it.index >= Int(length) {
                    it.done = true
                    next = entry.index
                } else {
                    // A getter or inherited element must run exactly once,
                    // after the VM has installed the current close handler.
                    guard let value = realm.heap.existingArrayElement(id,at:it.index) else { return suspend() }
                    it.index += 1
                    r[entry.a] = value
                }
            case .close:
                guard iterator?.done == true else { return suspend() }
                iterator = nil
            case .dispatch:
                // No block entry, eval or declaration can be crossed without
                // leaving the register loop. The compiler checked that the
                // activation cannot shadow a case label. The table still
                // validates the captured environment and charges skipped tests.
                let table = constants.tables[entry.index]
                let anchor = closure.environment
                guard let target = table.lookup(r[entry.a]!,in:realm,from:anchor,enclosing:anchor),
                      target.cost <= budget-cost, target.cost-1 <= fuel else { return suspend() }
                fuel -= target.cost-1
                cost += target.cost-1
                next = pc+target.offset
            case .exit, .barrier: return suspend()
            case .closure:
                let dest = entry.a, function = constants.functions[entry.index]
                guard depth == 0, let input else { return suspend() }
                exposeLocals()
                guard let value = realm.newRegisterClosure(function,in:input.environment) else { return suspend() }
                r[dest] = value
                if realm.heap.collectionRequested {
                    cost += entry.charge
                    pc = next
                    return suspend()
                }
            case .relay:
                let dest = entry.a, count = entry.b
                guard let binding, count <= 12, depth < 6,
                      let fn = realm.relayCallee(r[dest]!), let base = r[dest+1] else { return .untouched }
                let args = Arguments.registers(r,start:dest+2,count:count)
                let remaining = min(fuel,budget-cost-entry.charge)
                let spent: Int
                if let callback = fn.function.body.callbackPredicate {
                    guard entry.index == callback.callback,
                          let charge = realm.skippedCallbackCost(callback,wrapper:fn,receiver:base,
                              arguments:args,budget:remaining,binding:binding) else { return .untouched }
                    r[dest] = .undefined
                    spent = charge
                } else {
                    guard let program = fn.function.preparation.relay(for:fn.function,parameter:entry.index),
                          case .returned(let result,let charge) = program.relay(in:realm,closure:fn,receiver:base,
                              arguments:args,binding:binding,budget:remaining,depth:depth+1) else { return .untouched }
                    r[dest] = result
                    spent = charge
                }
                cost += spent
                fuel -= spent
            case .call:
                let dest = entry.a, count = entry.b
                if case .constructor(let name,let owner) = r[dest], owner == realm.activeRealm,
                   let result = Self.primitiveCall(name,registers:r,base:dest+1,count:count,realm:realm) {
                    r[dest] = result
                    break
                }
                guard count <= 12, depth < 6, fuel > 0,
                      let fn = realm.registerCallee(r[dest]!,caller:self) else { return suspend() }
                let args = Arguments.registers(r,start:dest+2,count:count)
                let base = fn.function.arrow ? fn.lexicalThis.receiver : r[dest+1]
                // An earlier closure may still refer to this activation.
                // Publish its changed locals before a callee can read them.
                exposeLocals()
                let remaining = budget-cost-entry.charge
                if let plan = fn.function.preparation.inlineCallback {
                    guard let spent = plan.run(in:realm,arguments:args,receiver:base,
                                               budget:min(remaining,fuel),depth:depth+1) else { return suspend() }
                    r[dest] = .undefined
                    cost += spent
                    fuel -= spent
                    break
                }
                if let callback = fn.function.body.callbackPredicate,
                   let spent = realm.skippedCallbackCost(callback,wrapper:fn,receiver:r[dest+1] ?? .undefined,
                                                         arguments:args,budget:min(remaining,fuel)) {
                    r[dest] = .undefined
                    cost += spent
                    fuel -= spent
                    break
                }
                guard let program = fn.function.preparation.registerFunction else { return suspend() }
                switch program.evaluate(in:realm,closure:fn,receiver:base,arguments:args,
                                        budget:remaining,input:nil,depth:depth+1,fuel:&fuel,speculative:speculative) {
                case .returned(let result,let spent):
                    r[dest] = result
                    cost += spent
                case .resume(let state,let spent):
                    return suspend(child:PendingChild(fn,state,spent))
                case .untouched: return suspend()
                }
            case .end:
                guard iterator == nil else { return suspend() }
                exposeLocals()
                completed = true
                return .returned(.undefined,cost)
            case .nop: break
            case .reset:
                let slots = constants.resets[entry.index]
                localsChanged = true
                for slot in slots { r[slot] = nil }
            case .pattern:
                let base = entry.a
                guard let v=r[base], !v.same(.null), !v.same(.undefined) else { return suspend() }
            case .patternMember:
                let dest = entry.a, base = entry.b, key = constants.keys[entry.index]
                guard case .object(let id) = r[base], let v=realm.directDataProperty(id,key) else { return suspend() }
                r[dest] = v
            case .literal:
                let dest = entry.a, value = constants.values[entry.index]
                r[dest] = value
            case .copy:
                let dest = entry.a, from = entry.b
                r[dest] = r[from]
            case .local, .localMethod:
                let dest = entry.a, slot = entry.b
                guard let value = r[slot] else { return suspend() }
                r[dest] = value
                if case .localMethod = entry.opcode { r[dest+1] = .undefined }
            case .captured, .capturedMethod:
                let dest = entry.a, site = constants.bindings[entry.index]
                guard let value = realm.scopes.read(site,from:closure.environment,in:realm) else { return suspend() }
                r[dest] = value
                if case .capturedMethod = entry.opcode { r[dest+1] = .undefined }
            case .receiver:
                let dest = entry.a
                guard let receiver else { return suspend() }
                r[dest] = receiver
            case .member:
                let dest = entry.a, site = constants.members[entry.index], method = entry.flag
                let base = r[dest]!, value: Value?
                if case .object(let id) = base {
                    let remaining = min(128,budget-cost-entry.charge)
                    let member = realm.heap.member(id,at:site,realm:realm.activeRealm) ?? realm.uncachedRegisterMember(id,key:site.key)
                    switch member {
                    case .value(let data): value = data
                    case .receiverField(let data):
                        guard depth < 6, min(fuel,remaining) >= 3, realm.canEnterRegisterGetter else { return suspend() }
                        cost += 3
                        fuel -= 3
                        value = data
                    case .getter(let target):
                        guard depth < 6, fuel > 0, let fn = realm.registerCallee(target), !fn.function.arrow,
                              let program = fn.function.preparation.registerFunction else { return suspend() }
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
                    case nil: return suspend()
                    }
                } else if case .string(let text) = base, site.key == Self.lengthKey { value = .number(Double(text.count)) }
                else if method, case .string = base, arrayIndex(site.key) == nil,
                        let proto = realm.prototypes["String"] {
                    // Own string indices take priority over the prototype.
                    value = realm.heap.ownMember(proto,at:site)
                } else { value = nil }
                guard let value else { return suspend() }
                r[dest] = value
                if method { r[dest+1] = base }
            case .updateField:
                // Only update a present, ordinary numeric data property. The
                // fallback must see the intact reference before any coercion.
                let base = entry.a
                guard !speculative, case .object(let id) = r[base], case .string(let key) = r[base+1],
                      case .value(.number(let old)) = realm.heap.ordinaryDataLookup(id,.string(key)) else { return suspend() }
                let value = Value.number(old + (entry.index == 1 ? 1 : -1))
                guard realm.heap.setWritableOrdinaryProperty(id,.string(key),value) else { return suspend() }
                r[base] = entry.flag ? value : .number(old)
            case .storeElement:
                // A getter probe may be abandoned and replayed by the VM.
                // Descendants inherit that restriction before any write.
                let base = entry.a
                guard !speculative, case .object(let id) = r[base],
                      case .number(let key) = r[base+1], let index = UInt32(exactly:key), index < UInt32.max,
                      let value = r[base+2],
                      realm.heap.setPackedArrayElement(id,at:Int(index),to:value,allowGaps:true) else { return suspend() }
                r[base] = value
            case .indexed:
                let dest = entry.a, key = entry.b
                guard case .object(let id) = r[dest], case .number(let number) = r[key],
                      let i = UInt32(exactly:number), i < UInt32.max,
                      let value = realm.heap.indexedValue(id,at:Int(i),allowShared:false) else { return suspend() }
                r[dest] = value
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
                    default: return suspend()
                    }
                } else { return suspend() }
            case .negate:
                let dest = entry.a
                guard case .number(let n) = r[dest] else { return suspend() }
                r[dest] = .number(-n)
            case .logicalNot:
                let dest = entry.a
                r[dest] = .bool(!r[dest]!.booleanValue(in:realm))
            case .write:
                let slot = entry.a, src = entry.b, initialize = entry.flag
                guard initialize || r[slot] != nil else { return suspend() }
                localsChanged = true
                r[slot] = r[src]
            case .assign:
                let slot = entry.a, src = entry.b
                guard r[slot] != nil else { return suspend() }
                localsChanged = true
                r[slot] = r[src]
                r[src-1] = r[src]
            case .update:
                let dest = entry.a, slot = entry.b, delta = entry.index==1 ? 1 : -1, prefix = entry.flag
                guard case .number(let old) = r[slot] else { return suspend() }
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
            case .returned:
                let src = entry.a
                exposeLocals()
                completed = true
                return .returned(r[src]!,cost+entry.charge)
            }
            cost += entry.charge
            pc = next
        }
        preconditionFailure("Register control flow reached an untranslated instruction")
    }
}

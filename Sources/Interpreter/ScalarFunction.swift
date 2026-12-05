// A small, synchronous function can return from a path containing only
// primitive operations. Interpret that path without allocating an activation.
// An unsupported instruction or value resumes the ordinary call from its start.
// The speculative path never writes a binding, invokes user code or throws.
struct ScalarFunction {
    private enum Op {
        case argument(Int), binding(Units), member(Units), call(Int), literal(Value), binary(NumericOperation), not
        case readLocal(Int), storeLocal(Int), initializeLiteral(Int, Value), discard, stringIndex, complement
        case skip, jump(Int), whenFalse(Int), shortCircuit(String,Int), finish, fallback
    }
    private let ops: [Op]
    private let localCount: Int
    private let cachePrimitives: Bool
    private let hasCalls: Bool
    let numeric: NumericFunction?
    let conditional: ConditionalNumberFunction?

    init?(_ code: [Instruction], parameters: Parameters, layout: SimpleActivation) {
        guard code.count <= 256 else { return nil }
        numeric = NumericFunction(code, parameters:parameters, layout:layout)
        conditional = ConditionalNumberFunction(code,parameters:parameters)
        let names = parameters.names.map { Units($0.utf16) }
        var localSlots: [Units:Int] = [:]
        func variable(_ name: Units) -> Int? {
            guard layout.kinds[name] == .variable, !names.contains(name) else { return nil }
            if let slot = localSlots[name] { return slot }
            let slot = localSlots.count
            localSlots[name] = slot
            return slot
        }
        func read(_ key: Units) -> Op {
            if let index = names.lastIndex(of:key) { return .argument(index) }
            if let index = variable(key) { return .readLocal(index) }
            return layout.slots[key] == nil ? .binding(key) : .fallback
        }
        let translated: [Op] = code.enumerated().map { i,op in
            switch op {
            case .push(let v): return .literal(v)
            case .bindingReference(_, let site):
                if i+3 < code.count, case .push(let value) = code[i+1],
                   case .assign = code[i+2], case .discard = code[i+3], let slot = variable(site.key) {
                    return .initializeLiteral(slot, value)
                }
            case .localValue(_, let key, _): return read(key)
            case .readIdentifier(_, let site), .identifierCallee(_, let site, _): return read(site.key)
            case .storeName(let key, _):
                if let i = variable(Units(key.utf16)) { return .storeLocal(i) }
            case .complete,.discard: return .discard
            case .property, .indexedValue:
                if i+1 < code.count, case .read = code[i+1] { return .stringIndex }
            case .memberValue(let key,_): return .member(key)
            case .call(let count,false) where (0...8).contains(count): return .call(count)
            case .arithmetic(let operation): return .binary(operation)
            case .unary("!"): return .not
            case .unary("~"): return .complement
            case .jump(let dest) where dest > i: return .jump(dest)
            case .jumpIfFalse(let dest) where dest > i: return .whenFalse(dest)
            case .shortCircuit(let name,let dest) where dest > i: return .shortCircuit(name,dest)
            case .finishReturn: return .finish
            case .enterBlock(let kinds,let functions) where kinds.isEmpty && functions.isEmpty: return .skip
            case .read,.prepareCall,.leave,.clearCompletion,.saveHandler,.saveFinally(nil),.removeHandler: return .skip
            default: break
            }
            return .fallback
        }
        // Install only when a return is reachable using the supported operations.
        var reachable = Set<Int>([0]), canReturn = false
        for (i,op) in translated.enumerated() where reachable.contains(i) {
            switch op {
            case .fallback: continue
            case .finish: canReturn = true
            case .initializeLiteral: reachable.insert(i+4)
            case .member: reachable.insert(i+3)
            case .stringIndex: reachable.insert(i+2)
            case .jump(let dest): reachable.insert(dest)
            case .whenFalse(let dest),.shortCircuit(_,let dest): reachable.insert(dest); reachable.insert(i+1)
            default: reachable.insert(i+1)
            }
        }
        guard canReturn || reachable.contains(translated.count) || numeric != nil || conditional != nil else { return nil }
        hasCalls = translated.contains { if case .call = $0 { true } else { false } }
        ops = translated
        localCount = localSlots.count
        cachePrimitives = (1...2).contains(names.count) && translated.count >= 12 && translated.allSatisfy { op in
            switch op {
            case .binding, .member, .call: false
            case .literal(let value), .initializeLiteral(_, let value):
                switch value {
                case .number, .string, .null, .undefined, .bool: true
                default: false
                }
            default: true
            }
        }
    }

    func call(_ arguments: [Value], in realm: JavaScriptRealm, closure: Closure, depth: Int, remaining: inout Int,
              reads callerReads: ScalarReads? = nil) -> Value? {
        if let plan = numeric?.executable(in:realm, closure:closure, depth:depth, budget:remaining, reads:callerReads),
           plan.cost <= remaining, let value = plan.call(arguments, registers:&realm.numericRegisters) {
            remaining -= plan.cost
            return value
        }
        let key = cachePrimitives || (hasCalls && callerReads == nil) ? ScalarArguments(arguments) : nil
        if cachePrimitives, let key, let (value, cost) = realm.scalarResults.result(closure.function.executable, input:key) {
            guard cost <= remaining else { return nil }
            remaining -= cost
            return value
        }
        var reads = callerReads
        if hasCalls, callerReads == nil, let key {
            if let entry = closure.scalarResult, entry.input == key, entry.reads.valid(in:realm) {
                guard entry.cost <= remaining else { return nil }
                remaining -= entry.cost
                return entry.value
            }
            // Record dependencies only after this function repeats an input.
            if closure.lastScalarInput == key { reads = ScalarReads() }
            else { closure.lastScalarInput = key }
        }
        let budget = remaining
        let value = evaluate(arguments, in:realm, environment:closure.environment, depth:depth, remaining:&remaining, reads:reads)
        if let key, let value {
            if cachePrimitives {
                realm.scalarResults.record(value, cost:budget-remaining, code:closure.function.executable, input:key)
            } else if callerReads == nil, let reads, reads.valid(in:realm) {
                switch value {
                case .undefined, .null, .bool, .number:
                    closure.scalarResult = (key,value,budget-remaining,reads)
                default: break
                }
            }
        }
        return value
    }

    private func evaluate(_ arguments: [Value], in realm: JavaScriptRealm, environment: ScopeHandle, depth: Int, remaining: inout Int, reads: ScalarReads?) -> Value? {
        var pc = 0
        var stack: [Value] = []
        var locals = [Value](repeating:.undefined,count:localCount)
        while pc < ops.count {
            let op = ops[pc]
            guard remaining > 0 else { return nil }
            remaining -= 1
            pc += 1
            switch op {
            case .finish:
                guard let v = stack.last else { return nil }
                return v
            case .argument(let i):
                let v: Value = i < arguments.count ? arguments[i] : .undefined
                stack.append(v)
            case .initializeLiteral(let slot, let value):
                guard remaining >= 3 else { return nil }
                remaining -= 3
                locals[slot] = value
                pc += 3
            case .readLocal(let i): stack.append(locals[i])
            case .storeLocal(let i):
                guard let value = stack.popLast() else { return nil }
                locals[i] = value
            case .discard:
                guard stack.popLast() != nil else { return nil }
            case .binding(let key):
                guard let v = realm.scalarBinding(key,environment:environment,reads:reads) else { return nil }
                stack.append(v)
            case .stringIndex:
                guard case .number(let number) = stack.popLast(), case .string(let text) = stack.popLast(),
                      let index = Int(exactly:number), text.indices.contains(index) else { return nil }
                stack.append(.string([text[index]]))
                pc += 1
            case .member(let key):
                guard case .object(let base) = stack.popLast(), let v = realm.scalarProperty(base,key,reads:reads) else { return nil }
                pc += 2; stack.append(v)
            case .call(let count):
                guard depth < 4, stack.count > count else { return nil }
                let start = stack.count-count
                guard case .object(let id) = stack[start-1], realm.heap[id].realmID == realm.activeRealm,
                      realm.heap[id].classDefinition == nil, let fn = realm.heap[id].closure, fn.function.preparation.called else { return nil }
                let args = Array(stack[start...])
                stack.removeLast(count+1)
                if let scalar = fn.function.body.scalarFunction,
                   let v = scalar.call(args,in:realm,closure:fn,depth:depth+1,remaining:&remaining,reads:reads) { stack.append(v) }
                else if let date = fn.function.body.localDateFunction, remaining >= date.cost,
                        let v = date.call(args,in:realm,closure:fn) {
                    if let reads {
                        if let guards = fn.dateGuards, guards.valid {
                            reads.add(guards.shapes)
                            reads.add(guards.global)
                            reads.add(guards.prototype)
                            reads.add(guards.constructor)
                            reads.observeTimezone()
                        } else { reads.cacheable = false }
                    }
                    remaining -= date.cost
                    stack.append(v)
                } else { return nil }
            case .literal(let v): stack.append(v)
            case .binary(let operation):
                guard let b = stack.popLast(), let a = stack.popLast() else { return nil }
                if case .number(let x) = a, case .number(let y) = b { stack.append(operation.evaluate(x,y)) }
                else if operation == .add, case .string(let x) = a, case .string(let y) = b,
                        x.count <= realm.stringUnitLimit - y.count { stack.append(.string(x+y)) }
                else if operation == .strictEqual || operation == .strictUnequal { stack.append(.bool(a.same(b) == (operation == .strictEqual))) }
                else { return nil }
            case .not:
                guard let v = stack.popLast() else { return nil }
                stack.append(.bool(!v.booleanValue(in:realm)))
            case .complement:
                guard case .number(let n) = stack.popLast() else { return nil }
                stack.append(.number(Double(~Int32(bitPattern:uint32(n)))))
            case .whenFalse(let dest):
                guard let v = stack.popLast() else { return nil }
                if !v.booleanValue(in:realm) { pc = dest }
            case .jump(let dest): pc = dest
            case .shortCircuit(let op,let dest):
                guard let v = stack.last else { return nil }
                let skip = op == "&&" ? !v.booleanValue(in:realm) : op == "||" ? v.booleanValue(in:realm) : !v.same(.undefined) && !v.same(.null)
                if skip { pc = dest } else { stack.removeLast() }
            case .skip: continue
            case .fallback: return nil
            }
        }
        return .undefined
    }
}

// Only a completed, side-effect-free path through an independent function can
// populate this cache. The IEEE bit pattern preserves the sign of zero.
// A cached call may only reuse guest-derived primitives while every ordinary
// property and scope layout it read is still valid. Accessors always fall back.
final class ScalarReads {
    var cacheable = true
    private var watches: [ReadWitness] = []
    private struct Binding {
        weak var scope: ScopeSlot?
        let key: Units
        let value: Value
    }
    private var bindings: [Binding] = []
    private var timezone: DateHost.ZoneSnapshot?

    func valid(in realm: JavaScriptRealm) -> Bool {
        guard cacheable, watches.allSatisfy({ $0.valid }), timezone?.current != false else { return false }
        for binding in bindings {
            guard let scope = binding.scope, let value = realm.scopes[.local(scope)].values[binding.key] else { return false }
            if case .number(let a) = value, case .number(let b) = binding.value {
                if a.bitPattern != b.bitPattern { return false }
            } else if !value.same(binding.value) { return false }
        }
        return true
    }

    func observeTimezone() {
        if timezone == nil { timezone = DateHost.ZoneSnapshot() }
    }

    func add(_ id: ScopeHandle, _ key: Units, _ value: Value) {
        guard case .local(let slot) = id else { cacheable = false; return }
        switch value {
        case .number, .bool, .object, .constructor, .null, .undefined: break
        default: cacheable = false; return
        }
        if !bindings.contains(where:{ $0.scope === slot && $0.key == key }) {
            bindings.append(Binding(scope:slot,key:key,value:value))
        }
    }
    func add(_ witness: ReadWitness) {
        if !watches.contains(where:{ $0 === witness }) { watches.append(witness) }
    }
}

enum ScalarArgument: Hashable {
    case number(UInt64), boolean(Bool)
    init?(_ value: Value) {
        switch value {
        case .number(let n): self = .number(n.bitPattern)
        case .bool(let b): self = .boolean(b)
        default: return nil
        }
    }
}

enum ScalarArguments: Hashable {
    case one(ScalarArgument), two(ScalarArgument, ScalarArgument)
    init?(_ values: [Value]) {
        guard let first = values.first.flatMap(ScalarArgument.init) else { return nil }
        if values.count == 1 { self = .one(first) }
        else if values.count == 2, let second = ScalarArgument(values[1]) { self = .two(first,second) }
        else { return nil }
    }
}

struct ScalarResultCache {
    private weak var executable: ExecutableProgram?
    private var entries: [ScalarArguments: (Value, Int)] = [:]

    func result(_ code: ExecutableProgram, input: ScalarArguments) -> (Value, Int)? {
        executable === code ? entries[input] : nil
    }

    mutating func record(_ value: Value, cost: Int, code: ExecutableProgram, input: ScalarArguments) {
        switch value {
        case .string(let text): guard text.count <= 128 else { return }
        case .number, .bool, .null, .undefined: break
        default: return
        }
        if executable !== code || entries.count == 256 {
            entries.removeAll(keepingCapacity: true)
            executable = code
        }
        entries[input] = (value, cost)
    }
}

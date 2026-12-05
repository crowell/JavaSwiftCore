// Register bytecode for straight-line runs of numeric local assignments in loops.
// No guest state changes until every input, call and array element has succeeded.
final class NumericBlock {
    enum Op {
        case local(Int), literal(Double), element(slot: Int, index: Int)
        case binary(NumericOperation, Int, Int), negate(Int), complement(Int)
        case wordAdd(Int, Int)
        case call(target: Int, arguments: [Int])
    }
    private enum Input {
        case local(Int), register(Int), callee(Int)
    }
    private struct Builder {
        var ops: [Op] = []
        var names: [Units] = []
        var inputs: [Int:Int] = [:]
        var writes: [Int:Int] = [:]
        var completion: Int?
        var cost = 0
        var computes = false

        mutating func emit(_ op: Op) -> Int {
            ops.append(op)
            return ops.count - 1
        }

        mutating func number(_ input: Input?) -> Int? {
            switch input {
            case .register(let r): return r
            case .local(let slot):
                if let r = inputs[slot] { return r }
                let r = emit(.local(slot))
                inputs[slot] = r
                return r
            default: return nil
            }
        }

        mutating func statement(_ code: [Instruction], at start: Int) -> Int? {
            guard case .bindingReference(_,let target) = code[start], let slot = target.writableLocalSlot else { return nil }
            var stack: [Input] = []
            var pc = start + 1
            cost += 1
            while pc + 1 < code.count, pc - start < 64 {
                cost += 1
                switch code[pc] {
                case .localValue(_,_,let slot):
                    guard case .read = code[pc+1] else { return nil }
                    stack.append(writes[slot].map(Input.register) ?? .local(slot))
                    pc += 1
                case .push(.number(let n)): stack.append(.register(emit(.literal(n))))
                case .arithmetic(let op):
                    switch op {
                    case .add, .subtract, .multiply, .divide, .remainder, .bitAnd, .bitOr, .bitXor, .left, .right, .unsignedRight: break
                    default: return nil
                    }
                    guard let b = number(stack.popLast()), let a = number(stack.popLast()) else { return nil }
                    stack.append(.register(emit(.binary(op,a,b))))
                    computes = true
                case .unary(let op):
                    guard let a = number(stack.popLast()) else { return nil }
                    switch op {
                    case "-": stack.append(.register(emit(.negate(a))))
                    case "~": stack.append(.register(emit(.complement(a))))
                    case "+": stack.append(.register(a))
                    default: return nil
                    }
                case .indexedValue:
                    guard case .read = code[pc+1], let index = number(stack.popLast()),
                          case .local(let array) = stack.popLast() else { return nil }
                    stack.append(.register(emit(.element(slot:array,index:index))))
                    pc += 1
                case .identifierCallee(let name,let site,nil):
                    guard name != "eval", case .prepareCall = code[pc+1] else { return nil }
                    let index = names.firstIndex(of:site.key) ?? names.count
                    if index == names.count { names.append(site.key) }
                    stack.append(.callee(index))
                    pc += 1
                case .call(let count,false):
                    guard (0...8).contains(count), stack.count > count else { return nil }
                    var args: [Int] = []
                    for input in stack.suffix(count) {
                        guard let r = number(input) else { return nil }
                        args.append(r)
                    }
                    stack.removeLast(count)
                    guard case .callee(let target) = stack.popLast() else { return nil }
                    stack.append(.register(emit(.call(target:target,arguments:args))))
                    computes = true
                case .assign:
                    guard stack.count == 1, let r = number(stack.last) else { return nil }
                    switch code[pc+1] {
                    case .complete: completion = r
                    case .discard: break
                    default: return nil
                    }
                    writes[slot] = r
                    cost += 1
                    return pc + 2
                default: return nil
                }
                pc += 1
            }
            return nil
        }
    }

    struct Executable {
        fileprivate let ops: [Op]
        let writes: [(slot: Int, register: Int)]
        let completion: Int?
        let cost: Int
    }
    private let template: Executable
    private let names: [Units]
    private struct Linked {
        weak var scope: ScopeSlot?
        let realm: Int
        let reads: ScalarReads
        let nestedReads: [ScalarReads]
        let executable: Executable
    }
    private var linked: Linked?
    let end: Int

    init?(_ code: [Instruction], at start: Int) {
        var builder = Builder(), pc = start, count = 0
        while pc < code.count, count < 16, case .bindingReference = code[pc] {
            var candidate = builder
            guard let next = candidate.statement(code, at:pc) else { break }
            builder = candidate
            pc = next
            count += 1
        }
        guard count >= 2, builder.computes else { return nil }
        template = Executable(ops:builder.ops, writes:builder.writes.map { ($0.key,$0.value) },
                              completion:builder.completion, cost:builder.cost)
        names = builder.names
        end = pc
    }

    private func executable(in realm: JavaScriptRealm, environment: ScopeHandle) -> Executable? {
        if names.isEmpty { return template }
        guard case .local(let scope) = environment else { return nil }
        if let linked, linked.scope === scope, linked.realm == realm.activeRealm, linked.reads.valid(in:realm),
           linked.nestedReads.allSatisfy({ $0.valid(in:realm) }) { return linked.executable }

        let reads = ScalarReads()
        var nestedReads: [ScalarReads] = [], targets: [NumericFunction] = []
        for name in names {
            guard case .object(let id) = realm.scalarBinding(name,environment:environment,reads:reads), reads.cacheable,
                  let fn = realm.heap.read(id, { object -> Closure? in
                      guard object.realmID == realm.activeRealm, object.proxy == nil, object.bound == nil,
                            object.nativeClosure == nil, object.classDefinition == nil, !object.masqueradesAsUndefined else { return nil }
                      return object.closure
                  }), fn.function.preparation.called, let numeric = fn.function.body.scalarFunction?.numeric,
                  let target = numeric.executable(in:realm, closure:fn, depth:0, budget:256, reads:nil),
                  target.cost <= 256 else { return nil }
            reads.add(realm.heap.observe(id))
            if let dependencies = fn.linkedNumeric?.reads { nestedReads.append(dependencies) }
            targets.append(target)
        }
        var flat: [Op] = [], mapped: [Int] = [], constants: [UInt64:Int] = [:]
        var cost = template.cost
        func emit(_ op: Op) -> Int {
            if case .literal(let n) = op {
                if let r = constants[n.bitPattern] { return r }
                constants[n.bitPattern] = flat.count
            }
            flat.append(op)
            return flat.count-1
        }
        for op in template.ops {
            let r: Int
            switch op {
            case .local,.literal: r = emit(op)
            case .negate(let a):
                if case .literal(let n) = flat[mapped[a]] { r = emit(.literal(-n)) }
                else { r = emit(.negate(mapped[a])) }
            case .complement(let a): r = emit(.complement(mapped[a]))
            case .element(let slot,let index): r = emit(.element(slot:slot,index:mapped[index]))
            case .binary(let op,let a,let b): r = emit(.binary(op,mapped[a],mapped[b]))
            case .wordAdd(let a,let b): r = emit(.wordAdd(mapped[a],mapped[b]))
            case .call(let target,let inputs):
                let fn = targets[target]
                cost += fn.cost
                guard cost <= 4096, let output = fn.inline(arguments:inputs.map { mapped[$0] }, emit:emit) else { return nil }
                r = output
            }
            mapped.append(r)
        }
        let plan = Executable(ops:flat, writes:template.writes.map { ($0.slot,mapped[$0.register]) },
                              completion:template.completion.map { mapped[$0] }, cost:cost)
        linked = Linked(scope:scope,realm:realm.activeRealm,reads:reads,nestedReads:nestedReads,executable:plan)
        return plan
    }

    func evaluate(in realm: JavaScriptRealm, environment: ScopeHandle, values: ScopeValues,
                  registers: inout [Double], budget: Int) -> Executable? {
        guard template.cost <= budget else { return nil }
        // A written slot must already exist and cannot hold a helper function
        // whose binding a later, nested numeric call would otherwise see change.
        for write in template.writes {
            switch values[slot:write.slot] {
            case .number, .some(.undefined): break
            default: return nil
            }
        }
        guard let plan = executable(in:realm,environment:environment), plan.cost <= budget else { return nil }
        let ops = plan.ops
        if registers.count < ops.count {
            registers.append(contentsOf:repeatElement(0, count:ops.count-registers.count))
        }
        for (r,op) in ops.enumerated() {
            switch op {
            case .local(let slot):
                guard case .number(let n) = values[slot:slot] else { return nil }
                registers[r] = n
            case .literal(let n): registers[r] = n
            case .negate(let a): registers[r] = -registers[a]
            case .complement(let a): registers[r] = Double(~Int32(bitPattern:uint32(registers[a])))
            case .element(let slot,let index):
                guard case .object(let id) = values[slot:slot], let i = UInt32(exactly:registers[index]), i < UInt32.max,
                      let n = realm.heap.read(id, { object -> Double? in
                          guard object.arrayLength != nil, object.proxy == nil, object.indexedHost == nil,
                                object.virtualGetter == nil, object.accessors.isEmpty,
                                case .number(let n) = object.values.packedElement(at:Int(i)) else { return nil }
                          return n
                      }) else { return nil }
                registers[r] = n
            case .binary(let op, let lhs, let rhs):
                registers[r] = op.numberResult(registers[lhs],registers[rhs])
            case .wordAdd(let a, let b):
                registers[r] = Double(Int32(bitPattern:uint32(registers[a]) &+ uint32(registers[b])))
            case .call: return nil
            }
        }
        return plan
    }
}

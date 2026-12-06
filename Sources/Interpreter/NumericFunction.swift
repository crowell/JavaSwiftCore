// Straight-line arithmetic needs neither a guest activation nor an operand
// stack once every operand has a known register. The ordinary interpreter
// handles coercions, branches and calls that can observe guest state.
struct NumericFunction {
    private enum Op {
        case argument(Int), literal(Double)
        case binary(NumericOperation, Int, Int), negate(Int), complement(Int)
        case wordAdd(Int, Int)
        case call(Int)
    }
    private struct Call {
        let name: Units
        let inputs: [Int]
    }
    private enum Operand { case register(Int), reference(Units), callee(Units) }
    private let ops: [Op]
    private let calls: [Call]
    private let result: Int
    private(set) var capturedRegister: Int?
    let cost: Int

    init?(_ code: [Instruction], parameters: Parameters, layout: SimpleActivation, capturing key: Units? = nil) {
        guard code.count <= (key == nil ? 128 : 256) else { return nil }
        var ops: [Op] = [], stack: [Operand] = []
        var calls: [Call] = []
        var locals: [Units:Int] = [:]
        var arguments: [Units:Int] = [:]
        for (i, name) in parameters.names.enumerated() { arguments[Units(name.utf16)] = i }
        func append(_ op: Op) -> Int {
            ops.append(op)
            return ops.count - 1
        }
        if let key {
            guard parameters.simple, parameters.names.isEmpty, layout.kinds[key] == nil else { return nil }
        }
        var assignedCapture = false
        var arithmetic = false, fusedReads = 0
        for (pc, instruction) in code.enumerated() {
            switch instruction {
            case .localValue(_, let key, _):
                if let register = locals[key] { stack.append(.register(register)) }
                else if let index = arguments[key] {
                    let register = append(.argument(index))
                    locals[key] = register
                    stack.append(.register(register))
                } else { return nil }
            case .readIdentifier(_, let site) where site.key == key:
                let register = locals[site.key] ?? append(.argument(0))
                locals[site.key] = register
                stack.append(.register(register))
            case .push(.number(let n)): stack.append(.register(append(.literal(n))))
            case .arithmetic(let op):
                guard case .register(let rhs) = stack.popLast(), case .register(let lhs) = stack.popLast() else { return nil }
                switch op {
                case .add, .subtract, .multiply, .divide, .remainder, .bitAnd, .bitOr, .bitXor, .left, .right, .unsignedRight: break
                default: return nil
                }
                arithmetic = true
                stack.append(.register(append(.binary(op, lhs, rhs))))
            case .unary(let op):
                guard case .register(let input) = stack.popLast() else { return nil }
                switch op {
                case "-": stack.append(.register(append(.negate(input))))
                case "~": stack.append(.register(append(.complement(input))))
                case "+": stack.append(.register(input))
                default: return nil
                }
                arithmetic = true
            case .bindingReference(_, let site):
                let kind = layout.kinds[site.key]
                guard site.key == key || kind == .variable || (kind == .mutable && locals[site.key] != nil) else { return nil }
                stack.append(.reference(site.key))
            case .assign:
                guard case .register(let value) = stack.popLast(), case .reference(let name) = stack.popLast() else { return nil }
                locals[name] = value
                if name == key { assignedCapture = true }
                stack.append(.register(value))
            case .initialize(let name):
                let key = Units(name.utf16)
                guard layout.slots[key] != nil, locals[key] == nil, case .register(let value) = stack.popLast() else { return nil }
                locals[key] = value
            case .identifierCallee(_, let site, _):
                guard key == nil, layout.slots[site.key] == nil else { return nil }
                stack.append(.callee(site.key))
            case .prepareCall:
                guard pc > 0, case .identifierCallee = code[pc - 1] else { return nil }
                fusedReads += 1
            case .call(let count, construct:false):
                guard (0...8).contains(count), stack.count > count else { return nil }
                var inputs: [Int] = []
                for operand in stack.suffix(count) {
                    guard case .register(let register) = operand else { return nil }
                    inputs.append(register)
                }
                stack.removeLast(count)
                guard case .callee(let key) = stack.popLast() else { return nil }
                stack.append(.register(append(.call(calls.count))))
                calls.append(Call(name:key, inputs:inputs))
            case .read:
                // prepareReads leaves this instruction behind each fused local read.
                guard pc > 0 else { return nil }
                switch code[pc-1] {
                case .localValue: break
                case .readIdentifier(_,let site) where site.key == key: break
                default: return nil
                }
                fusedReads += 1
            case .complete, .discard:
                guard case .register = stack.popLast() else { return nil }
            case .clearCompletion: break
            case .finishReturn:
                guard arithmetic || !calls.isEmpty, case .register(let register) = stack.last else { return nil }
                if let key {
                    guard assignedCapture, calls.isEmpty, let stored = locals[key] else { return nil }
                    capturedRegister = stored
                }
                if key == nil, calls.isEmpty, let (lhs,rhs) = Self.splitWordSum(ops, result:register) {
                    self.ops = [.argument(lhs),.argument(rhs),.wordAdd(0,1)]
                    result = 2
                } else {
                    self.ops = ops
                    result = register
                }
                self.calls = calls
                cost = pc + 1 - fusedReads
                return
            default: return nil
            }
        }
        return nil
    }

    // Recombining the high and low halves of a sum with its carry is
    // addition modulo 2^32. Match the data dependencies, including the
    // repeated low sum, before replacing the shifts and masks.
    private static func splitWordSum(_ ops: [Op], result: Int) -> (Int,Int)? {
        func pair(_ r: Int, _ kind: NumericOperation) -> (Int,Int)? {
            guard case .binary(let op,let a,let b) = ops[r], op == kind else { return nil }
            return (a,b)
        }
        func input(_ r: Int, _ op: NumericOperation, _ constant: Double) -> Int? {
            guard let (a,b) = pair(r,op), case .literal(let n) = ops[b], n == constant else { return nil }
            return a
        }
        guard let (high,low) = pair(result,.bitOr), let (sumHigh,shift) = pair(high,.left),
              case .literal(let width) = ops[shift], let k = Int(exactly:width), (1...30).contains(k) else { return nil }
        let mask = Double((1 << k)-1)
        guard let sumLow = input(low,.bitAnd,mask), let (loA,loB) = pair(sumLow,.add),
              let a = input(loA,.bitAnd,mask), let b = input(loB,.bitAnd,mask),
              case .argument(let x) = ops[a], case .argument(let y) = ops[b],
              let (upper,carry) = pair(sumHigh,.add), input(carry,.right,width) == sumLow,
              let (hiA,hiB) = pair(upper,.add), input(hiA,.right,width) == a,
              input(hiB,.right,width) == b else { return nil }
        // Even discarded arithmetic can coerce an object. Retain every
        // argument type guard required by the original numeric evaluator.
        for case .argument(let i) in ops where i != x && i != y { return nil }
        return (x,y)
    }

    struct Linked {
        let function: NumericFunction
        let reads: ScalarReads
        let realmID: Int
    }

    private init(ops: [Op], result: Int, cost: Int) {
        self.ops = ops
        self.result = result
        self.cost = cost
        calls = []
    }

    func executable(in realm: JavaScriptRealm, closure: Closure, depth: Int, budget: Int, reads: ScalarReads?) -> NumericFunction? {
        if calls.isEmpty { return self }
        // A surrounding result cache needs all nested binding dependencies.
        guard depth == 0, reads == nil else { return nil }
        if let linked = closure.linkedNumeric, linked.realmID == realm.activeRealm, linked.reads.valid(in:realm) {
            return linked.function
        }
        guard closure.numericLinkDelay == 0 else {
            closure.numericLinkDelay -= 1
            return nil
        }
        let linked = link(in:realm, closure:closure, budget:budget)
        closure.linkedNumeric = linked
        // Retry occasionally because JS can replace an ineligible function.
        if linked == nil { closure.numericLinkDelay = 32 }
        return linked?.function
    }

    // Substitute each callee's parameters with its caller's registers. All
    // binding resolution is side-effect-free; accessors, with, and foreign
    // realms keep the ordinary call path. The plan owns no guest functions.
    private func link(in realm: JavaScriptRealm, closure: Closure, budget: Int) -> Linked? {
        var flat: [Op] = []
        var cost = 0
        let reads = ScalarReads()
        func expand(_ body: NumericFunction, owner: Closure, inputs: [Int]?, depth: Int) -> Int? {
            guard depth <= 4, body.cost <= budget - cost else { return nil }
            cost += body.cost
            var registers: [Int] = []
            registers.reserveCapacity(body.ops.count)
            for op in body.ops {
                let mapped: Op
                switch op {
                case .argument(let index):
                    if let inputs {
                        guard inputs.indices.contains(index) else { return nil }
                        registers.append(inputs[index])
                        continue
                    }
                    mapped = op
                case .literal: mapped = op
                case .negate(let input): mapped = .negate(registers[input])
                case .complement(let input): mapped = .complement(registers[input])
                case .binary(let op, let lhs, let rhs): mapped = .binary(op, registers[lhs], registers[rhs])
                case .wordAdd(let lhs, let rhs): mapped = .wordAdd(registers[lhs],registers[rhs])
                case .call(let i):
                    let call = body.calls[i]
                    guard case .object(let id) = realm.scalarBinding(call.name, environment:owner.environment, reads:reads),
                          reads.cacheable, let callee = realm.heap.read(id, { object -> Closure? in
                              guard object.realmID == realm.activeRealm, object.proxy == nil, object.bound == nil,
                                    object.classDefinition == nil, object.nativeClosure == nil, !object.masqueradesAsUndefined else { return nil }
                              return object.closure
                          }), callee.function.preparation.called, let numeric = callee.function.body.scalarFunction?.numeric else { return nil }
                    reads.add(realm.heap.observe(id))
                    guard let output = expand(numeric, owner:callee, inputs:call.inputs.map { registers[$0] }, depth:depth+1) else { return nil }
                    registers.append(output)
                    continue
                }
                registers.append(flat.count)
                flat.append(mapped)
            }
            return registers[body.result]
        }
        guard let result = expand(self, owner:closure, inputs:nil, depth:0) else { return nil }
        return Linked(function:NumericFunction(ops:flat, result:result, cost:cost), reads:reads, realmID:realm.activeRealm)
    }

    // Reuse the caller's registers for arguments when the entire callee
    // has already been linked and guarded. No guest activation is created.
    func inline(arguments: [Int], emit: (NumericBlock.Op) -> Int) -> Int? {
        var registers: [Int] = []
        registers.reserveCapacity(ops.count)
        for op in ops {
            let r: Int
            switch op {
            case .argument(let i):
                guard i < arguments.count else { return nil }
                r = arguments[i]
            case .literal(let n): r = emit(.literal(n))
            case .negate(let a): r = emit(.negate(registers[a]))
            case .complement(let a): r = emit(.complement(registers[a]))
            case .wordAdd(let a,let b): r = emit(.wordAdd(registers[a],registers[b]))
            case .binary(let op,let a,let b): r = emit(.binary(op,registers[a],registers[b]))
            case .call: return nil
            }
            registers.append(r)
        }
        return registers[result]
    }

    func call(_ arguments: [Value], registers: inout [Double]) -> Value? {
        evaluate(registers:&registers) { index in
            guard index < arguments.count, case .number(let n) = arguments[index] else { return nil }
            return n
        }.map(Value.number)
    }

    func evaluate(registers: inout [Double], argument: (Int) -> Double?) -> Double? {
        if registers.count < ops.count {
            registers.append(contentsOf: repeatElement(0, count:ops.count - registers.count))
        }
        for (i, op) in ops.enumerated() {
            switch op {
            case .argument(let index):
                guard let value = argument(index) else { return nil }
                registers[i] = value
            case .literal(let n): registers[i] = n
            case .call: return nil // Only a fully linked program can execute calls.
            case .negate(let input): registers[i] = -registers[input]
            case .complement(let input): registers[i] = Double(~Int32(bitPattern:uint32(registers[input])))
            case .wordAdd(let lhs, let rhs):
                registers[i] = Double(Int32(bitPattern:uint32(registers[lhs]) &+ uint32(registers[rhs])))
            case .binary(let op, let lhs, let rhs):
                registers[i] = op.numberResult(registers[lhs],registers[rhs])
            }
        }
        return registers[result]
    }
}

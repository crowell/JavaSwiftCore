// An early return guarded only by reads of arguments and ordinary data can
// bypass activation setup. Replay the original code if any guard needs a
// getter, a shared element, or another operation observable by the guest.
struct GuardedReturn {
    private enum Read {
        case argument(Int), path(AccessPath), literal(Value)
    }
    private struct Operand {
        let read: Read
        var negations = 0
    }
    private struct Check {
        let operand: Operand
        let truth: Bool
    }

    struct FieldCondition {
        let argument: Int
        let site: HeapStorage.MemberSite
        let requiredTruth: Bool
        let result: Value
    }
    let fieldCondition: FieldCondition?
    private let checks: [Check]
    private let result: Operand
    private let parameters: [Int:Int]
    let cost: Int

    init?(_ code: [Instruction], layout: SimpleActivation) {
        guard (4...768).contains(code.count), code.prefix(16).contains(where:{
            if case .jumpIfFalse = $0 { true } else { false }
        }) else { return nil }
        var parameters: [Int:Int] = [:], remaining = 96
        for (index,slot) in layout.parameterSlots.enumerated() { parameters[slot] = index }

        // Follow forward branches only. A path with an unsupported effect
        // cannot be a candidate, even when its writes are later overwritten.
        typealias Result = (checks:[Check], result:Operand, cost:Int)
        func trace(_ start: Int, _ top: Operand?, _ checks: [Check], _ spent: Int) -> Result? {
            var pc = start, operand = top, cost = spent
            while code.indices.contains(pc), remaining > 0, checks.count <= 8 {
                remaining -= 1
                let current = pc
                pc += 1
                cost += 1
                switch code[current] {
                case .clearCompletion: break
                case .localValue, .thisValue:
                    guard operand == nil else { return nil }
                    if let path = AccessPath(code,at:current), !path.callee {
                        operand = Operand(read:.path(path))
                        pc = current+path.length
                        cost += path.cost-1
                    } else if case .localValue(_,_,let slot) = code[current], let index = parameters[slot],
                              pc < code.count, case .read = code[pc] {
                        operand = Operand(read:.argument(index))
                        pc += 1
                    } else { return nil }
                case .push(let value):
                    guard operand == nil else { return nil }
                    operand = Operand(read:.literal(value))
                case .unary("!"):
                    guard operand != nil else { return nil }
                    operand?.negations += 1
                case .jump(let dest):
                    guard dest >= pc else { return nil }
                    pc = dest
                case .jumpIfFalse(let dest):
                    guard dest >= pc, let condition = operand else { return nil }
                    if let done = trace(dest,nil,checks+[Check(operand:condition,truth:false)],cost) { return done }
                    return trace(pc,nil,checks+[Check(operand:condition,truth:true)],cost)
                case .shortCircuit(let op,let dest):
                    guard (op == "||" || op == "&&"), dest >= pc, let condition = operand else { return nil }
                    let skip = op == "||"
                    if let done = trace(pc,nil,checks+[Check(operand:condition,truth:!skip)],cost) { return done }
                    return trace(dest,condition,checks+[Check(operand:condition,truth:skip)],cost)
                case .finishReturn:
                    guard let operand, !checks.isEmpty,
                          checks.contains(where:{ if case .path = $0.operand.read { true } else { false } }) else { return nil }
                    return (checks,operand,cost)
                default: return nil
                }
            }
            return nil
        }
        guard let plan = trace(0,nil,[],0) else { return nil }
        self.checks = plan.checks
        self.result = plan.result
        self.cost = plan.cost
        self.parameters = parameters
        if plan.checks.count == 1, let check = plan.checks.first,
           case .path(let field) = check.operand.read, let member = field.singleLocalMember,
           let index = parameters[member.slot], case .literal(let value) = plan.result.read,
           plan.result.negations == 0 {
            fieldCondition = FieldCondition(argument:index,site:HeapStorage.MemberSite(member.key),
                requiredTruth:check.truth != (check.operand.negations % 2 == 1),result:value)
        } else { fieldCondition = nil }

    }

    func call(_ arguments: [Value], receiver: Value?, in realm: JavaScriptRealm) -> Value? {
        func argument(_ index: Int) -> Value { index < arguments.count ? arguments[index] : .undefined }
        func read(_ operand: Operand) -> Value? {
            let value: Value
            switch operand.read {
            case .argument(let index): value = argument(index)
            case .literal(let constant): value = constant
            case .path(let path):
                guard let (v,_) = path.read(valueAt:{ parameters[$0].map(argument) },receiver:receiver,
                                            realm:realm) else { return nil }
                value = v
            }
            guard operand.negations != 0 else { return value }
            return .bool(value.booleanValue(in:realm) != (operand.negations % 2 == 1))
        }
        for check in checks {
            guard let value = read(check.operand), value.booleanValue(in:realm) == check.truth else { return nil }
        }
        return read(result)
    }
}

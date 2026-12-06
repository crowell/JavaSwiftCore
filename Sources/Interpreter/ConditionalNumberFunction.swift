// Forward branches in parameter-only helpers can share an unboxed operand stack.
// Check types at every control-flow join before installing the program.
struct ConditionalNumberFunction {
    private enum Kind { case number, boolean }
    enum Op {
        case argument(Int,Int), literal(Int,Double), binary(Int,NumericOperation)
        case negate(Int), complement(Int), jump(Int), whenFalse(Int,Int), finish(Int), skip
    }
    let ops: [Op]
    let depth: Int
    var maximumCost: Int { ops.count }

    init?(_ code: [Instruction], parameters: Parameters) {
        guard code.count <= 128, code.contains(where:{ if case .jumpIfFalse = $0 { true } else { false } }) else { return nil }
        let names = parameters.names.map { Units($0.utf16) }
        var states: [Int:[Kind]] = [0:[]]
        var ops = [Op](repeating:.skip,count:code.count)
        var maxDepth = 0
        func merge(_ stack: [Kind], at target: Int) -> Bool {
            guard code.indices.contains(target) else { return false }
            if let previous = states[target] { return previous == stack }
            states[target] = stack
            return true
        }
        for (pc,instruction) in code.enumerated() {
            guard var stack = states[pc] else { continue }
            let slot = stack.count
            switch instruction {
            case .localValue(_,let key,_):
                guard let index = names.lastIndex(of:key) else { return nil }
                ops[pc] = .argument(slot,index)
                stack.append(.number)
            case .push(.number(let value)):
                ops[pc] = .literal(slot,value)
                stack.append(.number)
            case .arithmetic(let operation):
                guard stack.popLast() == .number, stack.popLast() == .number else { return nil }
                ops[pc] = .binary(stack.count,operation)
                switch operation {
                case .less,.lessEqual,.greater,.greaterEqual,.equal,.unequal,.strictEqual,.strictUnequal: stack.append(.boolean)
                default: stack.append(.number)
                }
            case .unary("-"),.unary("~"):
                guard stack.last == .number else { return nil }
                if case .unary("-") = instruction { ops[pc] = .negate(slot-1) }
                else { ops[pc] = .complement(slot-1) }
            case .jump(let target):
                guard target > pc, merge(stack,at:target) else { return nil }
                ops[pc] = .jump(target)
                continue
            case .jumpIfFalse(let target):
                guard stack.popLast() != nil, target > pc, merge(stack,at:target) else { return nil }
                ops[pc] = .whenFalse(stack.count,target)
            case .finishReturn:
                guard stack.last == .number else { return nil }
                ops[pc] = .finish(slot-1)
                continue
            case .read:
                guard pc > 0, case .localValue = code[pc-1] else { return nil }
            case .clearCompletion: break
            default: return nil
            }
            maxDepth = max(maxDepth,stack.count)
            guard merge(stack,at:pc+1) else { return nil }
        }
        self.ops = ops
        depth = maxDepth
    }
}

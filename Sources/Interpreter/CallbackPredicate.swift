// A wrapper can fall through without executing its body when its callback
// returns a falsy value. Only use this plan when both the argument evaluation
// and the callback's early return can complete without observable effects.
final class CallbackPredicate {
    private enum Input {
        case path(AccessPath), argument(Int), literal(Value)
    }
    let callback: Int
    let rest: Int?
    let cost: Int
    let afterCall: Int
    let callCost: Int
    private let inputs: [Input]
    private let parameters: [Int: Int]

    init?(_ code: [Instruction], layout: SimpleActivation) {
        guard (6...256).contains(code.count) else { return nil }
        var pc = 0, charge = 0
        if case .clearCompletion = code[0] { pc += 1; charge += 1 }
        guard case .identifierCallee(let name, _, let slot?) = code[pc], name != "eval",
              let callback = layout.parameterSlots.firstIndex(of:slot),
              case .prepareCall = code[pc+1] else { return nil }
        self.callback = callback
        pc += 2
        charge += 1
        var arguments: [Input] = []
        while pc < code.count && arguments.count < 12 {
            if let path = AccessPath(code,at:pc), !path.callee {
                arguments.append(.path(path))
                pc += path.length
                charge += path.cost
            } else if case .localValue(_,_,let index) = code[pc], pc+1 < code.count,
                      case .read = code[pc+1], let position = layout.parameterSlots.firstIndex(of:index) {
                arguments.append(.argument(position))
                pc += 2
                charge += 1
            } else if case .push(let literal) = code[pc] {
                arguments.append(.literal(literal))
                pc += 1
                charge += 1
            } else { break }
        }
        guard pc < code.count else { return nil }
        if case .argumentList(let n) = code[pc], pc+4 < code.count, n == arguments.count,
           case .forwardRestArguments(_,let skip,_) = code[pc+1],
           case .read = code[pc+2], case .appendArgument(true) = code[pc+3],
           case .call(-1,false) = code[pc+4] {
            rest = skip
            pc += 5
            charge += 4
        } else if case .call(let n,false) = code[pc], n == arguments.count, layout.restSlot == nil {
            rest = nil
            pc += 1
            charge += 1
        } else { return nil }
        afterCall = pc
        callCost = charge
        // The callback may be the condition itself, or its result may first be
        // bound to a fresh local and then read back as the condition.
        if pc < code.count, case .initialize(let name) = code[pc] {
            let key = Units(name.utf16)
            guard let slot = layout.slots[key], !layout.parameterSlots.contains(slot), layout.restSlot != slot else { return nil }
            pc += 1
            charge += 1
            if pc < code.count, case .clearCompletion = code[pc] { pc += 1; charge += 1 }
            guard pc+1 < code.count, case .localValue(_,_,slot) = code[pc], case .read = code[pc+1] else { return nil }
            pc += 2
            charge += 1
        }
        guard pc < code.count, case .jumpIfFalse(let exit) = code[pc], exit == code.count else { return nil }
        parameters = Dictionary(uniqueKeysWithValues:layout.parameterSlots.enumerated().map { ($0.element,$0.offset) })
        inputs = arguments
        cost = charge + 1
    }

    // The spread has already been proved to use the intrinsic iterator.
    // A callback that only needs the first input can ignore its tail.
    func singleInput(_ arguments: RegisterFunction.Arguments, receiver: Value?, in realm: JavaScriptRealm) -> Value? {
        guard inputs.count == 1, case .path(let path) = inputs[0] else { return nil }
        return path.read(valueAt:{ slot in
            guard let index = parameters[slot], index != callback else { return nil }
            return index < arguments.count ? arguments[index] : .undefined
        },receiver:receiver,realm:realm)?.0
    }

    func callArguments(_ arguments: RegisterFunction.Arguments, receiver: Value?, in realm: JavaScriptRealm, into values: inout [Value], borrowingCallback: Bool = false) -> Bool {
        func argument(_ i: Int) -> Value { i < arguments.count ? arguments[i] : .undefined }
        let tailCount = rest.map { max(0,arguments.count-$0) } ?? 0
        guard tailCount <= 100_000 - inputs.count else { return false }
        values.reserveCapacity(inputs.count + tailCount)
        for input in inputs {
            let value: Value
            switch input {
            case .literal(let literal): value = literal
            case .argument(let index):
                if borrowingCallback && index == callback { return false }
                value = argument(index)
            case .path(let path):
                guard let (v,_) = path.read(valueAt:{ slot in
                    guard let index = parameters[slot], !borrowingCallback || index != callback else { return nil }
                    return argument(index)
                },receiver:receiver,realm:realm) else { return false }
                value = v
            }
            values.append(value)
        }
        if let rest, rest < arguments.count {
            for index in rest..<arguments.count { values.append(arguments[index]) }
        }
        return true
    }
}

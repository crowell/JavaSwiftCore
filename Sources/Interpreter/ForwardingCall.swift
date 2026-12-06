// The ordinary call still owns the caller, exception site and proper tail call.
// Collect an unobservable prefix of operand reads before entering it.
struct ForwardingCall {
    private enum Input {
        case slot(Int), captured(Units), literal(Value), receiver, path(AccessPath)
    }
    private let target: Input
    private let method: Bool
    private let inputs: [Input]
    private let parameterIndices: [Int?]
    let callPC, cost: Int

    init?(_ code: [Instruction], tails: Set<Int>, layout: SimpleActivation) {
        guard !tails.isEmpty, (4...96).contains(code.count) else { return nil }
        var pc = 0, cost = 0
        func input() -> Input? {
            guard code.indices.contains(pc) else { return nil }
            if let path = AccessPath(code,at:pc), !path.callee {
                pc += path.length
                cost += path.cost
                return .path(path)
            }
            cost += 1
            switch code[pc] {
            case .localValue(_,_,let slot):
                guard pc+1 < code.count, case .read = code[pc+1] else { return nil }
                pc += 2
                return .slot(slot)
            case .readIdentifier(_,let site):
                guard pc+1 < code.count, case .read = code[pc+1], layout.slots[site.key] == nil else { return nil }
                pc += 2
                return .captured(site.key)
            case .push(let value):
                pc += 1
                return .literal(value)
            case .thisValue:
                pc += 1
                return .receiver
            default: return nil
            }
        }
        if case .identifierCallee(let name,let site,let slot) = code[0] {
            guard name != "eval", case .prepareCall = code[1] else { return nil }
            if let slot { target = .slot(slot) }
            else {
                guard layout.slots[site.key] == nil else { return nil }
                target = .captured(site.key)
            }
            pc = 2
            cost = 1
            method = false
        } else if let path = AccessPath(code,at:0), path.callee {
            target = .path(path)
            pc = path.length
            cost = path.cost
            method = true
        } else { return nil }
        var inputs: [Input] = []
        while code.indices.contains(pc) {
            if case .call(let count,false) = code[pc] {
                guard count == inputs.count, tails.contains(pc) else { return nil }
                var positions = [Int?](repeating:nil,count:layout.slots.count)
                for (index,slot) in layout.parameterSlots.enumerated() { positions[slot] = index }
                parameterIndices = positions
                self.inputs = inputs
                self.cost = cost + 1
                callPC = pc
                return
            }
            guard inputs.count < 12, let next = input() else { return nil }
            inputs.append(next)
        }
        return nil
    }

    func prepare(in realm: JavaScriptRealm, environment: ScopeHandle, receiver: Value?)
        -> (target: Value, receiver: Value, arguments: [Value])? {
        prepare(in:realm, environment:environment, receiver:receiver) { realm.scopes[environment].values[slot:$0] }
    }

    func prepare(in realm: JavaScriptRealm, closure: Closure, arguments: [Value], receiver: Value?)
        -> (target: Value, receiver: Value, arguments: [Value])? {
        prepare(in:realm, environment:closure.environment, receiver:receiver) { slot in
            guard parameterIndices.indices.contains(slot), let index = parameterIndices[slot] else { return nil }
            return index < arguments.count ? arguments[index] : .undefined
        }
    }

    private func prepare(in realm: JavaScriptRealm, environment: ScopeHandle, receiver: Value?,
                         slot: (Int) -> Value?) -> (target: Value, receiver: Value, arguments: [Value])? {
        func read(_ input: Input) -> (Value,Value)? {
            let value: Value?
            switch input {
            case .path(let path):
                return path.read(valueAt:slot,receiver:receiver,realm:realm)
            case .captured(let key): value = realm.scalarBinding(key,environment:environment)
            case .slot(let index): value = slot(index)
            case .receiver: value = receiver
            case .literal(let literal): value = literal
            }
            guard let value else { return nil }
            return (value,.undefined)
        }
        guard let (function,base) = read(target) else { return nil }
        var arguments: [Value] = []
        arguments.reserveCapacity(inputs.count)
        for operand in inputs {
            guard let (value,_) = read(operand) else { return nil }
            arguments.append(value)
        }
        return (function,method ? base : .undefined,arguments)
    }
}

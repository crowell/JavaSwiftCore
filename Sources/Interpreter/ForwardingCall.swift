// The ordinary call still owns the caller, exception site and proper tail call.
// Collect an unobservable prefix of operand reads before entering it.
struct ForwardingCall {
    private enum Input {
        case slot(Int), captured(ScopeStorage.ReadSite), literal(Value), receiver, path(AccessPath)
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
                return .captured(ScopeStorage.ReadSite(site.key))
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
                target = .captured(ScopeStorage.ReadSite(site.key))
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

    // Project a pure method forwarder onto the receiver of the next
    // call. A parameter or a literal cannot have a read effect. A captured
    // name is equally safe only when it belongs to the enclosing parameters.
    struct Projection {
        let target: AccessPath
        let parameter: Int
        let cost: Int
        let captures: [Int?]
        let receiverArguments: [Int]
    }

    func projection(captures: [Units:Int]) -> Projection? {
        guard case .path(let path) = target, let field = path.singleLocalMember,
              let index = parameterIndices[field.slot] else { return nil }
        var positions: [Int?] = [], receivers: [Int] = []
        for (i,input) in inputs.enumerated() {
            switch input {
            case .slot(let slot):
                guard parameterIndices[slot] != nil else { return nil }
            case .captured(let site):
                guard let position = captures[site.key] else { return nil }
                positions.append(position)
                continue
            case .receiver: receivers.append(i)
            case .literal: break
            case .path: return nil
            }
            positions.append(nil)
        }
        return Projection(target:path,parameter:index,cost:cost,captures:positions,receiverArguments:receivers)
    }

    func prepare(in realm: JavaScriptRealm, environment: ScopeHandle, receiver: Value?)
        -> (target: Value, receiver: Value, arguments: [Value])? {
        var arguments: [Value] = []
        guard let call = prepare(in:realm,receiver:receiver,into:&arguments,
                                 captured:{ realm.scopes.read($0,from:environment,in:realm) },
                                 slot:{ realm.scopes[environment].values[slot:$0] }) else { return nil }
        return (call.target,call.receiver,arguments)
    }

    func prepare(in realm: JavaScriptRealm, closure: Closure, arguments: [Value], receiver: Value?)
        -> (target: Value, receiver: Value, arguments: [Value])? {
        var values: [Value] = []
        guard let call = prepare(in:realm,closure:closure,arguments:arguments,receiver:receiver,into:&values) else { return nil }
        return (call.target,call.receiver,values)
    }

    func prepare(in realm: JavaScriptRealm, closure: Closure, arguments: [Value], receiver: Value?, into output: inout [Value])
        -> (target: Value, receiver: Value)? {
        prepare(in:realm,arguments:arguments,receiver:receiver,into:&output) {
            realm.scopes.read($0,from:closure.environment,in:realm)
        }
    }

    func prepare(in realm: JavaScriptRealm, arguments: [Value], receiver: Value?, into output: inout [Value],
                 captured: (ScopeStorage.ReadSite) -> Value?) -> (target: Value, receiver: Value)? {
        prepare(in:realm,receiver:receiver,into:&output,captured:captured) { slot in
            guard parameterIndices.indices.contains(slot), let index = parameterIndices[slot] else { return nil }
            return index < arguments.count ? arguments[index] : .undefined
        }
    }

    private func prepare(in realm: JavaScriptRealm, receiver: Value?, into arguments: inout [Value],
                         captured: (ScopeStorage.ReadSite) -> Value?, slot: (Int) -> Value?) -> (target: Value, receiver: Value)? {
        func read(_ input: Input) -> (Value,Value)? {
            let value: Value?
            switch input {
            case .path(let path):
                return path.read(valueAt:slot,receiver:receiver,realm:realm)
            case .captured(let site): value = captured(site)
            case .slot(let index): value = slot(index)
            case .receiver: value = receiver
            case .literal(let literal): value = literal
            }
            guard let value else { return nil }
            return (value,.undefined)
        }
        guard let (function,base) = read(target) else { return nil }
        arguments.removeAll(keepingCapacity:true)
        arguments.reserveCapacity(inputs.count)
        for operand in inputs {
            guard let (value,_) = read(operand) else { return nil }
            arguments.append(value)
        }
        return (function,method ? base : .undefined)
    }
}

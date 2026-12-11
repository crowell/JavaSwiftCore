// Compile straight-line construction into an ordered list of field reads.
// A factory can extend a constructor's list while the instance is still
// private. Resolve every input and validate the prototype chain before
// publishing anything, so an observable operation can run in the normal VM.
final class ObjectConstruction {
    private enum Input {
        case parameter(Int), literal(Value), captured(ScopeStorage.ReadSite, HeapStorage.MemberSite?)

        func read(_ arguments: [Value], environment: ScopeHandle, in realm: JavaScriptRealm) -> Value? {
            switch self {
            case .parameter(let i): return i < arguments.count ? arguments[i] : .undefined
            case .literal(let v): return v
            case .captured(let binding,let field):
                guard let base = realm.scopes.read(binding,from:environment,in:realm) else { return nil }
                guard let field else { return base }
                guard case .object(let id) = base,
                      case .value(let value) = realm.heap.member(id,at:field,realm:realm.activeRealm) else { return nil }
                return value
            }
        }
    }

    private struct Factory {
        let target: ScopeStorage.ReadSite
        let arguments: [Input]
    }
    private let factory: Factory?
    private let fields: [(PropertyKey,Input)]
    private enum Element { case parameter(Int), literal(Value) }
    private struct ArrayField {
        let index: Int
        let elements: [Element]
    }
    private let arrays: [ArrayField]
    private let cost: Int
    private static let prototypeKey = PropertyKey.string(Units("prototype".utf16))

    init?(_ code: [Instruction], layout: SimpleActivation, strict: Bool) {
        guard let first = code.first, code.count <= 256 else { return nil }
        var pc = 0, cost = 0
        func input() -> Input? {
            guard pc < code.count else { return nil }
            cost += 1
            switch code[pc] {
            case .push(let value): pc += 1; return .literal(value)
            case .localValue(_,_,let slot) where pc+1 < code.count:
                guard case .read = code[pc+1], let i = layout.parameterSlots.lastIndex(of:slot) else { return nil }
                pc += 2
                return .parameter(i)
            case .readIdentifier(_,let site) where pc+1 < code.count:
                guard strict, case .read = code[pc+1], layout.slots[site.key] == nil else { return nil }
                pc += 2
                let binding = ScopeStorage.ReadSite(site.key)
                if pc+2 < code.count, case .memberValue(let key,false) = code[pc],
                   case .indexedValue = code[pc+1], case .read = code[pc+2] {
                    pc += 3
                    cost += 1
                    return .captured(binding,HeapStorage.MemberSite(key))
                }
                return .captured(binding,nil)
            default: return nil
            }
        }

        let result: Int?
        switch first {
        case .thisValue:
            factory = nil
            result = nil
        case .identifierCallee(let name,let site,nil):
            guard strict, name != "eval", layout.slots[site.key] == nil, code.count >= 6,
                  case .prepareCall = code[1] else { return nil }
            pc = 2
            var arguments: [Input] = []
            while pc < code.count {
                if case .call = code[pc] { break }
                guard arguments.count < 12, let value = input() else { return nil }
                arguments.append(value)
            }
            guard pc+1 < code.count, case .call(let n,true) = code[pc], n == arguments.count,
                  case .initialize(let local) = code[pc+1], let slot = layout.slots[Units(local.utf16)],
                  !layout.parameterSlots.contains(slot) else { return nil }
            factory = Factory(target:ScopeStorage.ReadSite(site.key),arguments:arguments)
            result = slot
            pc += 2
            cost += 3
        default: return nil
        }

        var arrays: [ArrayField] = []
        var fields: [(PropertyKey,Input)] = []
        while pc < code.count {
            if let result {
                guard pc+2 < code.count, case .localValue(_,_,result) = code[pc], case .read = code[pc+1] else { return nil }
                pc += 2
                if case .finishReturn = code[pc], pc+1 == code.count { cost += 2; break }
            } else {
                guard case .thisValue = code[pc] else { return nil }
                pc += 1
            }
            guard pc+1 < code.count, case .push(.string(let key)) = code[pc],
                  case .property = code[pc+1], arrayIndex(key) == nil else { return nil }
            pc += 2
            let value: Input
            if pc < code.count, case .array = code[pc] {
                // Only constant and parameter reads are infallible. Captured
                // values, spreads and elisions retain ordinary VM semantics.
                var elements: [Element] = []
                pc += 1
                cost += 1
                while pc < code.count {
                    if case .assign = code[pc] { break }
                    guard let element = input(), pc < code.count, case .arrayElement(true) = code[pc] else { return nil }
                    switch element {
                    case .parameter(let i): elements.append(.parameter(i))
                    case .literal(let v): elements.append(.literal(v))
                    case .captured: return nil
                    }
                    pc += 1
                    cost += 1
                }
                arrays.append(ArrayField(index:fields.count,elements:elements))
                value = .literal(.undefined)
            } else {
                guard let field = input() else { return nil }
                value = field
            }
            guard pc+1 < code.count, case .assign = code[pc],
                  case .complete = code[pc+1] else { return nil }
            fields.append((.string(key),value))
            pc += 2
            cost += 5
        }
        guard !fields.isEmpty, result == nil || pc == code.count-1 else { return nil }
        self.arrays = arrays
        self.fields = fields
        self.cost = cost
    }

    // Remember only the write layout, never a guest object or an input
    // value. Same-name writes replace a field without moving its key.
    private struct Layout {
        let root: FieldLayout
        let prototype: Int
        let witnesses: [ReadWitness]
        let prefix: ObjectConstruction?
        let shape: FieldLayout
        let offsets: [Int]
    }
    private var cached: Layout?

    private func layout(for prototype: Int, prefix: ObjectConstruction?, heap: HeapStorage) -> Layout? {
        if let cached, cached.root === heap.emptyLayout, cached.prototype == prototype,
           cached.prefix === prefix, cached.witnesses.allSatisfy(\.valid) { return cached }
        var shape = heap.emptyLayout, offsets: [Int] = []
        for (key,_) in (prefix?.fields ?? []) + fields {
            if let offset = shape.offsets[key] { offsets.append(offset) }
            else {
                guard let next = shape.adding(key) else { return nil }
                offsets.append(shape.keys.count)
                shape = next
            }
        }
        var cursor: Int? = prototype, guards: [ReadWitness] = []
        while let id = cursor {
            guard guards.count < 8, heap.permitsNewFields(id,keys:shape.keys) else { return nil }
            guards.append(heap.observe(id))
            cursor = heap.read(id) { $0.prototype }
        }
        let layout = Layout(root:heap.emptyLayout,prototype:prototype,witnesses:guards,prefix:prefix,shape:shape,offsets:offsets)
        cached = layout
        return layout
    }

    func run(in realm: JavaScriptRealm, closure: Closure, id: Int, arguments: [Value],
             construct: Bool, budget: Int) -> (Value,Int)? {
        guard (factory == nil) == construct, cost <= budget else { return nil }
        let constructor: Int, prefix: ObjectConstruction?, environment: ScopeHandle
        var parameters: [Value] = []
        if let factory {
            guard case .object(let target) = realm.scopes.read(factory.target,from:closure.environment,in:realm),
                  let ctor = realm.heap.read(target,{ $0.closure }), ctor.function.preparation.constructed,
                  let stores = ctor.function.body.construction, stores.factory == nil, stores.arrays.isEmpty,
                  stores.cost <= budget-cost else { return nil }
            constructor = target
            prefix = stores
            environment = ctor.environment
            for input in factory.arguments {
                guard let v = input.read(arguments,environment:closure.environment,in:realm) else { return nil }
                parameters.append(v)
            }
        } else {
            constructor = id
            prefix = nil
            environment = closure.environment
        }
        guard let prototype = realm.heap.read(constructor,{ object -> Int? in
            guard object.realmID == realm.activeRealm, object.closure?.function.constructible == true,
                  object.proxy == nil, object.bound == nil, object.nativeClosure == nil,
                  object.specializedStorage == nil, !object.masqueradesAsUndefined,
                  object.accessors[Self.prototypeKey] == nil,
                  case .object(let prototype) = object.values[Self.prototypeKey] else { return nil }
            if let cls = object.classDefinition {
                guard !cls.derived, cls.instance.initializers.isEmpty, cls.instance.methods.isEmpty else { return nil }
            }
            return prototype
        }), let layout = layout(for:prototype,prefix:prefix,heap:realm.heap) else { return nil }
        var values = [Value](repeating:.undefined,count:layout.shape.keys.count)
        var index = 0
        if let prefix {
            for (_,input) in prefix.fields {
                guard let v = input.read(parameters,environment:environment,in:realm) else { return nil }
                values[layout.offsets[index]] = v
                index += 1
            }
        }
        for (_,input) in fields {
            guard let v = input.read(arguments,environment:closure.environment,in:realm) else { return nil }
            values[layout.offsets[index]] = v
            index += 1
        }
        // Validate all potentially observable reads before allocating. Do
        // not restore a value overwritten by a later field assignment.
        if !arrays.isEmpty {
            guard arrays.count < realm.heap.maximumLiveObjects-realm.heap.liveCount else { return nil }
            let start = index-fields.count
            for field in arrays {
                let slot = layout.offsets[start+field.index]
                if layout.offsets[(start+field.index+1)...].contains(slot) { continue }
                let elements = field.elements.map { input -> Value in
                    switch input {
                    case .literal(let v): return v
                    case .parameter(let i): return i < arguments.count ? arguments[i] : .undefined
                    }
                }
                values[slot] = realm.makeArray(elements)
            }
        }
        var instance = HeapObject(prototype:prototype)
        instance.values = PropertyStorage(layout:layout.shape,fields:values)
        return (realm.allocate(instance),cost + (prefix?.cost ?? 0))
    }
}

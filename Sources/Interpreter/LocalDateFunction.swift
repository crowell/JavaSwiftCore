// Scalar replacement for nonescaping Date objects in straight-line code.
// Only numeric operations on the actual built-in constructor and methods
// qualify. Changes to a binding, method, or prototype take the ordinary path.
struct LocalDateFunction {
    private enum Method: String, Hashable {
        case setTime, getTime, valueOf, getTimezoneOffset
    }
    private enum Operand {
        case node(Int), local(Units), date(Int), method(Method,Int)
    }
    private enum Node {
        case number(Double), argument(Int), binding(Units)
        case checkConstructor(Int), checkMethod(Units, String), clip(Int), offset(Int)
    }
    private let nodes: [Node]
    private let result: Int
    let cost: Int

    init?(_ code: [Instruction], layout: SimpleActivation, parameters: Parameters) {
        guard code.count < 80, code.contains(where: { if case .call(1, construct:true) = $0 { true } else { false } }) else { return nil }
        var nodes: [Node] = [], stack: [Operand] = [], dates: [Int] = []
        var locals: [Units:Operand] = [:], methods = Set<Method>()
        func append(_ node: Node) -> Int { nodes.append(node); return nodes.count-1 }
        for (i,name) in parameters.names.enumerated() { locals[Units(name.utf16)] = .node(append(.argument(i))) }
        var pc = 0, answer: Int?
        while pc < code.count && answer == nil {
            let op = code[pc]; pc += 1
            switch op {
            case .push(.number(let n)): stack.append(.node(append(.number(n))))
            case .name(let name), .bindingReference(let name, _):
                let key = Units(name.utf16)
                guard layout.kinds[key] == .variable || layout.kinds[key] == .mutable && locals[key] != nil else { return nil }
                stack.append(.local(key))
            case .localValue(_,let key,_):
                guard let local = locals[key] else { return nil }
                stack.append(local); pc += 1
            case .readIdentifier(_,let site),.identifierCallee(_,let site,_):
                let key = site.key
                let operand: Operand
                if layout.slots[key] != nil {
                    guard let local = locals[key] else { return nil }
                    operand = local
                } else { operand = .node(append(.binding(key))) }
                stack.append(operand); pc += 1
            case .memberValue(let key,true):
                guard case .date(let id) = stack.popLast(), let m = Method(rawValue:String(decoding:key,as:UTF16.self)) else { return nil }
                if methods.insert(m).inserted { _ = append(.checkMethod(key, "Date.prototype." + m.rawValue)) }
                stack.append(.method(m,id)); pc += 2
            case .call(1,construct:true):
                guard case .node(let value) = stack.popLast(), case .node(let callee) = stack.popLast() else { return nil }
                _ = append(.checkConstructor(callee))
                stack.append(.date(dates.count)); dates.append(append(.clip(value)))
            case .call(1,construct:false):
                guard case .node(let value) = stack.popLast(), case .method(.setTime,let id) = stack.popLast() else { return nil }
                let clipped = append(.clip(value))
                dates[id] = clipped; stack.append(.node(clipped))
            case .call(0,construct:false):
                guard case .method(let method,let id) = stack.popLast(), method != .setTime else { return nil }
                stack.append(.node(method == .getTimezoneOffset ? append(.offset(dates[id])) : dates[id]))
            case .assign:
                guard let v = stack.popLast(), case .local(let key) = stack.popLast() else { return nil }
                locals[key] = v; stack.append(v)
            case .storeName(let name, _), .initialize(let name):
                let key = Units(name.utf16)
                guard layout.slots[key] != nil, let v = stack.popLast() else { return nil }
                if case .storeName = op, layout.kinds[key] != .variable && (layout.kinds[key] != .mutable || locals[key] == nil) { return nil }
                locals[key] = v
            case .read, .prepareCall: break
            case .complete,.discard:
                guard stack.popLast() != nil else { return nil }
            case .finishReturn:
                guard case .node(let n) = stack.popLast() else { return nil }
                answer = n
            default: return nil
            }
        }
        guard let answer, !dates.isEmpty, !methods.isEmpty else { return nil }
        self.nodes = nodes; self.result = answer; cost = pc
    }

    struct Guards {
        let realmID: Int
        let shapes: ReadWitness
        let global: ReadWitness
        let prototype: ReadWitness
        let constructor: ReadWitness
        let globals: [Value]
        let projection: (argument: Int, timezoneOffset: Bool)?
        var valid: Bool { shapes.valid && global.valid && prototype.valid && constructor.valid }
    }

    // A numeric Date construction or setTime followed by a read of the same
    // timestamp needs only TimeClip and, for getTimezoneOffset, a host lookup.
    // Check all discarded constructor and conversion operations before using it.
    private func projectedTime(globals: [Value], in realm: JavaScriptRealm) -> (Int, Bool)? {
        let time: Int, offset: Bool
        if case .offset(let i) = nodes[result] { time = i; offset = true }
        else { time = result; offset = false }
        guard case .clip(let input) = nodes[time], case .argument(let parameter) = nodes[input] else { return nil }
        for node in nodes {
            switch node {
            case .argument(let i) where i != parameter: return nil
            case .checkConstructor(let i):
                guard case .binding = nodes[i], globals[i].same(realm.builtin("Date")) else { return nil }
            case .clip(let i):
                switch nodes[i] {
                case .argument, .number: break
                case .binding: guard case .number = globals[i] else { return nil }
                default: return nil
                }
            case .offset(let i): guard case .clip = nodes[i] else { return nil }
            default: break
            }
        }
        return (parameter,offset)
    }

    // Cache only own global numeric values and the canonical Date intrinsic.
    // Any write to the guarded objects, or a change in the scope chain's
    // binding names, forces fresh resolution before another call can use them.
    private func prepare(in realm: JavaScriptRealm, closure: Closure, prototype: Int) -> Guards? {
        let own = realm.global
        guard let ctor = realm.realmRecords[realm.activeRealm].intrinsics["Date"],
              realm.heap[ctor].accessors["prototype"] == nil,
              realm.heap[ctor].values["prototype"]?.same(.object(prototype)) == true else { return nil }
        var captured = [Value](repeating:.undefined,count:nodes.count)
        for (i,node) in nodes.enumerated() {
            switch node {
            case .binding(let key):
                var scope: ScopeHandle? = closure.environment
                while let id = scope {
                    let record = realm.scopes[id]
                    guard record.withBase == nil && record.imports.isEmpty else { return nil }
                    if id == realm.rootScope { break }
                    guard record.kinds[key] == nil else { return nil }
                    scope = record.parent
                }
                let kind = realm.scopes[realm.rootScope].kinds[key]
                guard scope == realm.rootScope, kind == nil || kind == .variable,
                      realm.heap[own].accessors[key] == nil, let value = realm.heap[own].values[key] else { return nil }
                if case .number = value { captured[i] = value }
                else if value.same(realm.builtin("Date")) { captured[i] = value }
                else { return nil }
            case .checkMethod(let key,let name):
                guard realm.heap[prototype].accessors[key] == nil,
                      realm.heap[prototype].values[key]?.same(realm.builtin(name)) == true else { return nil }
            default: break
            }
        }
        return Guards(realmID:realm.activeRealm,shapes:realm.scopes.shapeWatch.observe(),
                      global:realm.heap.observe(own),prototype:realm.heap.observe(prototype),
                      constructor:realm.heap.observe(ctor),globals:captured,projection:projectedTime(globals:captured,in:realm))
    }

    func call(_ arguments: [Value], in realm: JavaScriptRealm, closure: Closure) -> Value? {
        var guards = closure.dateGuards
        if guards?.valid != true || guards?.realmID != realm.activeRealm {
            guard let proto = realm.prototypes["Date"] else { return nil }
            guards = prepare(in:realm,closure:closure,prototype:proto)
            closure.dateGuards = guards
        }
        if let projection = guards?.projection, projection.argument < arguments.count,
           case .number(let number) = arguments[projection.argument] {
            let time = JSCalendar.clip(number)
            if !projection.timezoneOffset || !time.isFinite { return .number(time) }
            return .number(Double(-realm.dateOffsets.seconds(at:time)) / 60)
        }
        guard let proto = realm.prototypes["Date"] else { return nil }
        if guards == nil, let ctor = realm.realmRecords[realm.activeRealm].intrinsics["Date"],
           realm.directDataProperty(ctor,Units("prototype".utf16))?.same(.object(proto)) != true { return nil }
        var values: [Value] = []
        values.reserveCapacity(nodes.count)
        for (i,node) in nodes.enumerated() {
            let v: Value
            switch node {
            case .number(let n): v = .number(n)
            case .argument(let i): v = i < arguments.count ? arguments[i] : .undefined
            case .binding(let key):
                if let guards { v = guards.globals[i] }
                else {
                    guard let found = realm.scalarBinding(key,environment:closure.environment) else { return nil }
                    v = found
                }
            case .checkConstructor(let i):
                guard values[i].same(realm.builtin("Date")) else { return nil }
                v = .undefined
            case .checkMethod(let key, let name):
                if guards == nil, realm.directDataProperty(proto,key)?.same(realm.builtin(name)) != true { return nil }
                v = .undefined
            case .clip(let i):
                guard case .number(let n) = values[i] else { return nil }
                v = .number(JSCalendar.clip(n))
            case .offset(let i):
                guard case .number(let n) = values[i] else { return nil }
                v = .number(n.isFinite ? Double(-realm.dateOffsets.seconds(at:n)) / 60 : .nan)
            }
            values.append(v)
        }
        guard case .number = values[result] else { return nil }
        return values[result]
    }
}


extension JavaScriptRealm {
    // Prove a read has no guest side effects before entering a scalar path.
    func scalarProperty(_ base: Int, _ key: Units, reads: ScalarReads?) -> Value? {
        guard let reads else { return directDataProperty(base,key) }
        if case .value(let value) = heap.ordinaryDataLookup(base, .string(key)) {
            reads.add(heap.observe(base))
            return value
        }
        reads.cacheable = false
        return directDataProperty(base,key)
    }

    func scalarBinding(_ key: Units, environment: ScopeHandle, reads: ScalarReads? = nil) -> Value? {
        if let reads { reads.add(scopes.shapeWatch.observe()) }
        var scope: ScopeHandle? = environment
        while let id = scope {
            let env = scopes[id]
            if env.withBase != nil || !env.imports.isEmpty { return nil }
            if let kind = env.kinds[key] {
                if id == rootScope && kind == .variable { return scalarProperty(global,key,reads:reads) }
                guard let value = env.values[key] else { return nil }
                reads?.add(id,key,value)
                return value
            }
            if id == rootScope { return scalarProperty(global,key,reads:reads) }
            scope = env.parent
        }
        return nil
    }
}

protocol LoopRegisters: ~Copyable, ~Escapable {
    subscript(register i: Int) -> Double { get set }
}
extension Array: LoopRegisters where Element == Double {
    subscript(register i:Int) -> Double {
        get {self[i]}
        set {self[i] = newValue}
    }
}
@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension MutableSpan: LoopRegisters where Element == Double {
    subscript(register i:Int) -> Double {
        get {self[i]}
        set {self[i] = newValue}
    }
}

struct NumericRecordField {
    let object: Int, site: Units, offset: Int?, register: Int
}

struct NumericFieldSlot {
    let offset, register: Int
}

enum NumericRecordFields {
    case slots([NumericFieldSlot]), named([NumericRecordField])

    init(_ fields: [NumericRecordField]) {
        var slots: [NumericFieldSlot] = []
        slots.reserveCapacity(fields.count)
        for field in fields {
            guard let offset = field.offset else {
                self = .named(fields)
                return
            }
            slots.append(NumericFieldSlot(offset:offset, register:field.register))
        }
        self = .slots(slots)
    }
}

// Register interpreter for numeric functions which traverse arrays of ordinary
// records. Getter calls, conversions and exotic writes resume the original
// function. Pending field writes are visible to aliases and commit together.
final class NumericObjectFunction {
    private enum Op {
        case move(Int,Int), literal(Int,Double), receiver(Int), captured(Int,Units,Int)
        case get(Int,Int,Int), set(Int,Int,Int), element(Int,Int,Int), binary(Int,NumericOperation,Int,Int)
        case negate(Int,Int), increment(Int,Double), sqrt(Int,Int,Int)
        case jump(Int), whenFalse(Int,Int), finish(Int?), charge(Int)
    }
    private enum Operand { case value(Int), local(Int), name(Int), member(Int,Int), method(Int) }
    private enum Cell {
        case undefined, number(Double), boolean(Bool), object(Int), squareRoot
        init?(_ v: Value, realm: Int) {
            switch v {
            case .number(let n): self = .number(n)
            case .bool(let b): self = .boolean(b)
            case .object(let id): self = .object(id)
            case .undefined: self = .undefined
            case .constructor("Math.sqrt",realm): self = .squareRoot
            default: return nil
            }
        }
        var value: Value? {
            switch self {
            case .number(let n): .number(n)
            case .boolean(let b): .bool(b)
            case .object(let id): .object(id)
            case .undefined: .undefined
            case .squareRoot: nil
            }
        }
    }
    private struct Builder {
        var ops: [Op] = [], stack: [Operand] = []
        var fields: [Units] = [], fieldIndices: [Units:Int] = [:]
        var registers: Int
        var written = Set<Units>(), captureSlots: [Units:Int] = [:]
        mutating func temp() -> Int { defer { registers += 1 }; return registers }
        mutating func pop() -> Int? {
            guard case .value(let r) = stack.popLast() else { return nil }
            return r
        }
        mutating func field(_ key: Units) -> Int {
            if let i = fieldIndices[key] { return i }
            let i = fields.count
            fields.append(key); fieldIndices[key] = i
            return i
        }
        mutating func load(_ code: [Instruction], _ pc: inout Int) -> Bool {
            switch code[pc] {
            case .thisValue:
                let r = temp(); ops.append(.receiver(r)); stack.append(.value(r))
            case .push(.number(let n)):
                let r = temp(); ops.append(.literal(r,n)); stack.append(.value(r))
            case .push(.string(let key)): stack.append(.name(field(key)))
            case .localValue(_,_,let slot):
                guard pc+1 < code.count, case .read = code[pc+1] else { return false }
                let r = temp(); ops.append(.move(r,slot)); stack.append(.value(r)); pc += 1
            case .readIdentifier(_,let site):
                guard pc+1 < code.count, case .read = code[pc+1] else { return false }
                let capture = captureSlots[site.key] ?? captureSlots.count
                captureSlots[site.key] = capture
                let r = temp(); ops.append(.captured(r,site.key,capture)); stack.append(.value(r)); pc += 1
            case .bindingReference(_,let site):
                guard let slot = site.writableLocalSlot else { return false }
                stack.append(.local(slot))
            case .memberValue(let site,let callee):
                guard pc+2 < code.count, let base = pop() else { return false }
                let r = temp(), key = field(site)
                ops.append(.get(r,base,key)); pc += 2
                if callee {
                    guard site == Units("sqrt".utf16) else { return false }
                    stack.append(.method(r))
                } else { stack.append(.value(r)) }
            case .indexedValue:
                guard pc+1 < code.count, case .read = code[pc+1], let i = pop(), let base = pop() else { return false }
                let r = temp(); ops.append(.element(r,base,i)); stack.append(.value(r)); pc += 1
            case .property,.indexedReadForUpdate:
                guard case .name(let key) = stack.popLast(), let base = pop() else { return false }
                stack.append(.member(base,key))
                if case .indexedReadForUpdate = code[pc] {
                    guard pc+1 < code.count, case .readForUpdate = code[pc+1] else { return false }
                    let r = temp(); ops.append(.get(r,base,key)); stack.append(.value(r)); pc += 1
                }
            case .readForUpdate:
                guard case .local(let slot) = stack.last else { return false }
                let r = temp(); ops.append(.move(r,slot)); stack.append(.value(r))
            case .assign:
                guard let r = pop(), let target = stack.popLast() else { return false }
                switch target {
                case .local(let slot): ops.append(.move(slot,r))
                case .member(let base,let key): ops.append(.set(base,key,r)); written.insert(fields[key])
                default: return false
                }
                stack.append(.value(r))
            case .storeName(_,let site):
                guard let slot = site.writableLocalSlot, let r = pop() else { return false }
                ops.append(.move(slot,r))
            case .updateIdentifier(_,_,let delta,let prefix,let slot?):
                guard pc+1 < code.count, case .update = code[pc+1] else { return false }
                let r = temp()
                if !prefix { ops.append(.move(r,slot)) }
                ops.append(.increment(slot,Double(delta)))
                if prefix { ops.append(.move(r,slot)) }
                stack.append(.value(r)); pc += 1
            case .arithmetic(let op):
                guard let b = pop(), let a = pop() else { return false }
                let r = temp(); ops.append(.binary(r,op,a,b)); stack.append(.value(r))
            case .unary(let op):
                guard op == "-", let a = pop() else { return false }
                let r = temp(); ops.append(.negate(r,a)); stack.append(.value(r))
            case .call(1,false):
                guard let a = pop(), case .method(let fn) = stack.popLast() else { return false }
                let r = temp(); ops.append(.sqrt(r,fn,a)); stack.append(.value(r))
            case .discard,.complete: guard pop() != nil else { return false }
            case .clearCompletion: break
            case .enterBlock(let bindings,let functions) where bindings.isEmpty && functions.isEmpty: break
            case .enter(let bindings) where bindings.isEmpty: break
            case .leave: break
            default: return false
            }
            return true
        }
    }
    private let ops: [Op], fields: [Units], parameterSlots: [Int]
    private let registerCount: Int
    private(set) var previousCost = 0
    private var trace: RecordTrace?
    private var retryAfter = 0

    init?(_ code: [Instruction], parameters: Parameters, layout: SimpleActivation) {
        guard code.count <= 768, parameters.simple, layout.kinds.values.allSatisfy({ $0 == .variable }),
              code.contains(where:{ if case .indexedReadForUpdate = $0 { true } else { false } }) else { return nil }
        var b = Builder(registers:layout.slots.count), pc = 0, cost = 0
        var targets: Set<Int> = [code.count], jumps: [Int] = [], locations: [Int:Int] = [:]
        for op in code {
            switch op { case .jump(let t),.jumpIfFalse(let t): targets.insert(t); default: break }
        }
        func charge() { if cost > 0 { b.ops.append(.charge(cost)); cost = 0 } }
        while pc < code.count {
            if targets.contains(pc) {
                guard b.stack.isEmpty else { return nil }
                charge(); locations[pc] = b.ops.count
            }
            cost += 1
            switch code[pc] {
            case .jump(let dest):
                guard b.stack.isEmpty else { return nil }
                charge(); jumps.append(b.ops.count); b.ops.append(.jump(dest))
            case .jumpIfFalse(let dest):
                guard let r = b.pop(), b.stack.isEmpty else { return nil }
                charge(); jumps.append(b.ops.count); b.ops.append(.whenFalse(r,dest))
            case .finishReturn:
                guard let r = b.pop(), b.stack.isEmpty else { return nil }
                charge(); b.ops.append(.finish(r))
            default: guard b.load(code,&pc) else { return nil }
            }
            pc += 1
        }
        guard b.stack.isEmpty, !b.written.isEmpty, b.written.isDisjoint(with:b.captureSlots.keys), (1...48).contains(b.fields.count) else { return nil }
        charge(); locations[code.count] = b.ops.count; b.ops.append(.finish(nil))
        for j in jumps {
            switch b.ops[j] {
            case .jump(let target): guard let dest = locations[target] else { return nil }; b.ops[j] = .jump(dest)
            case .whenFalse(let r,let target): guard let dest = locations[target] else { return nil }; b.ops[j] = .whenFalse(r,dest)
            default: return nil
            }
        }
        registerCount = b.registers; ops = b.ops; fields = b.fields; parameterSlots = layout.parameterSlots
    }

    func call(_ arguments: [Value], receiver: Value, realm: JavaScriptRealm, closure: Closure,
              budget: Int) -> (value:Value,cost:Int)? {
        guard budget > 0, case .object(let id) = receiver else { return nil }
        if let trace, let value = trace.run(arguments,receiver:id,in:realm,closure:closure,budget:budget) {
            return (value,trace.cost)
        }
        if retryAfter > 0 { retryAfter -= 1; return nil }
        guard let candidate = recordTrace(arguments,receiver:id,in:realm,closure:closure,budget:8192) else {
            retryAfter = 24
            return nil
        }
        previousCost = candidate.cost
        trace = candidate
        guard let value = candidate.run(arguments,receiver:id,in:realm,closure:closure,budget:budget) else { return nil }
        return (value,candidate.cost)
    }
}

// Record data dependencies for a successful, bounded traversal. Only constants
// and guarded array lengths can control branches or indices. Every call loads
// its live numeric inputs and evaluates every dependent arithmetic operation.
extension NumericObjectFunction {
    private enum Term {
        case fixed(Cell), variable(Int)
        var number: Double? { if case .fixed(.number(let n)) = self { n } else { nil } }
        var object: Int? { if case .fixed(.object(let id)) = self { id } else { nil } }
    }
    private struct Key: Hashable { let object, field: Int }
    private struct Captured {
        let key: Units, value: Value
    }
    private enum MathStep {
        case add(Int,Int), sub(Int,Int), mul(Int,Int), div(Int,Int)
        case binary(NumericOperation,Int,Int), sqrt(Int), negate(Int)
    }
    private final class RecordTrace {
        weak var heap: HeapStorage?
        let receiver, realmID, cost: Int
        let watches: [Int]
        var witnesses: [ReadWitness]
        typealias Group = (object:Int, fields:NumericRecordFields)
        let captures: [Captured], inputs: [Group], outputs: [Group]
        let updated: [Int], parameters: [(argument:Int,register:Int)]
        let math: [MathStep], first: Int, result: Term
        private var registers: [Double]

        init(_ b: Recorder, receiver: Int, realm: JavaScriptRealm, cost: Int, result: Term) {
            heap = realm.heap
            self.receiver = receiver; realmID = realm.activeRealm; self.cost = cost
            captures = Array(b.captures.values)
            let observed = Array(b.observed)
            watches = observed
            witnesses = observed.map { realm.heap.observe($0) }
            let outputObjects = Set(b.outputs.keys.map(\.object))
            updated = observed.indices.filter { outputObjects.contains(observed[$0]) }
            let writes = b.outputs.map { key,reg in
                let site = b.fields[key.field]
                return NumericRecordField(object:key.object,site:site,offset:realm.heap.numericOffset(key.object,key:site),register:reg)
            }
            // Move all external inputs and constants before arithmetic outputs.
            var permutation = [Int](repeating:0,count:b.nodes.count), initial: [Double] = []
            for (r,node) in b.nodes.enumerated() {
                if case .input(let n) = node { permutation[r] = initial.count; initial.append(n) }
            }
            first = initial.count
            var ops: [MathStep] = []
            for (r,node) in b.nodes.enumerated() {
                switch node {
                case .input: continue
                case .op(let op,let a,let c):
                    let x = permutation[a], y = permutation[c]
                    switch op {
                    case .add: ops.append(.add(x,y))
                    case .subtract: ops.append(.sub(x,y))
                    case .multiply: ops.append(.mul(x,y))
                    case .divide: ops.append(.div(x,y))
                    default: ops.append(.binary(op,x,y))
                    }
                case .sqrt(let a): ops.append(.sqrt(permutation[a]))
                case .negate(let a): ops.append(.negate(permutation[a]))
                }
                permutation[r] = initial.count
                initial.append(0)
            }
            math = ops; registers = initial
            switch result {
            case .fixed: self.result = result
            case .variable(let r): self.result = .variable(permutation[r])
            }
            parameters = b.parameters.map { ($0.argument,permutation[$0.register]) }
            func groups(_ list: [NumericRecordField]) -> [Group] {
                let accesses = list.map {
                    NumericRecordField(object:$0.object,site:$0.site,offset:$0.offset,register:permutation[$0.register])
                }
                return Dictionary(grouping:accesses,by: \.object).map { ($0.key,NumericRecordFields($0.value)) }
            }
            inputs = groups(b.inputs); outputs = groups(writes)
        }

        func run(_ args: [Value], receiver: Int, in realm: JavaScriptRealm, closure: Closure, budget: Int) -> Value? {
            guard cost <= budget, self.receiver == receiver, heap === realm.heap, realmID == realm.activeRealm,
                  witnesses.allSatisfy(\.valid) else { return nil }
            for c in captures {
                guard realm.scalarBinding(c.key,environment:closure.environment)?.same(c.value) == true else { return nil }
            }
            var registers: [Double] = []
            swap(&self.registers,&registers)
            defer { swap(&self.registers,&registers) }
            func evaluate<R: LoopRegisters & ~Copyable & ~Escapable>(_ registers: inout R) -> Value? {
                for p in parameters {
                    guard args.indices.contains(p.argument), case .number(let n) = args[p.argument] else { return nil }
                    registers[register:p.register] = n
                }
                for group in inputs {
                    guard realm.heap.loadNumericRecord(group.object,fields:group.fields,into:&registers) else { return nil }
                }
                var dest = first
                for op in math {
                    switch op {
                    case .add(let a,let b): registers[register:dest] = registers[register:a]+registers[register:b]
                    case .sub(let a,let b): registers[register:dest] = registers[register:a]-registers[register:b]
                    case .mul(let a,let b): registers[register:dest] = registers[register:a]*registers[register:b]
                    case .div(let a,let b): registers[register:dest] = registers[register:a]/registers[register:b]
                    case .binary(let op,let a,let b): registers[register:dest] = op.numberResult(registers[register:a],registers[register:b])
                    case .sqrt(let a): registers[register:dest] = registers[register:a].squareRoot()
                    case .negate(let a): registers[register:dest] = -registers[register:a]
                    }
                    dest += 1
                }
                let value: Value
                switch result {
                case .fixed(let c): guard let v = c.value else { return nil }; value = v
                case .variable(let r): value = .number(registers[register:r])
                }
                for group in outputs {
                    realm.heap.storeNumericRecord(group.object,fields:group.fields,from:registers)
                }
                return value
            }
            let value: Value?
            if #available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *) {
                var span = registers.mutableSpan
                value = evaluate(&span)
            } else { value = evaluate(&registers) }
            guard let value else { return nil }
            for i in updated { witnesses[i] = realm.heap.observe(watches[i]) }
            return value
        }
    }

    private struct Recorder {
        enum Node { case input(Double), op(NumericOperation,Int,Int), sqrt(Int), negate(Int) }
        let fields: [Units]
        var nodes: [Node] = [], literals: [UInt64:Int] = [:], parameters: [(argument:Int,register:Int)] = []
        var observed = Set<Int>(), latest: [Key:Term] = [:], outputs: [Key:Int] = [:]
        var inputs: [NumericRecordField] = [], captures: [Int:Captured] = [:]
        mutating func add(_ node: Node) -> Int { nodes.append(node); return nodes.count-1 }
        mutating func number(_ t: Term) -> Int? {
            if case .variable(let r) = t { return r }
            guard let n = t.number else { return nil }
            if let r = literals[n.bitPattern] { return r }
            let r = add(.input(n)); literals[n.bitPattern] = r
            return r
        }
        mutating func field(_ key: Key, in realm: JavaScriptRealm) -> Term? {
            if let t = latest[key] { return t }
            let site = fields[key.field], id = key.object
            guard case .value(let value) = realm.heap.ordinaryDataLookup(id,.string(site)),
                  let c = Cell(value,realm:realm.activeRealm) else { return nil }
            let t: Term
            if case .number = c, !realm.heap.read(id,{ $0.arrayLength != nil && site == Self.lengthKey }) {
                let slot = add(.input(0))
                inputs.append(NumericRecordField(object:id,site:site,offset:realm.heap.numericOffset(id,key:site),register:slot)); t = .variable(slot)
            } else { t = .fixed(c) }
            observed.insert(id); latest[key] = t
            return t
        }
        static let lengthKey = Units("length".utf16)
    }

    private func recordTrace(_ args: [Value], receiver: Int, in realm: JavaScriptRealm,
                             closure: Closure, budget: Int) -> RecordTrace? {
        var b = Recorder(fields:fields), cells = [Term](repeating:.fixed(.undefined),count:registerCount)
        for (i,slot) in parameterSlots.enumerated() {
            guard args.indices.contains(i), case .number = args[i] else { return nil }
            let r = b.add(.input(0)); b.parameters.append((i,r)); cells[slot] = .variable(r)
        }
        var pc = 0, cost = 0
        while pc < ops.count && b.nodes.count <= 2048 && b.observed.count <= 96 {
            let op = ops[pc]; pc += 1
            switch op {
            case .move(let r,let a): cells[r] = cells[a]
            case .literal(let r,let n): cells[r] = .fixed(.number(n))
            case .receiver(let r): cells[r] = .fixed(.object(receiver))
            case .captured(let r,let key,let index):
                let value: Value
                if let c = b.captures[index] { value = c.value }
                else {
                    guard let v = realm.scalarBinding(key,environment:closure.environment) else { return nil }
                    switch v { case .object,.constructor: break; default: return nil }
                    b.captures[index] = Captured(key:key,value:v)
                    value = v
                }
                guard let c = Cell(value,realm:realm.activeRealm) else { return nil }; cells[r] = .fixed(c)
            case .get(let r,let base,let i):
                guard let id = cells[base].object, let t = b.field(Key(object:id,field:i),in:realm) else { return nil }
                cells[r] = t
            case .set(let base,let i,let r):
                guard let id = cells[base].object, let number = b.number(cells[r]) else { return nil }
                let key = Key(object:id,field:i)
                if b.outputs[key] == nil && !realm.heap.canReplaceNumericField(id,site:fields[i]) { return nil }
                b.observed.insert(id); b.outputs[key] = number; b.latest[key] = cells[r]
            case .element(let r,let base,let index):
                guard let id = cells[base].object, let n = cells[index].number, let i = UInt32(exactly:n), i < .max,
                      let v = realm.heap.existingArrayElement(id,at:Int(i)), case .object(let target) = v else { return nil }
                b.observed.insert(id); cells[r] = .fixed(.object(target))
            case .binary(let r,let op,let a,let c):
                if let x = cells[a].number, let y = cells[c].number {
                    guard let value = Cell(op.evaluate(x,y),realm:realm.activeRealm) else { return nil }
                    cells[r] = .fixed(value)
                } else {
                    switch op {
                    case .equal,.strictEqual,.unequal,.strictUnequal,.less,.lessEqual,.greater,.greaterEqual: return nil
                    default: break
                    }
                    guard let x = b.number(cells[a]), let y = b.number(cells[c]) else { return nil }
                    cells[r] = .variable(b.add(.op(op,x,y)))
                }
            case .negate(let r,let a):
                if let n = cells[a].number { cells[r] = .fixed(.number(-n)) }
                else { guard let x = b.number(cells[a]) else { return nil }; cells[r] = .variable(b.add(.negate(x))) }
            case .increment(let r,let d):
                guard let n = cells[r].number else { return nil }; cells[r] = .fixed(.number(n+d))
            case .sqrt(let r,let fn,let a):
                guard case .fixed(.squareRoot) = cells[fn], let x = b.number(cells[a]) else { return nil }
                cells[r] = .variable(b.add(.sqrt(x)))
            case .jump(let dest): pc = dest
            case .whenFalse(let r,let dest):
                switch cells[r] {
                case .fixed(.boolean(let yes)): if !yes { pc = dest }
                case .fixed(.number(let n)): if n == 0 || n.isNaN { pc = dest }
                default: return nil
                }
            case .charge(let n): cost += n; if cost > min(budget,8192) { return nil }
            case .finish(let r):
                guard !b.outputs.isEmpty, !b.inputs.isEmpty else { return nil }
                return RecordTrace(b,receiver:receiver,realm:realm,cost:cost,result:r.map { cells[$0] } ?? .fixed(.undefined))
            }
        }
        return nil
    }
}

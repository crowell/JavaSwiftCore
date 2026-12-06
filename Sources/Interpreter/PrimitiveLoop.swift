// Batch string-building and numeric array loops. All speculative writes,
// including random state, stay private until a batch completes successfully.
final class PrimitiveLoop {
    private enum Source: Hashable { case local(Int), outer(Units) }
    private enum Kind { case number, boolean }
    enum Operation {
        case increment(Int,Double), move(Int, Int), binary(Int, NumericOperation, Int, Int), negate(Int, Int), not(Int, Int)
        case codeUnit(Int, Int, Int), element(Int, Int, Int), random(Int)
        case invoke(Int, Int), conditional(Int,Int,Int), wordAdd(Int,Int,Int), complement(Int,Int)
        indirect case dot(TypedDotLoop.Embedded)
        case storeElement(Int, Int, Int)
        case appendIndex(Int, Int), appendCode(Int)
        case clear, completeNumber(Int), completeBool(Int), completeString
        case branch(Int), whenFalse(Int, Int), charge(Int)
    }
    private enum Operand {
        case source(Source), ref(Int), old(Int), reg(Int), indexed(Source,Int)
        case function(Int), arrayRef(Int, Int), method(Source, Units), unit(Int), appended(Int), stringResult
    }
    private struct Call {
        let function: Int
        let inputs: [Int]
    }
    private struct Local {
        let slot: Int, register: Int
        let kind: Kind
    }
    private struct Method {
        let base: Source, name: Units, intrinsic: String
    }
    private struct Builder {
        var ops: [Operation] = [], stack: [Operand] = []
        var kinds: [Kind] = [], locals: [Int:Local] = [:], writes: Set<Int> = []
        var texts: [Source] = [], arrays: [Source] = [], methods: [Method] = []
        var output: Int?, writtenArray: Int?, needsCharCode = false
        var functions: [Units] = [], callSites: [Call] = []
        var capturedNumbers: [Units:Int] = [:]
        var requiresKernel = false
        var nestedCost = 0
        var constants: [(Int,Double)] = [], lengths: [(Int,Int)] = []
        mutating func reg(_ kind: Kind = .number) -> Int { kinds.append(kind); return kinds.count-1 }
        mutating func local(_ slot: Int, _ kind: Kind) -> Int? {
            if let v = locals[slot] { return v.kind == kind ? v.register : nil }
            let r = reg(kind)
            locals[slot] = Local(slot:slot,register:r,kind:kind)
            return r
        }
        mutating func text(_ source: Source) -> Int {
            if let i = texts.firstIndex(of:source) { return i }
            texts.append(source)
            return texts.count-1
        }
        mutating func array(_ source: Source) -> Int {
            if let i = arrays.firstIndex(of:source) { return i }
            arrays.append(source)
            return arrays.count-1
        }
        mutating func scalar(_ input: Operand?) -> Int? {
            switch input {
            case .reg(let r): return r
            case .source(.local(let slot)), .old(let slot):
                if let v = locals[slot] { return v.register }
                return local(slot,.number)
            case .source(.outer(let key)):
                if let r = capturedNumbers[key] { return r }
                let r = reg()
                capturedNumbers[key] = r
                return r
            case .indexed(let source,let i):
                let table = array(source)
                let r = reg()
                ops.append(.element(r,table,i))
                return r
            default: return nil
            }
        }
        func isFunction(_ operand: Operand) -> Bool {
            if case .function = operand { return true }
            return false
        }
        mutating func translate(_ code: [Instruction], pc: inout Int, end: Int) -> Bool {
            switch code[pc] {
            case .localValue(_,_,let slot):
                guard pc+1 < end, case .read = code[pc+1] else { return false }
                stack.append(.source(.local(slot))); pc += 1
            case .readIdentifier(_,let name):
                guard pc+1 < end, case .read = code[pc+1] else { return false }
                stack.append(.source(.outer(name.key))); pc += 1
            case .bindingReference(_,let site):
                guard let slot = site.writableLocalSlot else { return false }
                stack.append(.ref(slot))
            case .readForUpdate:
                guard case .ref(let slot) = stack.last else { return false }
                stack.append(.old(slot))
            case .push(.number(let n)):
                let r = reg(); constants.append((r,n)); stack.append(.reg(r))
            case .unary(let op):
                guard let a = scalar(stack.popLast()) else { return false }
                let r: Int
                switch op {
                case "+" where kinds[a] == .number: stack.append(.reg(a))
                case "-" where kinds[a] == .number: r = reg(); ops.append(.negate(r,a)); stack.append(.reg(r))
                case "!": r = reg(.boolean); ops.append(.not(r,a)); stack.append(.reg(r))
                default: return false
                }
            case .arithmetic(let op):
                let rhs = stack.popLast(), lhs = stack.popLast()
                if op == .add, case .old(let slot) = lhs {
                    switch rhs {
                    case .indexed(let source,let i):
                        let t = text(source); ops.append(.appendIndex(t,i)); stack.append(.appended(slot)); return true
                    case .unit(let i): ops.append(.appendCode(i)); stack.append(.appended(slot)); return true
                    default: break
                    }
                }
                guard let a = scalar(lhs), let b = scalar(rhs), kinds[a] == .number, kinds[b] == .number else { return false }
                let kind: Kind
                switch op {
                case .less,.lessEqual,.greater,.greaterEqual,.equal,.strictEqual,.unequal,.strictUnequal: kind = .boolean
                default: kind = .number
                }
                let r = reg(kind); ops.append(.binary(r,op,a,b)); stack.append(.reg(r))
            case .memberValue(let key,let callee):
                guard case .source(let source) = stack.popLast(), pc+2 < end else { return false }
                if callee, case .property = code[pc+1], case .prepareCall = code[pc+2] {
                    stack.append(.method(source,key))
                } else if !callee, key == Units("length".utf16), case .indexedValue = code[pc+1], case .read = code[pc+2] {
                    let r = reg(), t = text(source); lengths.append((r,t)); stack.append(.reg(r))
                } else { return false }
                pc += 2
            case .identifierCallee(let name,let site,nil):
                guard name != "eval", pc+1 < end, case .prepareCall = code[pc+1] else { return false }
                let index = functions.firstIndex(of:site.key) ?? functions.count
                if index == functions.count { functions.append(site.key) }
                stack.append(.function(index)); pc += 1
            case .property:
                guard let i = scalar(stack.popLast()), kinds[i] == .number,
                      case .source(let source) = stack.popLast() else { return false }
                let t = array(source)
                stack.append(.arrayRef(t,i))
            case .indexedValue:
                guard pc+1 < end, case .read = code[pc+1], let i = scalar(stack.popLast()), kinds[i] == .number,
                      case .source(let source) = stack.popLast() else { return false }
                stack.append(.indexed(source,i)); pc += 1
            case .call(let n,false) where (0...8).contains(n) && stack.count > n && isFunction(stack[stack.count-n-1]):
                let inputs = Array(stack.suffix(n))
                stack.removeLast(n)
                guard case .function(let f) = stack.popLast() else { return false }
                var args: [Int] = []
                for input in inputs {
                    guard let r = scalar(input), kinds[r] == .number else { return false }
                    args.append(r)
                }
                let r = reg()
                ops.append(.invoke(r,callSites.count))
                callSites.append(Call(function:f,inputs:args))
                stack.append(.reg(r))
            case .call(1,false):
                guard let i = scalar(stack.popLast()), kinds[i] == .number, case .method(let source,let key) = stack.popLast() else { return false }
                if key == Units("charCodeAt".utf16) {
                    let t = text(source), r = reg(); needsCharCode = true
                    ops.append(.codeUnit(r,t,i)); stack.append(.reg(r))
                } else if key == Units("fromCharCode".utf16) {
                    methods.append(Method(base:source,name:key,intrinsic:"String.fromCharCode"))
                    stack.append(.unit(i))
                } else { return false }
            case .call(0,false):
                guard case .method(let source,let key) = stack.popLast(), key == Units("random".utf16) else { return false }
                methods.append(Method(base:source,name:key,intrinsic:"Math.random"))
                let r = reg(); ops.append(.random(r)); stack.append(.reg(r))
            case .assign:
                let value = stack.popLast()
                let target = stack.popLast()
                if !stack.isEmpty {
                    guard case .arrayRef = target, stack.allSatisfy({ if case .ref = $0 { true } else { false } }) else { return false }
                    requiresKernel = true
                }
                if case .arrayRef(let t,let i) = target {
                    guard writtenArray == nil || writtenArray == t, let r = scalar(value), kinds[r] == .number else { return false }
                    writtenArray = t
                    ops.append(.storeElement(t,i,r)); stack.append(.reg(r))
                    return true
                }
                guard case .ref(let slot) = target else { return false }
                if case .appended(let dest) = value, dest == slot, output == nil || output == slot {
                    output = slot; stack.append(.stringResult)
                } else {
                    guard let from = scalar(value), let to = local(slot,kinds[from]) else { return false }
                    writes.insert(slot); ops.append(.move(to,from)); stack.append(.reg(to))
                }
            case .updateIdentifier(_,_,let delta,let prefix,let slot):
                guard let slot, pc + 1 < end, case .update = code[pc+1], let a = local(slot,.number) else { return false }
                // Preserve earlier operands that read the updated register,
                // including the index of a pending element assignment.
                var snapshot: Int?
                for (i,operand) in stack.enumerated() {
                    let replacement: (Int) -> Operand
                    switch operand {
                    case .source(.local(let other)) where other == slot, .old(let other) where other == slot:
                        replacement = { .reg($0) }
                    case .reg(let r) where r == a: replacement = { .reg($0) }
                    case .arrayRef(let t,let r) where r == a: replacement = { .arrayRef(t,$0) }
                    case .indexed(let source,let r) where r == a: replacement = { .indexed(source,$0) }
                    case .unit(let r) where r == a: replacement = { .unit($0) }
                    default: continue
                    }
                    if snapshot == nil {
                        let copy = reg()
                        ops.append(.move(copy,a))
                        snapshot = copy
                    }
                    if let snapshot { stack[i] = replacement(snapshot) }
                }
                let discarded = pc + 2 < end && { if case .discard = code[pc+2] { true } else { false } }()
                if !stack.isEmpty || !discarded { requiresKernel = true }
                if prefix || discarded {
                    ops.append(.increment(a,Double(delta)))
                    stack.append(.reg(a))
                } else {
                    let old = reg()
                    ops.append(.move(old,a)); ops.append(.increment(a,Double(delta)))
                    stack.append(.reg(old))
                }
                writes.insert(slot); pc += 1
            case .discard: guard stack.popLast() != nil else { return false }
            case .clearCompletion: ops.append(.clear)
            case .complete:
                let value = stack.popLast()
                if case .stringResult = value { ops.append(.completeString) }
                else if let r = scalar(value) { ops.append(kinds[r] == .number ? .completeNumber(r) : .completeBool(r)) }
                else { return false }
            default: return false
            }
            return true
        }
    }

    private struct Plan {
        var ops: [Operation]
        var constants: [(Int,Double)]
        var registers, body, bound: Int
        var conditionals: [ConditionalNumberFunction] = []
    }
    private struct Linked {
        weak var scope: ScopeSlot?
        let realmID: Int
        let reads: ScalarReads
        let nested: [ScalarReads]
        let plan: Plan
    }
    private let template: Plan
    private var linked: Linked?
    private let locals: [Local], writes: [Local], texts: [Source], arrays: [Source], methods: [Method]
    private let needsCharCode: Bool
    private let functions: [Units], callSites: [Call]
    private let lengths: [(Int,Int)]
    private let output, writtenArray: Int?
    let body, test, end: Int

    convenience init?(_ code: [Instruction], branch: Int) {
        guard branch > 1, case .jump(let body) = code[branch], body > branch+2, body < code.count,
              case .jumpIfFalse(let end) = code[branch-1], end > body+1, end <= code.count,
              case .jump(let test) = code[body-1], test >= 0, test < branch-1, end-test <= 256,
              case .jump(let update) = code[end-1], update == branch+1 else { return nil }
        self.init(code,test:test,body:body,end:end,update:update,typedFill:false)
    }

    convenience init?(_ code: [Instruction], repeatAt head: Int, backEdge: Int) {
        guard head+1 < backEdge, backEdge-head <= 256,
              case .jump(let body) = code[head], body == head+1,
              case .jumpIfFalse(let end) = code[backEdge-1], end == backEdge+1,
              case .jump(let back) = code[backEdge], back == head else { return nil }
        self.init(code,test:head,body:body,end:end,update:head,typedFill:true)
    }

    private let kernel: StridedKernel?
    private let capturedNumbers: [Units:Int]
    private let tracksDotInputs: Bool
    private let typedFill: Bool

    private init?(_ code: [Instruction], test: Int, body: Int, end: Int, update: Int, typedFill: Bool) {
        self.typedFill = typedFill
        var b = Builder(), targets: [Int:Int] = [:], fixups: [(Int,Int)] = []
        var pc = test, cost = 0
        // Speculation starts at the body after the VM has already tested the condition.
        // Branches must start with an empty operand stack and never enter a fused instruction.
        var boundaries: Set<Int> = [test,body,update,end]
        var nestedEnd = test
        for i in test..<end {
            if i < nestedEnd { continue }
            if case .typedDotLoop(let inner) = code[i], inner.head == i, inner.end <= end {
                nestedEnd = inner.end
                continue
            }
            switch code[i] {
            case .jump(let t), .jumpIfFalse(let t), .branch(let t,scopes:0,handlers:0):
                guard (test...end).contains(t), t > i || (i == body-1 && t == test) || (i >= body && t == update) else { return nil }
                boundaries.insert(t); boundaries.insert(i+1)
            default: break
            }
        }
        while pc < end {
            if boundaries.contains(pc) {
                guard b.stack.isEmpty else { return nil }
                if cost > 0 { b.ops.append(.charge(cost)); cost = 0 }
                targets[pc] = b.ops.count
            }
            cost += 1
            let target: Int
            switch code[pc] {
            case .typedDotLoop(let inner):
                guard typedFill, inner.head == pc, inner.end <= end, b.stack.isEmpty else { return nil }
                var mapping: [Int:Int] = [:]
                for slot in inner.localInputs {
                    guard let r = b.local(slot,.number) else { return nil }
                    mapping[slot] = r
                }
                for source in inner.sources {
                    let table: Int
                    switch source {
                    case .local(let slot): table = b.array(.local(slot))
                    case .outer(let key): table = b.array(.outer(key))
                    }
                    guard table == 0 else { return nil }
                }
                guard let op = inner.embedded(mapping:mapping) else { return nil }
                b.writes.formUnion([inner.counter,inner.accumulator])
                b.nestedCost += op.bound
                b.ops.append(.dot(op))
                pc = inner.end-1
            case .jump(let t), .branch(let t,scopes:0,handlers:0):
                guard b.stack.isEmpty else { return nil }
                b.ops.append(.charge(cost)); cost = 0
                target = t; fixups.append((b.ops.count,target)); b.ops.append(.branch(target))
            case .jumpIfFalse(let t):
                guard let r = b.scalar(b.stack.popLast()), b.stack.isEmpty else { return nil }
                b.ops.append(.charge(cost)); cost = 0
                target = t; fixups.append((b.ops.count,target)); b.ops.append(.whenFalse(r,target))
            default: guard b.translate(code,pc:&pc,end:end) else { return nil }
            }
            pc += 1
        }
        guard b.stack.isEmpty, let bodyOp = targets[body] else { return nil }
        if typedFill {
            // A nested dot checks its input interval against the staged writes.
            // Other loads and guest calls must use the ordinary interpreter.
            guard b.writtenArray == 0, b.arrays.count == 1, b.output == nil,
                  b.functions.isEmpty, b.methods.isEmpty, b.texts.isEmpty,
                  !b.ops.contains(where: { if case .element = $0 { true } else { false } }) else { return nil }
        }
        if let output = b.output, b.locals[output] != nil { return nil }
        if cost > 0 { b.ops.append(.charge(cost)) }
        targets[end] = b.ops.count
        for (i,target) in fixups {
            guard let t = targets[target] else { return nil }
            if case .whenFalse(let r,_) = b.ops[i] { b.ops[i] = .whenFalse(r,t) } else { b.ops[i] = .branch(t) }
        }
        let writeRegisters = b.locals.values.filter { b.writes.contains($0.slot) }.map(\.register)
        kernel = !typedFill && b.writtenArray != nil && b.functions.isEmpty && b.output == nil
            ? StridedKernel(b.ops,body:bodyOp,written:writeRegisters) : nil
        guard kernel != nil || (!b.requiresKernel && b.capturedNumbers.isEmpty) else { return nil }
        capturedNumbers = b.capturedNumbers
        if !typedFill && kernel == nil && b.output == nil && (b.writtenArray == nil || b.functions.isEmpty) { return nil }
        for source in b.texts+b.arrays+b.methods.map(\.base) {
            if case .local(let slot) = source, b.writes.contains(slot) || slot == b.output { return nil }
        }
        self.body = body; self.test = test; self.end = end
        tracksDotInputs = b.nestedCost != 0
        template = Plan(ops:b.ops,constants:b.constants,registers:b.kinds.count,body:bodyOp,bound:end-test+b.nestedCost)
        locals = Array(b.locals.values); writes = locals.filter { b.writes.contains($0.slot) }
        texts = b.texts; arrays = b.arrays; methods = b.methods; needsCharCode = b.needsCharCode
        self.output = b.output
        functions = b.functions; callSites = b.callSites; writtenArray = b.writtenArray
        lengths = b.lengths
    }

    // Link helpers once per activation and invalidate the plan when any callee
    // binding changes. The cached program holds no guest objects or activations.
    private func executable(in realm: JavaScriptRealm, environment: ScopeHandle) -> Plan? {
        if functions.isEmpty { return template }
        guard case .local(let scope) = environment else { return nil }
        if let linked, linked.scope === scope, linked.realmID == realm.activeRealm,
           linked.reads.valid(in:realm), linked.nested.allSatisfy({ $0.valid(in:realm) }) { return linked.plan }

        enum Target { case numeric(NumericFunction), conditional(Int) }
        let reads = ScalarReads()
        var nested: [ScalarReads] = [], targets: [Target] = []
        var plan = Plan(ops:[],constants:template.constants,registers:template.registers,body:0,bound:template.bound)
        for name in functions {
            guard case .object(let id) = realm.scalarBinding(name,environment:environment,reads:reads), reads.cacheable,
                  let fn = realm.heap.read(id,{ obj -> Closure? in
                      guard obj.realmID == realm.activeRealm, obj.proxy == nil, obj.bound == nil,
                            obj.classDefinition == nil, obj.nativeClosure == nil, !obj.masqueradesAsUndefined else { return nil }
                      return obj.closure
                  }), fn.function.preparation.called, let scalar = fn.function.body.scalarFunction else { return nil }
            reads.add(realm.heap.observe(id))
            if let numeric = scalar.numeric?.executable(in:realm,closure:fn,depth:0,budget:256,reads:nil), numeric.cost <= 256 {
                if let dependency = fn.linkedNumeric?.reads { nested.append(dependency) }
                targets.append(.numeric(numeric))
            } else if let conditional = scalar.conditional {
                targets.append(.conditional(plan.conditionals.count))
                plan.conditionals.append(conditional)
            } else { return nil }
        }

        var offsets: [Int] = [], jumps: [Int] = []
        for op in template.ops {
            offsets.append(plan.ops.count)
            switch op {
            case .invoke(let dest,let site):
                let call = callSites[site]
                switch targets[call.function] {
                case .numeric(let function):
                    var supported = true
                    let result = function.inline(arguments:call.inputs) { operation in
                        let r = plan.registers
                        plan.registers += 1
                        switch operation {
                        case .literal(let n): plan.constants.append((r,n))
                        case .negate(let a): plan.ops.append(.negate(r,a))
                        case .complement(let a): plan.ops.append(.complement(r,a))
                        case .binary(let op,let a,let b): plan.ops.append(.binary(r,op,a,b))
                        case .wordAdd(let a,let b): plan.ops.append(.wordAdd(r,a,b))
                        default: supported = false
                        }
                        return r
                    }
                    guard supported, let result else { return nil }
                    plan.ops.append(.move(dest,result))
                    plan.ops.append(.charge(function.cost))
                    plan.bound += function.cost
                case .conditional(let index):
                    plan.ops.append(.conditional(dest,site,index))
                    plan.bound += plan.conditionals[index].maximumCost
                }
            case .branch,.whenFalse:
                jumps.append(plan.ops.count)
                plan.ops.append(op)
            default: plan.ops.append(op)
            }
        }
        offsets.append(plan.ops.count)
        for i in jumps {
            switch plan.ops[i] {
            case .branch(let target): plan.ops[i] = .branch(offsets[target])
            case .whenFalse(let r,let target): plan.ops[i] = .whenFalse(r,offsets[target])
            default: return nil
            }
        }
        plan.body = offsets[template.body]
        linked = Linked(scope:scope,realmID:realm.activeRealm,reads:reads,nested:nested,plan:plan)
        return plan
    }

    struct Batch {
        let next, cost: Int
        let poll: Bool
        let completion: Value?
        let writes: [(Int,Value)]
    }

    func run(in realm: JavaScriptRealm, environment: ScopeHandle, budget: Int) -> Batch? {
        guard budget >= template.bound, let plan = executable(in:realm,environment:environment), budget >= plan.bound else { return nil }
        var initial = Units()
        if let output {
            guard case .string(let text) = realm.scopes[environment].values[slot:output] else { return nil }
            initial = text
        }
        func value(_ source: Source) -> Value? {
            switch source {
            case .local(let slot): return realm.scopes[environment].values[slot:slot]
            case .outer(let key): return realm.scalarBinding(key,environment:environment)
            }
        }
        var regs = [Double](repeating:0,count:plan.registers)
        for local in locals {
            switch (local.kind,realm.scopes[environment].values[slot:local.slot]) {
            case (.number,.number(let n)): regs[local.register] = n
            case (.boolean,.bool(let b)): regs[local.register] = b ? 1 : 0
            default: return nil
            }
        }
        var readers: [Units.Reader] = [], tables: [[Value]] = [], tableIDs: [Int] = []
        for source in texts {
            guard case .string(let s) = value(source) else { return nil }
            readers.append(Units.Reader(s))
        }
        for (name,r) in capturedNumbers {
            guard case .number(let n) = realm.scalarBinding(name,environment:environment) else { return nil }
            regs[r] = n
        }
        for (r,n) in plan.constants { regs[r] = n }
        for (r,t) in lengths { regs[r] = Double(readers[t].text.count) }
        var destination: BinaryView?
        var elementKind: ElementKind?
        var elementCount = 0
        if typedFill {
            guard case .object(let id) = value(arrays[0]),
                  let view = realm.heap.read(id,{ $0.proxy == nil ? $0.view : nil }),
                  let kind = view.kind, !kind.isBig, !view.store.shared, let bytes = view.byteCount else { return nil }
            destination = view
            elementKind = kind
            elementCount = bytes / kind.width
        } else {
            for source in arrays {
                guard case .object(let id) = value(source), let table = realm.heap.read(id,{ obj -> [Value]? in
                    guard obj.arrayLength != nil, obj.accessors.isEmpty, obj.proxy == nil,
                          obj.indexedHost == nil, obj.virtualGetter == nil, obj.view == nil else { return nil }
                    return obj.values.denseValues(length:obj.values.packedCount)
                }) else { return nil }
                tableIDs.append(id); tables.append(table)
            }
            if let t = writtenArray, tableIDs.indices.contains(where:{ $0 != t && tableIDs[$0] == tableIDs[t] }) { return nil }
        }
        if let kernel {
            var output: [Double] = [], streams: [(table:Int,start:Int)] = []
            guard let batch = kernel.run(registers:&regs,tables:tables,budget:budget,output:&output,streams:&streams) else { return nil }
            let id = tableIDs[batch.table]
            // Release snapshots before taking the mutable borrow; a read
            // through another name for the destination was excluded above.
            tables.removeAll()
            guard realm.heap.withWritableDenseElements(id,{ elements -> Void in
                for (i,n) in output.enumerated() { elements[batch.start+i] = .number(n) }
            }) != nil else { return nil }
            return Batch(next:batch.finished ? end : test,cost:batch.cost,poll:false,completion:.number(batch.completion),
                         writes:writes.map { ($0.slot,.number(regs[$0.register])) })
        }
        var pending: [ByteStore.ElementWrite] = []
        var pendingIndices: ClosedRange<Int>?
        if needsCharCode {
            guard let proto = realm.prototypes["String"],
                  case .constructor("String.prototype.charCodeAt",_) = realm.directDataProperty(proto,Units("charCodeAt".utf16)) else { return nil }
        }
        for method in methods {
            guard let base = value(method.base) else { return nil }
            let id: Int
            switch base {
            case .object(let obj): id = obj
            case .constructor(let name,let owner):
                guard let obj = realm.realmRecords[owner].intrinsics[name] else { return nil }
                id = obj
            default: return nil
            }
            guard realm.directDataProperty(id,method.name)?.same(realm.builtin(method.intrinsic)) == true else { return nil }
        }
        let record = realm.realmRecords[realm.activeRealm]
        let ops = plan.ops
        var scratch: [Double] = [], suffix: [UInt16] = []
        var random = record.random, pc = plan.body, spent = 0, iterations = 0
        // Completion values need boxing only at the point the VM can observe them.
        enum Completion { case unchanged, cleared, number(Double), boolean(Bool), string(Int) }
        var result = Completion.unchanged
        var poll = false
        while pc < ops.count {
            if pc == 0 {
                iterations += 1
                if budget-spent < plan.bound {
                    poll = true
                    break
                }
                if iterations >= 256 { break }
            }
            let op = ops[pc]; pc += 1
            switch op {
            case .charge(let n):
                spent += n
                if spent > budget { return nil }
            case .increment(let r,let delta): regs[r] += delta
            case .move(let to,let from): regs[to] = regs[from]
            case .binary(let r,let op,let a,let b): regs[r] = op.numberResult(regs[a],regs[b])
            case .negate(let r,let a): regs[r] = -regs[a]
            case .not(let r,let a): regs[r] = regs[a] == 0 || regs[a].isNaN ? 1 : 0
            case .codeUnit(let r,let t,let i): regs[r] = readers[t].codeUnit(at:regs[i])
            case .element(let r,let t,let i):
                guard let index = Int(exactly:regs[i]), tables[t].indices.contains(index),
                      case .number(let n) = tables[t][index] else { return nil }
                regs[r] = n
            case .dot(let inner):
                guard let destination, let cost = inner.run(&regs,view:destination,pending:pendingIndices,budget:budget-spent) else { return nil }
                spent += cost
            case .storeElement(let t,let i,let r):
                guard let index = Int(exactly:regs[i]) else { return nil }
                if let destination, let elementKind {
                    guard index >= 0, index < elementCount else { return nil }
                    if tracksDotInputs {
                        let first = min(pendingIndices?.lowerBound ?? index,index)
                        let last = max(pendingIndices?.upperBound ?? index,index)
                        pendingIndices = first...last
                    }
                    pending.append(ByteStore.ElementWrite(offset:destination.offset+index*elementKind.width,
                                                          bits:elementKind.bits(ofNumber:regs[r])))
                } else {
                    guard tables[t].indices.contains(index) else { return nil }
                    tables[t][index] = .number(regs[r])
                }
            case .wordAdd(let r,let a,let b):
                regs[r] = Double(Int32(bitPattern:uint32(regs[a]) &+ uint32(regs[b])))
            case .complement(let r,let a): regs[r] = Double(~Int32(bitPattern:uint32(regs[a])))
            case .conditional(let r,let site,let index):
                guard let result = plan.conditionals[index].evaluate(arguments:callSites[site].inputs,registers:regs,stack:&scratch) else { return nil }
                regs[r] = result.value
                spent += result.cost
            case .invoke: return nil
            case .random(let r): regs[r] = random.next()
            case .appendCode(let i): suffix.append(UInt16(truncatingIfNeeded:uint32(regs[i])))
            case .appendIndex(let t,let i):
                guard let index = Int(exactly:regs[i]), index >= 0, index < readers[t].text.count else { return nil }
                suffix.append(UInt16(readers[t].codeUnit(at:regs[i])))
            case .branch(let target): pc = target
            case .whenFalse(let r,let target): if regs[r] == 0 || regs[r].isNaN { pc = target }
            case .clear: result = .cleared
            case .completeNumber(let r): result = .number(regs[r])
            case .completeBool(let r): result = .boolean(regs[r] != 0)
            case .completeString: result = .string(suffix.count)
            }
        }
        var changes = writes.map { ($0.slot, $0.kind == .number ? Value.number(regs[$0.register]) : .bool(regs[$0.register] != 0)) }
        let completion: Value?
        switch result {
        case .unchanged: completion = nil
        case .cleared: completion = .undefined
        case .number(let n): completion = .number(n)
        case .boolean(let b): completion = .bool(b)
        case .string(let n): completion = .string(initial + Units(suffix.prefix(n)))
        }
        if let output {
            guard suffix.count <= realm.stringUnitLimit-initial.count else { return nil }
            if case .string(let n) = result, n == suffix.count, let completion {
                changes.append((output,completion))
            } else { changes.append((output,.string(initial + Units(suffix)))) }
        }
        if let destination, let elementKind {
            guard destination.store.commit(pending,width:elementKind.width) else { return nil }
        } else if let t = writtenArray {
            guard realm.heap.withWritableDenseElements(tableIDs[t],{ elements in
                guard elements.count == tables[t].count else { return false }
                elements = tables[t]
                return true
            }) == true else { return nil }
        }
        record.random = random
        return Batch(next:pc == ops.count ? end : test,cost:spent,poll:poll,completion:completion,writes:changes)
    }
}

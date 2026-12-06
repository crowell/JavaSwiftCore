// Batch string-building and numeric array loops. All speculative writes,
// including random state, stay private until a batch completes successfully.
final class PrimitiveLoop {
    private enum Source: Hashable { case local(Int), outer(Units) }
    private enum Kind { case number, boolean }
    enum Operation {
        case increment(Int,Double), move(Int, Int), binary(Int, NumericOperation, Int, Int), negate(Int, Int), not(Int, Int)
        case codeUnit(Int, Int, Int), element(Int, Int, Int), random(Int)
        case invoke(Int, Int), literal(Int,Double), wordAdd(Int,Int,Int), complement(Int,Int)
        indirect case dot(TypedDotLoop.Embedded)
        case storeElement(Int, Int, Int), storeFour(Int,Int,SIMD4<UInt16>)
        case loadAt(Int,Int,Int), storeAt(Int,Int,Int,Int), rotate(Int,Int,UInt32)
        case rotationMix(Int,Int,UInt32,UInt32,UInt32,Bool)
        case xor3(Int,Int,Int,Int), xor4(Int,Int,Int,Int,Int), sum4(Int,Int,Int,Int,Int)
        case parallelProducts(ParallelProducts), bitFields(BitFields)
        case nextGroup(Int), productSum(Int, ProductSum), moves(RegisterMoves), rightMask(Int,Int,UInt32,UInt32)
        case appendIndex(Int, Int), appendCode(Int)
        case clear, completeNumber(Int), completeBool(Int), completeString
        case branch(Int), whenFalse(Int, Int), charge(Int)
        case mask(Int,Int,UInt32), left(Int,Int,UInt32), right(Int,Int,UInt32), unsignedRight(Int,Int,UInt32)
        case chargedBranch(Int,Int), chargedTest(Int,Int,Int)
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
        var output: Int?, needsCharCode = false
        var writtenArrays: [Int] = []
        var nestedCost = 0
        var functions: [Units] = [], callSites: [Call] = []
        var capturedNumbers: [Units:Int] = [:]
        var constants: [(Int,Double)] = [], lengths: [(Int,Source)] = []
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
                switch stack.last {
                case .ref(let slot): stack.append(.old(slot))
                case .arrayRef(let t,let i):
                    let r = reg()
                    ops.append(.element(r,t,i)); stack.append(.reg(r))
                default: return false
                }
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
                    let r = reg(); lengths.append((r,source)); stack.append(.reg(r))
                } else { return false }
                pc += 2
            case .identifierCallee(let name,let site,nil):
                guard name != "eval", pc+1 < end, case .prepareCall = code[pc+1] else { return false }
                let index = functions.firstIndex(of:site.key) ?? functions.count
                if index == functions.count { functions.append(site.key) }
                stack.append(.function(index)); pc += 1
            case .property, .indexedReadForUpdate:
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
                // An element store cannot change a pending local or array
                // index register. A local store could change such an index.
                let elementStore: Bool
                if case .arrayRef = target { elementStore = true } else { elementStore = false }
                guard stack.allSatisfy({ operand in
                    switch operand { case .ref: true; case .arrayRef: elementStore; default: false }
                }) else { return false }
                if case .arrayRef(let t,let i) = target {
                    guard let r = scalar(value), kinds[r] == .number else { return false }
                    if !writtenArrays.contains(t) { writtenArrays.append(t) }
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
                if prefix || discarded {
                    ops.append(.increment(a,Double(delta)))
                    stack.append(.reg(a))
                } else {
                    let old = reg()
                    ops.append(.move(old,a)); ops.append(.increment(a,Double(delta)))
                    stack.append(.reg(old))
                }
                writes.insert(slot); pc += 1
            case .discard:
                guard let value = stack.popLast() else { return false }
                switch value {
                case .reg,.stringResult: break
                default: guard scalar(value) != nil else { return false }
                }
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
        var trace: CountedTrace?
        var fixedUnits: [(register:Int,text:Int,position:Double)] = []
        // Reuse repeated reads in a basic block. Version numbers preserve
        // intervening local assignments. Input strings cannot change during a batch.
        mutating func compactOperations(live: [Int] = []) {
            enum Key: Hashable { case unit(Int,Int), binary(NumericOperation,Int,Int) }
            var entries: Set<Int> = [0,body]
            for (pc,op) in ops.enumerated() {
                switch op {
                case .branch(let target),.whenFalse(_,let target):
                    entries.insert(target)
                    entries.insert(pc+1)
                default: break
                }
            }
            let literals = Dictionary(uniqueKeysWithValues:constants)
            var initial = Array(0..<registers), literalIDs: [UInt64:Int] = [:]
            for (r,n) in constants {
                if let id = literalIDs[n.bitPattern] { initial[r] = id }
                else { literalIDs[n.bitPattern] = r }
            }
            var versions = initial, next = registers, available: [Key:(reg:Int,id:Int)] = [:]
            var keep = ops.map(Optional.some), lastCompletion: Int?
            for (pc,op) in ops.enumerated() {
                if entries.contains(pc) {
                    versions = initial
                    available.removeAll(keepingCapacity:true)
                    lastCompletion = nil
                }
                let dest: Int, key: Key
                switch op {
                case .codeUnit(let r,let t,let index):
                    if let n = literals[index] {
                        fixedUnits.append((r,t,n))
                        keep[pc] = nil
                    }
                    dest = r
                    key = .unit(t,versions[index])
                case .binary(let r,let op,let a,let b):
                    dest = r
                    key = .binary(op,versions[a],versions[b])
                    if let n = literals[b] {
                        let mask = uint32(n)
                        switch op {
                        case .bitAnd: keep[pc] = .mask(r,a,mask)
                        case .left: keep[pc] = .left(r,a,mask & 31)
                        case .right: keep[pc] = .right(r,a,mask & 31)
                        case .unsignedRight: keep[pc] = .unsignedRight(r,a,mask & 31)
                        default: break
                        }
                    }
                case .move(let r,let src): versions[r] = versions[src]; continue
                case .increment(let r,_),.negate(let r,_),.not(let r,_),.element(let r,_,_),.random(let r):
                    versions[r] = next
                    next += 1
                    continue
                case .clear,.completeNumber,.completeString,.completeBool:
                    if let lastCompletion { keep[lastCompletion] = nil }
                    lastCompletion = pc
                    continue
                default: continue
                }
                if let prior = available[key], prior.id == versions[prior.reg] {
                    keep[pc] = .move(dest,prior.reg)
                    versions[dest] = prior.id
                } else {
                    versions[dest] = next
                    available[key] = (dest,next)
                    next += 1
                }
            }

            ProductSum.fold(&keep,entries:entries,registers:registers,live:live)
            RegisterMoves.fold(&keep,entries:entries,registers:registers,live:live,literals:literals)
            ParallelProducts.fold(&keep,entries:entries)
            var flat: [Operation] = [], offsets = [Int](repeating:0,count:ops.count+1)
            for pc in keep.indices {
                offsets[pc] = flat.count
                guard let op = keep[pc] else { continue }
                if case .charge(let n) = op, pc+1 < keep.count, !entries.contains(pc+1) {
                    switch keep[pc+1] {
                    case .branch(let t):
                        flat.append(t == pc+2 ? .charge(n) : .chargedBranch(n,t))
                        keep[pc+1] = nil
                        continue
                    case .whenFalse(let r,let t):
                        flat.append(.chargedTest(n,r,t))
                        keep[pc+1] = nil
                        continue
                    default: break
                    }
                }
                flat.append(op)
            }
            offsets[ops.count] = flat.count
            for (i,op) in flat.enumerated() {
                switch op {
                case .branch(let t): flat[i] = .branch(offsets[t])
                case .whenFalse(let r,let t): flat[i] = .whenFalse(r,offsets[t])
                case .chargedBranch(let n,let t): flat[i] = .chargedBranch(n,offsets[t])
                case .chargedTest(let n,let r,let t): flat[i] = .chargedTest(n,r,offsets[t])
                default: break
                }
            }
            body = offsets[body]
            ops = flat
        }

        // Stack slots in a forward-only helper can reuse a disjoint range of
        // loop registers. Keep its jump destinations and path costs when linking.
        mutating func inline(_ fn: ConditionalNumberFunction, inputs: [Int], result: Int) -> Bool {
            let base = registers
            registers += fn.depth
            var offsets: [Int] = [], branches: [(Int,Int)] = []
            var boundaries: Set<Int> = [0,fn.ops.count]
            for (i,op) in fn.ops.enumerated() {
                switch op {
                case .jump(let t),.whenFalse(_,let t): boundaries.insert(t); boundaries.insert(i+1)
                case .finish: boundaries.insert(i+1)
                default: break
                }
            }
            let ordered = boundaries.sorted()
            var block = 0
            for (i,op) in fn.ops.enumerated() {
                offsets.append(ops.count)
                if i == ordered[block] {
                    block += 1
                    ops.append(.charge(ordered[block]-i))
                }
                switch op {
                case .argument(let r,let arg):
                    guard inputs.indices.contains(arg) else { return false }
                    ops.append(.move(base+r,inputs[arg]))
                case .literal(let r,let value): ops.append(.literal(base+r,value))
                case .binary(let r,let op): ops.append(.binary(base+r,op,base+r,base+r+1))
                case .negate(let r): ops.append(.negate(base+r,base+r))
                case .complement(let r): ops.append(.complement(base+r,base+r))
                case .jump(let target):
                    branches.append((ops.count,target))
                    ops.append(.branch(target))
                case .whenFalse(let r,let target):
                    branches.append((ops.count,target))
                    ops.append(.whenFalse(base+r,target))
                case .finish(let r):
                    ops.append(.move(result,base+r))
                    branches.append((ops.count,fn.ops.count))
                    ops.append(.branch(fn.ops.count))
                case .skip: break
                }
            }
            offsets.append(ops.count)
            for (i,target) in branches {
                if case .whenFalse(let r,_) = ops[i] { ops[i] = .whenFalse(r,offsets[target]) }
                else { ops[i] = .branch(offsets[target]) }
            }
            bound += fn.maximumCost
            return true
        }
    }
    private struct Linked {
        weak var scope: ScopeSlot?
        let globalScope: Bool
        let realmID: Int
        let reads: ScalarReads
        let nested: [ScalarReads]
        let plan: Plan
    }
    enum BatchCompletion { case unchanged, cleared, number(Double), boolean(Bool), string(Int) }
    private struct TypedInput {
        let bytes: [UInt8]
        let kind: ElementKind
        let offset, width: Int
    }
    private var reusableRegisters: [Double] = []
    private let writtenRegisters: [Int]
    private let template: Plan
    private var linked: Linked?
    private let locals: [Local], writes: [Local], texts: [Source], arrays: [Source], methods: [Method]
    private let needsCharCode: Bool
    private let counter: (register:Int, limit:Int)?
    private let functions: [Units], callSites: [Call]
    private let lengths: [(Int,Source)]
    private let kernel: StridedKernel?
    private var stridedWorkspace = StridedKernel.Workspace()
    let packedMap: PackedMapLoop?
    private let capturedNumbers: [Units:Int]
    private let output: Int?
    private let writtenArrays: [Int]
    let body, test, end: Int

    convenience init?(_ code: [Instruction], branch: Int) {
        guard branch > 1, case .jump(let body) = code[branch], body >= branch+2, body < code.count,
              case .jumpIfFalse(let end) = code[branch-1], end > body+1, end <= code.count,
              case .jump(let test) = code[body-1], test >= 0, test < branch-1,
              case .jump(let update) = code[end-1], update == branch+1 else { return nil }
        self.init(code,test:test,body:body,end:end,update:update,branch:branch)
    }

    convenience init?(_ code: [Instruction], repeatAt head: Int, backEdge: Int) {
        guard head+1 < backEdge, case .jump(let body) = code[head], body == head+1,
              case .jumpIfFalse(let end) = code[backEdge-1], end == backEdge+1 else { return nil }
        self.init(code,test:head,body:body,end:end,update:head,branch:head)
    }

    private init?(_ code: [Instruction], test: Int, body: Int, end: Int, update: Int, branch: Int) {
        guard end-test <= 768 else { return nil }
        var b = Builder(), targets: [Int:Int] = [:], fixups: [(Int,Int)] = []
        var pc = test, cost = 0
        // Speculation starts at the body after the VM has already tested the condition.
        // Branches must start with an empty operand stack and never enter a fused instruction.
        // A conditional expression followed by a discard can end either
        // branch with a value. Consume that result on the incoming edge.
        func dropsResult(_ op: Instruction, _ target: Int) -> Bool {
            guard case .jump = op, target >= body, target < end, case .discard = code[target] else { return false }
            return true
        }
        var boundaries: Set<Int> = [test,body,update,end]
        func shortTarget(_ op: String, _ dest: Int) -> Int? {
            guard (body..<end).contains(dest), case .jumpIfFalse(let no) = code[dest],
                  (body...end).contains(no), op == "||" || op == "&&" else { return nil }
            return op == "||" ? dest+1 : no
        }
        var nestedEnd = test
        for i in test..<end {
            if i < nestedEnd { continue }
            if case .typedDotLoop(let dot) = code[i], dot.head == i, dot.end <= end {
                nestedEnd = dot.end
                continue
            }
            switch code[i] {
            case .shortCircuit(let op,let dest):
                guard dest > i, let next = shortTarget(op,dest), next > i else { return nil }
                boundaries.insert(next); boundaries.insert(i+1)
            case .jump(let t), .jumpIfFalse(let t), .branch(let t,scopes:0,handlers:0):
                guard (test...end).contains(t), t > i || (i == body-1 && t == test) || (i >= body && t == update) else { return nil }
                boundaries.insert(dropsResult(code[i],t) ? t+1 : t); boundaries.insert(i+1)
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
                guard inner.head == pc, inner.end <= end, b.stack.isEmpty else { return nil }
                var mapping: [Int:Int] = [:], tables: [Int] = []
                for slot in inner.localInputs {
                    guard let reg = b.local(slot,.number) else { return nil }
                    mapping[slot] = reg
                }
                for source in inner.sources {
                    switch source {
                    case .local(let r): tables.append(b.array(.local(r)))
                    case .outer(let name): tables.append(b.array(.outer(name)))
                    }
                }
                guard let op = inner.embedded(mapping:mapping,tables:tables) else { return nil }
                b.writes.formUnion([inner.counter,inner.accumulator])
                b.nestedCost += op.bound
                b.ops.append(.dot(op))
                pc = inner.end-1
            case .shortCircuit(let op,let t):
                guard let r = b.scalar(b.stack.popLast()), b.stack.isEmpty, let dest = shortTarget(op,t) else { return nil }
                b.ops.append(.charge(cost)); cost = 0
                let testRegister: Int
                if op == "||" { testRegister = r }
                else { testRegister = b.reg(.boolean); b.ops.append(.not(testRegister,r)) }
                // A skipped RHS leaves its lhs for the conditional at t.
                b.ops.append(.whenFalse(testRegister,b.ops.count+3))
                b.ops.append(.charge(1)); fixups.append((b.ops.count,dest)); b.ops.append(.branch(dest))
            case .jump(let t), .branch(let t,scopes:0,handlers:0):
                if dropsResult(code[pc],t) {
                    guard case .reg = b.stack.popLast() else { return nil }
                    target = t+1; cost += 1
                } else { target = t }
                guard b.stack.isEmpty else { return nil }
                b.ops.append(.charge(cost)); cost = 0
                fixups.append((b.ops.count,target)); b.ops.append(.branch(target))
            case .jumpIfFalse(let t):
                guard let r = b.scalar(b.stack.popLast()), b.stack.isEmpty else { return nil }
                b.ops.append(.charge(cost)); cost = 0
                target = t; fixups.append((b.ops.count,target)); b.ops.append(.whenFalse(r,target))
            default: guard b.translate(code,pc:&pc,end:end) else { return nil }
            }
            pc += 1
        }
        guard b.stack.isEmpty, let bodyOp = targets[body], b.output != nil || !b.writtenArrays.isEmpty || !b.writes.isEmpty else { return nil }
        if let output = b.output, b.locals[output] != nil { return nil }
        if cost > 0 { b.ops.append(.charge(cost)) }
        targets[end] = b.ops.count
        for (i,target) in fixups {
            guard let t = targets[target] else { return nil }
            if case .whenFalse(let r,_) = b.ops[i] { b.ops[i] = .whenFalse(r,t) } else { b.ops[i] = .branch(t) }
        }
        for source in b.texts+b.arrays+b.methods.map(\.base)+b.lengths.map({ $0.1 }) {
            if case .local(let slot) = source, b.writes.contains(slot) || slot == b.output { return nil }
        }
        self.body = body; self.test = test; self.end = end
        let writeRegs = b.locals.values.filter { b.writes.contains($0.slot) }.map(\.register)
        packedMap = b.functions.isEmpty && b.output == nil && !b.writtenArrays.isEmpty
            ? PackedMapLoop(b.ops,body:bodyOp,written:writeRegs) : nil
        kernel = b.functions.isEmpty && b.output == nil && b.writtenArrays.count == 1
            ? StridedKernel(b.ops,body:bodyOp,written:writeRegs)
            : nil
        func countedRange() -> (Int,Int)? {
            guard branch == test+5, !b.writtenArrays.isEmpty else { return nil }
            let slot: Int, upper: Double
            switch (code[test],code[test+1],code[test+2],code[test+3]) {
            case (.localValue(_,_,let i),.read,.push(.number(let n)),.arithmetic(.less)),
                 (.push(.number(let n)),.localValue(_,_,let i),.read,.arithmetic(.greater)):
                slot = i; upper = n
            default: return nil
            }
            guard let n = Int(exactly:upper), (1...128).contains(n), let local = b.locals[slot] else { return nil }
            return (local.register,n)
        }
        counter = countedRange()
        var program = Plan(ops:b.ops,constants:b.constants,registers:b.kinds.count,body:bodyOp,bound:end-test+b.nestedCost)
        if b.functions.isEmpty && b.nestedCost == 0 {
            if let counter {
                program.trace = CountedTrace(ops:b.ops,body:bodyOp,constants:b.constants,registers:b.kinds.count,
                                             writes:writeRegs,counter:counter.register,limit:counter.limit)
            }
            program.compactOperations(live:Array(b.locals.values.map(\.register)))
            if let trace = program.trace { program.registers = trace.registers }
        }
        template = program
        locals = Array(b.locals.values); writes = locals.filter { b.writes.contains($0.slot) }
        writtenRegisters = writes.map(\.register)
        texts = b.texts; arrays = b.arrays; methods = b.methods; needsCharCode = b.needsCharCode
        self.output = b.output
        capturedNumbers = b.capturedNumbers
        functions = b.functions; callSites = b.callSites; writtenArrays = b.writtenArrays
        lengths = b.lengths
    }

    // Link helpers once per activation and invalidate the plan when any callee
    // binding changes. The cached program holds no guest objects or activations.
    private func executable(in realm: JavaScriptRealm, environment: ScopeHandle) -> Plan? {
        if functions.isEmpty { return template }
        let local = realm.scopes[environment]
        let owner: ScopeHandle
        if let parent = local.parent, local.withBase == nil, local.imports.isEmpty,
           functions.allSatisfy({ local.kinds[$0] == nil }) { owner = parent }
        else { owner = environment }
        let scope: ScopeSlot?
        switch owner { case .global: scope = nil; case .local(let slot): scope = slot }
        if let linked, linked.scope === scope, linked.globalScope == (owner == .global), linked.realmID == realm.activeRealm,
           linked.reads.valid(in:realm), linked.nested.allSatisfy({ $0.valid(in:realm) }) { return linked.plan }

        enum Target { case numeric(NumericFunction), conditional(ConditionalNumberFunction) }
        let reads = ScalarReads()
        var nested: [ScalarReads] = [], targets: [Target] = []
        var plan = Plan(ops:[],constants:template.constants,registers:template.registers,body:0,bound:template.bound)
        for name in functions {
            guard case .object(let id) = realm.scalarBinding(name,environment:owner,reads:reads), reads.cacheable,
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
                targets.append(.conditional(conditional))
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
                case .conditional(let fn):
                    guard plan.inline(fn,inputs:call.inputs,result:dest) else { return nil }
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
        if let counter {
            plan.trace = CountedTrace(ops:plan.ops,body:plan.body,constants:plan.constants,registers:plan.registers,
                                      writes:writes.map(\.register),counter:counter.register,limit:counter.limit)
            if let trace = plan.trace { plan.registers = trace.registers }
        }
        linked = Linked(scope:scope,globalScope:owner == .global,realmID:realm.activeRealm,reads:reads,nested:nested,plan:plan)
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
        let localValues = realm.scopes[environment].values
        var initial = Units()
        if let output {
            guard case .string(let text) = localValues[slot:output] else { return nil }
            initial = text
        }
        func value(_ source: Source) -> Value? {
            switch source {
            case .local(let slot): return localValues[slot:slot]
            case .outer(let key): return realm.scalarBinding(key,environment:environment)
            }
        }
        var regs: [Double] = []
        swap(&regs,&reusableRegisters)
        defer { reusableRegisters = regs }
        if regs.count != plan.registers { regs = [Double](repeating:0,count:plan.registers) }
        else { for r in regs.indices { regs[r] = 0 } }
        var undefinedLocals: [Int] = []
        for local in locals {
            switch (local.kind,localValues[slot:local.slot]) {
            case (.number,.number(let n)): regs[local.register] = n
            case (.boolean,.bool(let b)): regs[local.register] = b ? 1 : 0
            case (.number,.undefined) where plan.trace != nil: undefinedLocals.append(local.register)
            default: return nil
            }
        }
        var readers: [Units.Reader] = [], tables: [PackedElements] = [], tableIDs: [Int] = [], tableLengths: [Int] = []
        for source in texts {
            guard case .string(let s) = value(source) else { return nil }
            readers.append(Units.Reader(s))
        }
        for (key,register) in capturedNumbers {
            guard case .number(let n) = realm.scalarBinding(key,environment:environment) else { return nil }
            regs[register] = n
        }
        for (r,n) in plan.constants { regs[r] = n }
        for item in plan.fixedUnits { regs[item.register] = readers[item.text].codeUnit(at:item.position) }
        for (r,source) in lengths {
            switch value(source) {
            case .string(let text): regs[r] = Double(text.count)
            case .object(let id):
                guard let length = realm.heap.primitiveLength(id) else { return nil }
                // A write to a packed alias can extend its length mid-loop.
                if length.canGrow && writtenArrays.contains(where: { value(arrays[$0])?.same(.object(id)) == true }) { return nil }
                regs[r] = Double(length.count)
            default: return nil
            }
        }
        if undefinedLocals.isEmpty, let kernel, let destination = writtenArrays.first {
            var space = StridedKernel.Workspace()
            swap(&space,&stridedWorkspace)
            defer {
                space.tables.removeAll(keepingCapacity:true)
                space.ids.removeAll(keepingCapacity:true)
                stridedWorkspace = space
            }
            for (i,source) in arrays.enumerated() {
                guard case .object(let id) = value(source),
                      let prefix = realm.heap.existingNumericPrefix(id,writing:i == destination) else { break }
                space.tables.append(prefix)
                space.ids.append(id)
            }
            if space.ids.count == arrays.count, !space.ids.indices.contains(where:{ $0 != destination && space.ids[$0] == space.ids[destination] }),
               let batch = kernel.run(registers:&regs,tables:space.tables,budget:budget,
                                      output:&space.output,streams:&space.streams) {
                space.tables.removeAll(keepingCapacity:true)
                realm.heap.commitPackedPrefix(space.ids[destination]) { elements in
                    elements.write(space.output,startingAt:batch.start)
                }
                return Batch(next:batch.finished ? end : test,cost:batch.cost,poll:false,completion:.number(batch.completion),
                             writes:writes.map { ($0.slot,.number(regs[$0.register])) })
            }
        }
        var views: [BinaryView?] = []
        for (t,source) in arrays.enumerated() {
            guard case .object(let id) = value(source),
                  let table = realm.heap.numericLoopTable(id,writing:writtenArrays.contains(t)) else { return nil }
            tableIDs.append(id)
            switch table {
            case .typed(let view):
                guard let kind = view.kind, functions.isEmpty, output == nil, !kind.isBig, !view.store.shared,
                      view.byteCount != nil else { return nil }
                views.append(view)
                tables.append([])
                tableLengths.append(view.length)
            case .packed(let elements,let length):
                views.append(nil)
                tables.append(elements)
                tableLengths.append(length)
            }
        }
        for t in writtenArrays {
            guard !tableIDs.indices.contains(where:{ i in
                guard i != t else { return false }
                if let a = views[t], let b = views[i] { return a.store.sharesStorage(with:b.store) }
                return tableIDs[i] == tableIDs[t]
            }) else { return nil }
            // Fixed-index trace stores can fill a previously absent element.
            // All other stores have to land inside an existing writable prefix.
            if plan.trace != nil, views[t] == nil, tables[t].count < tableLengths[t],
               !realm.heap.canWritePackedPrefix(tableIDs[t],count:tables[t].count) { return nil }
        }
        if undefinedLocals.isEmpty, let packedMap,
           let batch = packedMap.run(registers:&regs,tables:tables,views:views,budget:budget,canFillPrefix:{ table,last in
               last < tableLengths[table] && realm.heap.canWritePackedPrefix(tableIDs[table],count:tables[table].count)
           }) {
            for update in batch.writes {
                if let view = views[update.table], view.store.isPaged, let kind = view.kind, !update.values.isEmpty {
                    let last = update.first+(update.values.count-1)*update.stride
                    guard view.store.canCommit(min(update.first,last)...max(update.first,last),offset:view.offset,kind:kind) else { return nil }
                }
            }
            for update in batch.writes {
                if let view = views[update.table], let kind = view.kind {
                    view.store.commitNumericValues(update.values,first:update.first,stride:update.stride,offset:view.offset,kind:kind)
                    continue
                }
                tables[update.table] = []
                realm.heap.commitPackedPrefix(tableIDs[update.table]) { elements in
                    if update.first == elements.count { elements.append(numbers:update.values) }
                    else if update.stride == 1 { elements.write(update.values,startingAt:update.first) }
                    else {
                        for (i,n) in update.values.enumerated() { elements[update.first+i*update.stride] = .number(n) }
                    }
                }
            }
            return Batch(next:batch.finished ? end : test,cost:batch.cost,poll:false,completion:.number(batch.result),
                         writes:writes.map { ($0.slot,.number(regs[$0.register])) })
        }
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
        let ops: [Operation], entry: Int
        var tracing = false, maxIterations = 256
        var preserve: Set<Int> = []
        if let trace = plan.trace,
           let i = Int(exactly:regs[trace.counter]), trace.entries.indices.contains(i),
           Double(i).bitPattern == regs[trace.counter].bitPattern, let group = trace.entries[i], budget >= group.cost {
            if !undefinedLocals.isEmpty {
                guard !undefinedLocals.contains(trace.counter), group.inputs.isDisjoint(with:undefinedLocals) else { return nil }
                preserve = Set(undefinedLocals).subtracting(group.assignedLocals)
            }
            ops = trace.ops
            entry = group.pc
            tracing = true
        } else {
            guard undefinedLocals.isEmpty else { return nil }
            ops = plan.ops
            entry = plan.body
            if let trace = plan.trace,
               let i = Int(exactly:regs[trace.counter]), trace.entries.indices.contains(i) {
                maxIterations = CountedTrace.groupSize - i % CountedTrace.groupSize
            }
        }
        // Small writes to a large packed array should not copy the whole
        // array. Reads in this batch must see the latest staged element.
        let patchable = !tracing && functions.isEmpty && output == nil
        let patched = tables.indices.map { views[$0] != nil || (patchable && tables[$0].count > 512) }
        let inputs: [TypedInput?] = views.indices.map { t in
            guard !writtenArrays.contains(t), let view = views[t], let kind = view.kind,
                  let bytes = view.store.denseNumericBytes else { return nil }
            return TypedInput(bytes:bytes,kind:kind,offset:view.offset,width:kind.width)
        }
        var patches = Array(repeating:DenseArrayWrites(),count:tables.count)
        var suffix: [UInt16] = []
        var random = record.random, pc = entry, spent = 0, iterations = 0
        // Completion values need boxing only at the point the VM can observe them.
        var result = BatchCompletion.unchanged
        var poll = false
        do {
            func execute<Registers: LoopRegisters & ~Copyable & ~Escapable>(_ regs: inout Registers) -> Bool {
                execution: while pc < ops.count {
                    if pc == 0 && !tracing {
                        iterations += 1
                        if budget-spent < plan.bound {
                            poll = true
                            break
                        }
                        if iterations >= maxIterations { break }
                    }
                    let op = ops[pc]; pc += 1
                    switch op {
                    case .charge(let n):
                        spent += n
                        if spent > budget { return false }
                    case .increment(let r,let delta): regs[register:r] += delta
                    case .move(let to,let from): regs[register:to] = regs[register:from]
                    case .binary(let r,let op,let a,let b): regs[register:r] = op.numberResult(regs[register:a],regs[register:b])
                    case .moves(let group):
                        let pairs = group.indices
                        regs[register:Int(pairs[0])] = regs[register:Int(pairs[1])]
                        regs[register:Int(pairs[2])] = regs[register:Int(pairs[3])]
                        if group.count > 2 { regs[register:Int(pairs[4])] = regs[register:Int(pairs[5])] }
                        if group.count > 3 { regs[register:Int(pairs[6])] = regs[register:Int(pairs[7])] }
                    case .bitFields(let fields):
                        let word = Int32(bitPattern:uint32(regs[register:fields.source]))
                        let mask = Int32(bitPattern:fields.mask), dest = fields.outputs, shift = fields.shifts
                        regs[register:Int(dest[0])] = Double((word &>> shift[0]) & mask)
                        regs[register:Int(dest[1])] = Double((word &>> shift[1]) & mask)
                        regs[register:Int(dest[2])] = Double((word &>> shift[2]) & mask)
                        regs[register:Int(dest[3])] = Double((word &>> shift[3]) & mask)
                    case .rightMask(let r,let a,let shift,let mask):
                        let shifted = Int32(bitPattern:uint32(regs[register:a])) &>> shift
                        regs[register:r] = Double(Int32(bitPattern:UInt32(bitPattern:shifted) & mask))
                    case .parallelProducts(let sum):
                        @inline(__always) func vector(_ indices: SIMD4<UInt16>) -> SIMD4<Double> {
                            SIMD4(regs[register:Int(indices[0])],regs[register:Int(indices[1])],
                                  regs[register:Int(indices[2])],regs[register:Int(indices[3])])
                        }
                        let w = sum.factors
                        var v = vector(sum.first) * regs[register:Int(w[0])] + vector(sum.second) * regs[register:Int(w[1])]
                        if sum.terms > 2 { v += vector(sum.third) * regs[register:Int(w[2])] }
                        if sum.terms > 3 { v += vector(sum.fourth) * regs[register:Int(w[3])] }
                        let dest = sum.destinations
                        regs[register:Int(dest[0])] = v[0]
                        regs[register:Int(dest[1])] = v[1]
                        regs[register:Int(dest[2])] = v[2]
                        regs[register:Int(dest[3])] = v[3]
                    case .productSum(let r,let sum):
                        let s = sum.sources
                        var value = regs[register:Int(s[0])] * regs[register:Int(s[1])] + regs[register:Int(s[2])] * regs[register:Int(s[3])]
                        if sum.terms > 2 { value += regs[register:Int(s[4])] * regs[register:Int(s[5])] }
                        if sum.terms > 3 { value += regs[register:Int(s[6])] * regs[register:Int(s[7])] }
                        regs[register:r] = value
                    case .negate(let r,let a): regs[register:r] = -regs[register:a]
                    case .not(let r,let a): regs[register:r] = regs[register:a] == 0 || regs[register:a].isNaN ? 1 : 0
                    case .codeUnit(let r,let t,let i): regs[register:r] = readers[t].codeUnit(at:regs[register:i])
                    case .element(let r,let t,let i):
                        guard let index = Int(exactly:regs[register:i]), index >= 0 else { return false }
                        if let input = inputs[t] {
                            guard index < tableLengths[t] else { return false }
                            let bits = ByteStore.read(input.bytes,input.offset+index*input.width,input.width,true)
                            regs[register:r] = input.kind.numericValue(bits)
                        } else if let view = views[t], let kind = view.kind {
                            guard index < tableLengths[t] else { return false }
                            let bits = patches[t][index].map { kind.bits(ofNumber:$0) }
                                ?? view.store.read(at:view.offset + index*kind.width,width:kind.width,little:true)
                            regs[register:r] = kind.numericValue(bits)
                        } else if patched[t], let n = patches[t][index] { regs[register:r] = n }
                        else if tables[t].indices.contains(index), case .number(let n) = tables[t][index] { regs[register:r] = n }
                        else { return false }
                    case .dot(let dot):
                        guard let cost = dot.run(&regs,views:views,patches:patches,budget:budget-spent) else { return false }
                        spent += cost
                        result = .number(regs[register:dot.counter])
                    case .storeFour(let t,let i,let lanes):
                        guard let index = Int(exactly:regs[register:i]), index >= 0,
                              index <= (views[t] == nil ? tables[t].count : tableLengths[t])-4 else { return false }
                        let values = SIMD4(regs[register:Int(lanes[0])],regs[register:Int(lanes[1])],
                                           regs[register:Int(lanes[2])],regs[register:Int(lanes[3])])
                        if patched[t] { patches[t].storeFour(values,at:index) }
                        else { for n in 0..<4 { tables[t][index+n] = .number(values[n]) } }
                    case .storeElement(let t,let i,let r):
                        guard let index = Int(exactly:regs[register:i]), index >= 0,
                              index < (views[t] == nil ? tables[t].count : tableLengths[t]) else { return false }
                        if patched[t] { patches[t].store(regs[register:r],at:index) }
                        else { tables[t][index] = .number(regs[register:r]) }
                    case .loadAt(let r,let t,let i):
                        if let view = views[t], let kind = view.kind {
                            guard i >= 0, i < tableLengths[t] else { return false }
                            let bits = patches[t][i].map { kind.bits(ofNumber:$0) }
                                ?? view.store.read(at:view.offset+i*kind.width,width:kind.width,little:true)
                            regs[register:r] = kind.numericValue(bits)
                        } else {
                            guard tables[t].indices.contains(i), case .number(let n) = tables[t][i] else { return false }
                            regs[register:r] = n
                        }
                    case .storeAt(let stored,let t,let i,let r):
                        let value = regs[register:r]
                        if let view = views[t], let kind = view.kind {
                            guard i >= 0, i < tableLengths[t] else { return false }
                            patches[t].store(value,at:i)
                            regs[register:stored] = kind.numericValue(kind.bits(ofNumber:value))
                        } else if tables[t].indices.contains(i) {
                            tables[t][i] = .number(value)
                            regs[register:stored] = value
                        } else if i == tables[t].count && i < tableLengths[t] {
                            tables[t].append(.number(value))
                            regs[register:stored] = value
                        }
                        else { return false }
                    case .xor3(let r,let a,let b,let c):
                        regs[register:r] = Double(Int32(bitPattern:uint32(regs[register:a]) ^ uint32(regs[register:b]) ^ uint32(regs[register:c])))
                    case .xor4(let r,let a,let b,let c,let d):
                        regs[register:r] = Double(Int32(bitPattern:uint32(regs[register:a]) ^ uint32(regs[register:b]) ^ uint32(regs[register:c]) ^ uint32(regs[register:d])))
                    case .sum4(let r,let a,let b,let c,let d):
                        regs[register:r] = Double(Int32(bitPattern:uint32(regs[register:a]) &+ uint32(regs[register:b]) &+ uint32(regs[register:c]) &+ uint32(regs[register:d])))
                    case .mask(let r,let a,let mask): regs[register:r] = Double(Int32(bitPattern:uint32(regs[register:a]) & mask))
                    case .left(let r,let a,let bits): regs[register:r] = Double(Int32(bitPattern:uint32(regs[register:a]) &<< bits))
                    case .right(let r,let a,let bits): regs[register:r] = Double(Int32(bitPattern:uint32(regs[register:a])) &>> bits)
                    case .unsignedRight(let r,let a,let bits): regs[register:r] = Double(uint32(regs[register:a]) &>> bits)
                    case .chargedBranch(let n,let dest):
                        spent += n
                        guard spent <= budget else { return false }
                        pc = dest
                    case .chargedTest(let n,let r,let dest):
                        spent += n
                        guard spent <= budget else { return false }
                        if regs[register:r] == 0 || regs[register:r].isNaN { pc = dest }
                    case .rotate(let r,let a,let shift):
                        let word = uint32(regs[register:a])
                        regs[register:r] = Double(Int32(bitPattern:(word &<< shift) | (word &>> (0 &- shift))))
                    case .rotationMix(let r,let a,let x,let y,let z,let rotateLast):
                        let word = uint32(regs[register:a])
                        let first = (word &>> x) | (word &<< (0 &- x))
                        let second = (word &>> y) | (word &<< (0 &- y))
                        let last = (word &>> z) | (rotateLast ? word &<< (0 &- z) : 0)
                        regs[register:r] = Double(Int32(bitPattern:first ^ second ^ last))
                    case .nextGroup(let cost):
                        // A group may leave an as-yet unassigned local undefined.
                        // Recheck the next group against the actual local values.
                        if cost == 0 || !undefinedLocals.isEmpty { break execution }
                        if budget-spent < cost+5 {
                            poll = true
                            break execution
                        }
                        // Fused local read, literal, comparison, conditional and body jump.
                        spent += 5
                    case .wordAdd(let r,let a,let b):
                        regs[register:r] = Double(Int32(bitPattern:uint32(regs[register:a]) &+ uint32(regs[register:b])))
                    case .complement(let r,let a): regs[register:r] = Double(~Int32(bitPattern:uint32(regs[register:a])))
                    case .literal(let r,let value): regs[register:r] = value
                    case .invoke: return false
                    case .random(let r): regs[register:r] = random.next()
                    case .appendCode(let i): suffix.append(UInt16(truncatingIfNeeded:uint32(regs[register:i])))
                    case .appendIndex(let t,let i):
                        guard let index = Int(exactly:regs[register:i]), index < readers[t].text.count else { return false }
                        suffix.append(UInt16(readers[t].codeUnit(at:Double(index))))
                    case .branch(let target): pc = target
                    case .whenFalse(let r,let target): if regs[register:r] == 0 || regs[register:r].isNaN { pc = target }
                    case .clear: result = .cleared
                    case .completeNumber(let r): result = .number(regs[register:r])
                    case .completeBool(let r): result = .boolean(regs[register:r] != 0)
                    case .completeString: result = .string(suffix.count)
                    }
                }
                return true
            }
            if #available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *) {
                var registers = regs.mutableSpan
                guard execute(&registers) else { return nil }
            } else if !execute(&regs) { return nil }
        }
        guard suffix.count <= realm.stringUnitLimit-initial.count else { return nil }
        var changes: [(Int,Value)] = []
        for local in writes where !preserve.contains(local.register) {
            changes.append((local.slot,local.kind == .number ? .number(regs[local.register]) : .bool(regs[local.register] != 0)))
        }
        let completion: Value?
        switch result {
        case .unchanged: completion = nil
        case .cleared: completion = .undefined
        case .number(let n): completion = .number(n)
        case .boolean(let b): completion = .bool(b)
        case .string(let n): completion = .string(initial + Units(suffix.prefix(n)))
        }
        if let output {
            if case .string(let n) = result, n == suffix.count, let completion {
                changes.append((output,completion))
            } else { changes.append((output,.string(initial + Units(suffix)))) }
        }
        for t in writtenArrays {
            if let view = views[t], view.store.isPaged, let kind = view.kind,
               !view.store.canCommit(patches[t].indexBounds,offset:view.offset,kind:kind) { return nil }
        }
        // Each destination was validated before evaluating numeric operations.
        // There is no guest call between validation and the final writes.
        for t in writtenArrays {
            if let view = views[t], let kind = view.kind {
                view.store.commitNumericWrites(patches[t],offset:view.offset,kind:kind)
            } else if patched[t] {
                tables[t] = []
                realm.heap.commitPackedPrefix(tableIDs[t]) { patches[t].apply(to:&$0) }
            } else {
                realm.heap.commitPackedPrefix(tableIDs[t]) { $0 = tables[t] }
            }
        }
        record.random = random
        return Batch(next:!tracing && pc == ops.count ? end : test,cost:spent,poll:poll,completion:completion,writes:changes)
    }
}

// Evaluate straight-line numeric array maps a range at a time. Each load and
// store must have an affine integer index. Check all ranges and dependencies
// before publishing any change to a guest array.
struct PackedMapLoop {
    private indirect enum Formula {
        case scalar(Int), advancing(Int,Int), load(Int), negative(Formula)
        case arithmetic(NumericOperation,Formula,Formula)
    }
    private struct Expression {
        let formula: Formula
        let size: Int
    }
    private struct Condition {
        let left, right: Formula
        let operation: NumericOperation
    }
    private struct Access {
        let table: Int
        let index: Formula
        let stored: Formula?
    }
    private struct SequenceIndex {
        let first, step: Int
        func last(_ count: Int) -> Int { first+(count-1)*step }
    }
    private struct BoundAccess {
        let table: Int
        let index: SequenceIndex
        let range: ClosedRange<Int>
        let store: Bool
    }
    private enum Completion { case write(Int), register(Int,Int) }
    private let counter, limit: Int
    private let inclusive: Bool
    private let access: [Access]
    private let checks: [Condition]
    private let advancing: [Int]
    private let completion: Completion
    private let bodyCost, conditionCost, exitCost: Int

    init?(_ ops: [PrimitiveLoop.Operation], body: Int, written: [Int]) {
        guard body == 8, (10...96).contains(ops.count),
              case .binary(let test,let comparison,let i,let limit) = ops[0],
              comparison == .less || comparison == .lessEqual,
              case .charge(let testCost) = ops[1], case .whenFalse(test,ops.count) = ops[2],
              case .charge(let enter) = ops[3], case .branch(body) = ops[4],
              case .increment(i,1) = ops[5], case .charge(let update) = ops[6],
              case .branch(0) = ops[7], case .branch(5) = ops.last else { return nil }
        var changes: Set<Int> = [i]
        for op in ops[body..<(ops.count-1)] {
            if case .increment(let r,let delta) = op {
                guard delta == 1, changes.insert(r).inserted else { return nil }
            }
        }
        guard Set(written) == changes, !changes.contains(limit) else { return nil }
        var state: [Int:Expression] = [:], costs = update
        var predicates: [Int:Condition] = [:], checks: [Condition] = []
        var advanced: Set<Int> = [i]
        var access: [Access] = [], completed: Completion?, lastWrite: (Int,Int)?
        func get(_ r: Int) -> Expression {
            state[r] ?? Expression(formula:changes.contains(r) ? .advancing(r,0) : .scalar(r),size:1)
        }
        var pc = body
        while pc < ops.count-1 {
            switch ops[pc] {
            case .increment(let r,_):
                advanced.insert(r)
                if lastWrite?.0 == r { lastWrite = nil }
                state[r] = Expression(formula:.advancing(r,1),size:1)
            case .move(let r,let source):
                guard !changes.contains(r) else { return nil }
                state[r] = get(source)
            case .binary(let r,let op,let a,let b):
                let x = get(a), y = get(b)
                if op == .greaterEqual || op == .greater {
                    predicates[r] = Condition(left:x.formula,right:y.formula,operation:op)
                    pc += 1
                    continue
                }
                guard [.add,.subtract,.multiply,.divide].contains(op), x.size+y.size < 48 else { return nil }
                state[r] = Expression(formula:.arithmetic(op,x.formula,y.formula),size:1+x.size+y.size)
            case .negate(let r,let a):
                let x = get(a)
                guard x.size < 48 else { return nil }
                state[r] = Expression(formula:.negative(x.formula),size:1+x.size)
            case .element(let r,let t,let idx):
                state[r] = Expression(formula:.load(access.count),size:1)
                access.append(Access(table:t,index:get(idx).formula,stored:nil))
            case .storeElement(let t,let idx,let r):
                lastWrite = (r,access.count)
                access.append(Access(table:t,index:get(idx).formula,stored:get(r).formula))
            case .completeNumber(let r):
                if let (source,index) = lastWrite, r == source { completed = .write(index) }
                else if case .advancing(let source,let offset) = get(r).formula { completed = .register(source,offset) }
                else { return nil }
            case .clear: completed = nil
            case .charge(let n): costs += n
            case .whenFalse(let r,let target):
                guard let condition = predicates[r], target > pc, target < ops.count-1 else { return nil }
                checks.append(condition)
                pc = target
                continue
            case .branch(let target):
                guard target > pc, target <= ops.count-1 else { return nil }
                pc = target
                continue
            default: return nil
            }
            pc += 1
        }
        guard advanced == changes, let completed, access.contains(where:{ $0.stored != nil }), access.count <= 20 else { return nil }
        self.counter = i
        self.limit = limit
        self.inclusive = comparison == .lessEqual
        self.access = access
        self.checks = checks
        self.advancing = Array(changes)
        self.completion = completed
        self.bodyCost = costs
        self.conditionCost = testCost+enter
        self.exitCost = testCost
    }

    // Keep intermediate address arithmetic inside the exact integer range of
    // binary64. Endpoint checks suffice after proving the expression affine.
    private func address(_ f: Formula, registers: [Double], count: Int) -> SequenceIndex? {
        func safe(_ first: Double, _ last: Double) -> SequenceIndex? {
            let bound = 1_099_511_627_776.0
            guard abs(first) <= bound, abs(last) <= bound, let a = Int(exactly:first),
                  let b = Int(exactly:last), (b-a) % (count-1) == 0 else { return nil }
            return SequenceIndex(first:a,step:(b-a)/(count-1))
        }
        switch f {
        case .scalar(let r): return safe(registers[r],registers[r])
        case .advancing(let r,let offset):
            let first = registers[r]+Double(offset)
            return safe(first,first+Double(count-1))
        case .negative(let x):
            guard let a = address(x,registers:registers,count:count) else { return nil }
            return SequenceIndex(first:-a.first,step:-a.step)
        case .arithmetic(let op,let x,let y):
            guard let a = address(x,registers:registers,count:count), let b = address(y,registers:registers,count:count) else { return nil }
            if op == .divide || (op == .multiply && a.step != 0 && b.step != 0) { return nil }
            return safe(op.numberResult(Double(a.first),Double(b.first)),
                        op.numberResult(Double(a.last(count)),Double(b.last(count))))
        case .load: return nil
        }
    }

    private enum Column {
        case scalar(Double), array(ArraySlice<Double>)
        var last: Double { switch self { case .scalar(let n): n; case .array(let values): values.last! } }
        func values(_ n: Int) -> [Double] {
            switch self { case .scalar(let x): Array(repeating:x,count:n); case .array(let v): Array(v) }
        }
        @inline(__always)
        func combine(_ other: Column, _ op: (Double,Double) -> Double) -> Column {
            switch (self,other) {
            case (.scalar(let a),.scalar(let b)): return .scalar(op(a,b))
            case (.array(let a),.scalar(let b)): return .array(a.map { op($0,b) }[...])
            case (.scalar(let a),.array(let b)): return .array(b.map { op(a,$0) }[...])
            case (.array(let a),.array(let b)): return .array((0..<a.count).map { op(a[a.startIndex+$0],b[b.startIndex+$0]) }[...])
            }
        }
    }
    struct Update {
        let table, first, stride: Int
        let values: [Double]
    }
    struct Batch {
        let writes: [Update]
        let cost: Int
        let finished: Bool
        let result: Double
    }
    func run(registers: inout [Double], tables: [PackedElements], views: [BinaryView?], budget: Int,
             canFillPrefix: (_ table: Int, _ last: Int) -> Bool) -> Batch? {
        guard let start = Int(exactly:registers[counter]), let end = Int(exactly:registers[limit]),
              (0...Int(UInt32.max)).contains(start), (0...Int(UInt32.max)).contains(end) else { return nil }
        let remaining = end-start+(inclusive ? 1 : 0)
        let count = min(256,remaining,(budget+conditionCost)/(bodyCost+conditionCost))
        guard count >= 4, advancing.allSatisfy({ r in
            let n = registers[r]
            return n.sign == .plus && n <= Double(UInt32.max) && Int(exactly:n) != nil
        }) else { return nil }
        // The difference of two affine indices is affine. If both endpoints
        // satisfy the bounds check, every lane takes the same branch.
        for check in checks {
            guard let a = address(check.left,registers:registers,count:count),
                  let b = address(check.right,registers:registers,count:count) else { return nil }
            if check.operation == .greaterEqual {
                guard a.first < b.first, a.last(count) < b.last(count) else { return nil }
            } else {
                guard a.first <= b.first, a.last(count) <= b.last(count) else { return nil }
            }
        }
        var bound: [BoundAccess] = []
        for op in access {
            guard let idx = address(op.index,registers:registers,count:count) else { return nil }
            let last = idx.last(count)
            let range = min(idx.first,last)...max(idx.first,last)
            let write = op.stored != nil
            guard range.lowerBound >= 0 else { return nil }
            if let view = views[op.table] {
                guard range.upperBound < view.length else { return nil }
            } else {
                let prefix = tables[op.table]
                if range.upperBound >= prefix.count {
                    guard write, idx.first == prefix.count, idx.step == 1,
                          canFillPrefix(op.table,last) else { return nil }
                } else if !write && prefix.numbers == nil { return nil }
            }
            if write && idx.step == 0 { return nil }
            for prior in bound where prior.table == op.table && (prior.store || write) && prior.range.overlaps(range) {
                // A load followed by a store to the same lane can read its
                // original value. An earlier overlapping store needs forwarding.
                guard !prior.store, idx.step != 0, idx.first == prior.index.first, idx.step == prior.index.step else { return nil }
            }
            bound.append(BoundAccess(table:op.table,index:idx,range:range,store:write))
        }
        func evaluate(_ f: Formula) -> Column {
            switch f {
            case .scalar(let r): return .scalar(registers[r])
            case .advancing(let r,let offset):
                let first = registers[r]+Double(offset)
                return .array((0..<count).map { first+Double($0) }[...])
            case .negative(let x):
                switch evaluate(x) { case .scalar(let a): return .scalar(-a); case .array(let a): return .array(a.map { -$0 }[...]) }
            case .load(let i):
                let op = bound[i], idx = op.index
                if let view = views[op.table], let kind = view.kind {
                    func load(_ index: Int) -> Double {
                        kind.numericValue(view.store.read(at:view.offset+index*kind.width,width:kind.width,little:true))
                    }
                    if idx.step == 0 { return .scalar(load(idx.first)) }
                    return .array((0..<count).map { load(idx.first+$0*idx.step) }[...])
                }
                let n = tables[op.table].numbers!
                if idx.step == 1 { return .array(n[op.range]) }
                if idx.step == 0 { return .scalar(n[idx.first]) }
                return .array((0..<count).map { n[idx.first+$0*idx.step] }[...])
            case .arithmetic(let op,let x,let y):
                let a = evaluate(x), b = evaluate(y)
                switch op {
                case .add: return a.combine(b,+)
                case .subtract: return a.combine(b,-)
                case .multiply: return a.combine(b,*)
                default: return a.combine(b,/)
                }
            }
        }
        var writes: [Update] = [], result = 0.0
        for (i,op) in access.enumerated() {
            guard let expression = op.stored else { continue }
            let values = evaluate(expression)
            if case .write(i) = completion { result = values.last }
            let idx = bound[i].index
            writes.append(Update(table:op.table,first:idx.first,stride:idx.step,values:values.values(count)))
        }
        if case .register(let r,let offset) = completion { result = registers[r]+Double(count-1+offset) }
        for r in advancing { registers[r] += Double(count) }
        let cost = count*(bodyCost+conditionCost)-conditionCost
        let finished = count == remaining && budget-cost >= exitCost
        return Batch(writes:writes,cost:cost+(finished ? exitCost : 0),finished:finished,result:result)
    }
}

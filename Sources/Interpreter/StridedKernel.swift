// Lower straight-line counted loops that copy array elements or compute a
// weighted sum of adjacent elements. Preserve the evaluation order and let
// subsequent reads see earlier writes to the destination. Only a successfully
// evaluated batch publishes its array and local changes.
struct StridedKernel {
    private indirect enum Expression {
        case register(Int), index(Int,Int), element(Int,Expression), binary(NumericOperation,Expression,Expression)
    }
    private struct Stream {
        let table, index, offset: Int
    }
    private enum Term { case carried(Int), stream(Stream) }
    private enum Completion { case stored, index(Int) }
    private let counter, limit, destination, destIndex, destOffset: Int
    private let inclusive: Bool
    private let inputs: [Term]
    private let center: Stream?
    private let factor, scale: Int?
    private let increments: [Int]
    private let carried: Int?
    private let completion: Completion
    private let bodyCost, conditionCost, exitCost: Int

    init?(_ ops: [PrimitiveLoop.Operation], body: Int, written: [Int]) {
        guard body == 8, ops.count > 10, ops.count < 112,
              case .binary(let test,let relation,let i,let bound) = ops[0], relation == .less || relation == .lessEqual,
              case .charge(let check) = ops[1], case .whenFalse(let condition,let exit) = ops[2],
              condition == test, exit == ops.count, case .charge(let enter) = ops[3],
              case .branch(body) = ops[4], case .increment(let update,1) = ops[5], update == i,
              case .charge(let advance) = ops[6], case .branch(0) = ops[7], case .branch(5) = ops.last else { return nil }
        var state: [Int:Expression] = [:], advances = Set<Int>()
        var stored: (table:Int, index:Expression, value:Int, formula:Expression, pc:Int)?, result: (r:Int,pc:Int)?, cost = advance
        var localMoves: [(r:Int,from:Int,pc:Int)] = [], incrementAt: [Int:Int] = [:]
        var effects = Set<Int>(), dependencies: [Int:Set<Int>] = [:], storedEffects = Set<Int>()
        func expr(_ r: Int) -> Expression { state[r] ?? .register(r) }
        for pc in body..<ops.count-1 {
            switch ops[pc] {
            case .move(let r,let x):
                state[r] = expr(x)
                dependencies[r] = dependencies[x]
                if written.contains(r) { localMoves.append((r,x,pc)) }
            case .increment(let r,1):
                guard state[r] == nil, advances.insert(r).inserted else { return nil }
                state[r] = .index(r,1)
                incrementAt[r] = pc
            case .element(let r,let t,let x):
                state[r] = .element(t,expr(x))
                effects.insert(pc)
                dependencies[r] = (dependencies[x] ?? []).union([pc])
            case .binary(let r,let op,let x,let y):
                state[r] = .binary(op,expr(x),expr(y))
                effects.insert(pc)
                dependencies[r] = (dependencies[x] ?? []).union(dependencies[y] ?? []).union([pc])
            case .storeElement(let t,let x,let v):
                guard stored == nil else { return nil }
                stored = (t,expr(x),v,expr(v),pc)
                storedEffects = (dependencies[v] ?? []).union(dependencies[x] ?? [])
            case .completeNumber(let r): result = (r,pc)
            case .charge(let n): cost += n
            case .branch(let next) where next == pc+1: break
            default: return nil
            }
        }
        guard let stored, let result, effects == storedEffects,
              !advances.contains(i), !written.contains(bound) else { return nil }
        advances.insert(i)
        func origin(_ index: Expression) -> (Int,Int)? {
            switch index {
            case .register(let r) where advances.contains(r): return (r,0)
            case .index(let r,let offset) where advances.contains(r): return (r,offset)
            default: return nil
            }
        }
        func stream(_ e: Expression) -> Stream? {
            guard case .element(let t,let index) = e, let (r,offset) = origin(index) else { return nil }
            return Stream(table:t,index:r,offset:offset)
        }
        guard let (dest,offset) = origin(stored.index) else { return nil }
        destination = stored.table
        destIndex = dest
        destOffset = offset
        counter = i
        limit = bound
        inclusive = relation == .lessEqual
        increments = Array(advances)
        var formula = stored.formula
        // Moves after the store may publish its value in a loop-carried local.
        let outputs = written.filter { !advances.contains($0) }
        guard outputs.count <= 1 else { return nil }
        carried = outputs.first
        if let c = carried {
            guard localMoves.count == 1, let move = localMoves.first,
                  move.r == c, move.from == stored.value, move.pc > stored.pc else { return nil }
        } else if !localMoves.isEmpty { return nil }
        if result.r == stored.value, result.pc >= stored.pc { completion = .stored }
        else if result.r == carried, let move = localMoves.first, result.pc > move.pc { completion = .stored }
        else if let update = incrementAt[result.r], result.pc > update { completion = .index(result.r) }
        else { return nil }
        if case .binary(.multiply,let sum,.register(let r)) = formula, !written.contains(r) {
            scale = r; formula = sum
        } else { scale = nil }
        if case .binary(.add,let left,.binary(.multiply,.register(let r),let sum)) = formula,
           !written.contains(r), let base = stream(left) {
            center = base; factor = r; formula = sum
        } else { center = nil; factor = nil }
        var reverse: [Term] = []
        while case .binary(.add,let left,let right) = formula {
            guard reverse.count < 8, let s = stream(right) else { return nil }
            reverse.append(.stream(s)); formula = left
        }
        if let s = stream(formula) { reverse.append(.stream(s)) }
        else if case .register(let c) = formula, c == carried { reverse.append(.carried(c)) }
        else { return nil }
        inputs = reverse.reversed()
        bodyCost = cost
        conditionCost = check + enter
        exitCost = check
    }

    struct Batch {
        let table, start, cost: Int
        let finished: Bool
        let completion: Double
    }

    struct Workspace {
        var tables: [PackedElements] = []
        var ids: [Int] = []
        var output: [Double] = []
        var streams: [(table:Int,start:Int)] = []
    }
    func run(registers: inout [Double], tables: [PackedElements], budget: Int,
             output: inout [Double], streams: inout [(table:Int,start:Int)]) -> Batch? {
        // All array indices and increments in the batch remain exact Numbers.
        func integer(_ n: Double) -> Int? {
            guard n >= 0, n <= Double(UInt32.max) else { return nil }
            return Int(exactly:n)
        }
        guard let low = integer(registers[counter]), let high = integer(registers[limit]),
              increments.allSatisfy({ integer(registers[$0]) != nil }) else { return nil }
        let count = min(256,high-low+(inclusive ? 1 : 0),(budget+conditionCost)/(bodyCost+conditionCost))
        guard count > 0, let first = integer(registers[destIndex]) else { return nil }
        let start = first+destOffset
        guard count <= tables[destination].count-start else { return nil }
        func index(_ s: Stream) -> Int? {
            guard let first = integer(registers[s.index]) else { return nil }
            let offset = first+s.offset
            return count <= tables[s.table].count-offset ? offset : nil
        }
        streams.removeAll(keepingCapacity:true)
        for term in inputs {
            if case .stream(let s) = term {
                guard let first = index(s) else { return nil }
                streams.append((s.table,first))
            }
        }
        var base: (Int,Int)?
        if let center {
            guard let first = index(center) else { return nil }
            base = (center.table,first)
        }
        let weight = factor.map { registers[$0] }, multiplier = scale.map { registers[$0] }
        let startsWithCarry: Bool
        if case .carried = inputs.first { startsWithCarry = true } else { startsWithCarry = false }
        var previous = carried.map { registers[$0] } ?? 0
        output.removeAll(keepingCapacity:true)
        output.reserveCapacity(count)
        func load(_ table: Int, _ pos: Int) -> Double? {
            if table == destination, pos >= start, pos-start < output.count { return output[pos-start] }
            if case .number(let n) = tables[table][pos] { return n }
            return nil
        }
        // Independent spans can read their backing arrays directly. For a
        // read in the destination table, only a negative displacement smaller
        // than one batch can refer to a value already written by this batch.
        func usesStagedValues(_ table: Int, _ position: Int) -> Bool {
            table == destination && position < start && start - position < count
        }
        if !startsWithCarry, streams.count == 1, base == nil, multiplier == nil,
           let read = streams.first, !usesStagedValues(read.table,read.start),
           let numbers = tables[read.table].numbers {
            output.append(contentsOf:numbers[read.start..<(read.start+count)])
            previous = output[count-1]
        } else if startsWithCarry, streams.count == 3, let base, let weight, let multiplier,
           !usesStagedValues(base.0,base.1), streams.allSatisfy({ !usesStagedValues($0.table,$0.start) }) {
            let a = streams[0], b = streams[1], c = streams[2]
            let left = tables[a.table], middle = tables[b.table], right = tables[c.table], center = tables[base.0]
            if let l = left.numbers, let m = middle.numbers, let r = right.numbers, let source = center.numbers {
                for i in 0..<count {
                    previous = (source[base.1+i] + weight * (previous+l[a.start+i]+m[b.start+i]+r[c.start+i])) * multiplier
                    output.append(previous)
                }
            } else {
                for i in 0..<count {
                    guard case .number(let x) = left[a.start+i], case .number(let y) = middle[b.start+i],
                          case .number(let z) = right[c.start+i], case .number(let origin) = center[base.1+i] else { return nil }
                    previous = (origin + weight * (previous + x + y + z)) * multiplier
                    output.append(previous)
                }
            }
        } else {
            for offset in 0..<count {
                var sum = previous, hasValue = startsWithCarry
                for stream in streams {
                    guard let n = load(stream.table,stream.start+offset) else { return nil }
                    if hasValue { sum += n } else { sum = n; hasValue = true }
                }
                if let base, let weight {
                    guard let n = load(base.0,base.1+offset) else { return nil }
                    sum = n + weight * sum
                }
                if let multiplier { sum *= multiplier }
                output.append(sum)
                previous = sum
            }
        }
        for r in increments { registers[r] += Double(count) }
        if let carried { registers[carried] = previous }
        let result: Double
        switch completion { case .stored: result = previous; case .index(let r): result = registers[r] }
        let spent = count*(bodyCost+conditionCost)-conditionCost
        let finished = count == high-low+(inclusive ? 1 : 0) && exitCost <= budget-spent
        return Batch(table:destination,start:start,cost:spent+(finished ? exitCost : 0),
                     finished:finished,completion:result)
    }
}

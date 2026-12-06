// Specialize a short counted loop when all control flow depends on its counter.
// The result is interpreted Swift data. Array reads and writes keep their order
// and guards, including reads whose numeric result is subsequently discarded.
struct CountedTrace {
    typealias Op = PrimitiveLoop.Operation
    let ops: [Op]
    struct Entry {
        let pc, cost: Int
        let inputs, assignedLocals: Set<Int>
    }
    let entries: [Entry?]
    static let groupSize = 8
    let counter, registers: Int

    init?(ops: [Op], body: Int, constants: [(Int,Double)], registers: Int, writes: [Int], counter: Int, limit: Int) {
        var flat: [Op] = [], entries = [Entry?](repeating:nil,count:limit), required = registers
        let fixed = Dictionary(uniqueKeysWithValues:constants)
        var previousExit: Int?
        for start in stride(from:0,to:limit,by:Self.groupSize) {
            var path = Path(first:registers,fixed:fixed)
            for i in start..<min(limit,start+Self.groupSize) {
                if i != start { path.cost += 5 } // The next counter test and jump.
                guard path.compile(ops,at:body,counter:counter,value:i) else { return nil }
            }
            guard path.cost <= 4096 else { return nil }
            path.finish(writes:writes)
            if let previousExit { flat[previousExit] = .nextGroup(path.cost) }
            entries[start] = Entry(pc:flat.count,cost:path.cost,inputs:path.inputs,
                                   assignedLocals:Set(writes.filter { path.current($0) != $0 }))
            flat.append(contentsOf:path.instructions())
            previousExit = flat.count
            flat.append(.nextGroup(0))
            guard flat.count <= 8192 else { return nil }
            required = max(required,path.first+path.nodes.count)
        }
        self.ops = flat
        self.entries = entries
        self.counter = counter
        self.registers = required
    }

    private struct Node {
        let op: Op
        let inputs: [Int]
        let observable: Bool
    }

    private struct Path {
        let first: Int
        var fixed: [Int:Double]
        private struct Element: Hashable { let table, index: Int }
        private var elements: [Element:Int] = [:]
        var nodes: [Node] = []
        // Include unused arithmetic as well. A value which requires JavaScript
        // coercion still needs the ordinary interpreter even when its result dies.
        var inputs: Set<Int> {
            var live: Set<Int> = []
            for node in nodes { for input in node.inputs where input < first { live.insert(input) } }
            return live
        }
        init(first: Int, fixed: [Int:Double]) { self.first = first; self.fixed = fixed }
        var values: [Int:Int] = [:]
        var result: Op?
        var cost = 0

        mutating func emit(_ inputs: [Int], observable: Bool = false, _ op: (Int)->Op) -> Int {
            let r = first + nodes.count
            nodes.append(Node(op:op(r),inputs:inputs,observable:observable))
            return r
        }

        mutating func constant(_ n: Double) -> Int {
            let r = emit([]) { .literal($0,n) }
            fixed[r] = n
            return r
        }

        func current(_ r: Int) -> Int { values[r] ?? r }
        func definition(_ r: Int) -> Op? { r >= first ? nodes[r-first].op : nil }

        mutating func binary(_ op: NumericOperation, _ a: Int, _ b: Int) -> Int {
            if let x = fixed[a], let y = fixed[b] { return constant(op.numberResult(x,y)) }
            if op == .bitOr, case .binary(_, .left,let source,let left) = definition(a),
               case .binary(_, .unsignedRight,source,let right) = definition(b),
               let l = fixed[left], let r = fixed[right], (uint32(l) &+ uint32(r)) & 31 == 0 {
                return emit([source]) { .rotate($0,source,uint32(l) & 31) }
            }
            if op == .bitXor, case .binary(_, .bitXor,let x,let y) = definition(a) {
                return emit([x,y,b]) { .xor3($0,x,y,b) }
            }
            if op == .bitXor, case .xor3(_,let x,let y,let z) = definition(a) {
                return emit([x,y,z,b]) { .xor4($0,x,y,z,b) }
            }
            return emit([a,b]) { .binary($0,op,a,b) }
        }

        mutating func compile(_ ops: [Op], at entry: Int, counter: Int, value: Int) -> Bool {
            values[counter] = constant(Double(value))
            var pc = entry, visited = 0
            while pc != 0 {
                guard ops.indices.contains(pc), visited < ops.count else { return false }
                visited += 1
                let op = ops[pc]
                pc += 1
                switch op {
                case .charge(let n):
                    cost += n
                    guard cost <= 4096 else { return false }
                case .increment(let r,let amount):
                    let a = current(r), b = constant(amount)
                    values[r] = binary(.add,a,b)
                case .move(let to,let r): values[to] = current(r)
                case .literal(let r,let n): values[r] = constant(n)
                case .binary(let r,let op,let lhs,let rhs):
                    let a = current(lhs), b = current(rhs)
                    values[r] = binary(op,a,b)
                case .wordAdd(let r,let lhs,let rhs):
                    let a = current(lhs), b = current(rhs)
                    // Addition modulo 2^32 is associative. A sum of two pairs
                    // can retain its word representation until the final result.
                    if case .wordAdd(_,let x,let y) = definition(a), case .wordAdd(_,let z,let w) = definition(b) {
                        values[r] = emit([x,y,z,w]) { .sum4($0,x,y,z,w) }
                    } else { values[r] = emit([a,b]) { .wordAdd($0,a,b) } }
                case .negate(let r,let src):
                    let a = current(src)
                    if let n = fixed[a] { values[r] = constant(-n) }
                    else { values[r] = emit([a]) { .negate($0,a) } }
                case .complement(let r,let src):
                    let a = current(src)
                    values[r] = emit([a]) { .complement($0,a) }
                case .element(let r,let table,let index):
                    let a = current(index)
                    if let n = fixed[a], let i = Int(exactly:n) {
                        let key = Element(table:table,index:i)
                        if let cached = elements[key] { values[r] = cached }
                        else {
                            let value = emit([],observable:true) { .loadAt($0,table,i) }
                            elements[key] = value
                            values[r] = value
                        }
                    } else { values[r] = emit([a],observable:true) { .element($0,table,a) } }
                case .storeElement(let table,let index,let src):
                    let a = current(index), b = current(src)
                    if let n = fixed[a], let i = Int(exactly:n) {
                        // A typed array can narrow the assignment's numeric
                        // value. Later loads forward the value actually stored.
                        let stored = emit([b],observable:true) { .storeAt($0,table,i,b) }
                        elements[Element(table:table,index:i)] = stored
                    } else {
                        elements.removeAll(keepingCapacity:true)
                        _ = emit([a,b],observable:true) { _ in .storeElement(table,a,b) }
                    }
                case .whenFalse(let r,let dest):
                    guard let n = fixed[current(r)] else { return false }
                    if n == 0 || n.isNaN { pc = dest }
                case .branch(let dest): pc = dest
                case .clear: result = .clear
                case .completeNumber(let r): result = .completeNumber(current(r))
                case .completeBool(let r): result = .completeBool(current(r))
                default: return false
                }
            }
            return fixed[current(counter)] == Double(value+1)
        }

        mutating func finish(writes: [Int]) {
            if let result {
                switch result {
                case .completeNumber(let r),.completeBool(let r): _ = emit([r],observable:true) { _ in result }
                default: _ = emit([],observable:true) { _ in result }
                }
            }
            // Commit parallel copies after the calculations. Snapshot incoming
            // registers first if the loop also assigns a new value to that slot.
            let written = Set(writes.filter { current($0) != $0 })
            var saved: [Int:Int] = [:]
            for r in writes {
                let src = current(r)
                if src != r, written.contains(src), saved[src] == nil { saved[src] = emit([src]) { .move($0,src) } }
            }
            for r in writes where current(r) != r {
                let src = saved[current(r)] ?? current(r)
                _ = emit([src],observable:true) { _ in .move(r,src) }
            }
            let total = cost
            _ = emit([],observable:true) { _ in .charge(total) }
        }

        // Match XORs of constant shifts of the same SSA value. Complementary
        // nonzero shifts occupy disjoint bits, so their XOR is a rotation.
        func rotationMix(_ result: Int) -> (op: Op, source: Int)? {
            switch definition(result) {
            case .binary(_, .bitXor, _, _), .xor3, .xor4: break
            default: return nil
            }
            var pending = [result], left: [UInt32] = [], right: [UInt32] = []
            var source: Int?
            while let register = pending.popLast() {
                switch definition(register) {
                case .binary(_, .bitXor, let x, let y): pending.append(contentsOf:[x,y])
                case .xor3(_,let x,let y,let z): pending.append(contentsOf:[x,y,z])
                case .xor4(_,let x,let y,let z,let w): pending.append(contentsOf:[x,y,z,w])
                case .binary(_,let op,let input,let count) where op == .left || op == .unsignedRight:
                    guard let n = fixed[count], source == nil || source == input else { return nil }
                    source = input
                    let shift = uint32(n) & 31
                    if op == .left { left.append(shift) } else { right.append(shift) }
                default: return nil
                }
                guard pending.count + left.count + right.count <= 6 else { return nil }
            }
            guard let source, (2...3).contains(left.count), right.count == 3 else { return nil }
            var rotations: [UInt32] = []
            for shift in left {
                guard shift != 0, let match = right.firstIndex(of:32 - shift) else { return nil }
                rotations.append(right.remove(at:match))
            }
            let third = right.first ?? rotations[2]
            return (.rotationMix(result,source,rotations[0],rotations[1],third,right.isEmpty),source)
        }

        func instructions() -> [Op] {
            var live = Set<Int>(), reversed: [Op] = []
            for i in nodes.indices.reversed() {
                let node = nodes[i]
                if node.observable || live.contains(first+i) {
                    if let mix = rotationMix(first+i) {
                        reversed.append(mix.op)
                        live.insert(mix.source)
                    } else {
                        reversed.append(node.op)
                        live.formUnion(node.inputs)
                    }
                }
            }
            return reversed.reversed()
        }
    }
}

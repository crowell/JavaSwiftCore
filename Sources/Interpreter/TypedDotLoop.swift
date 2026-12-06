// A post-tested dot product over strided typed-array views. Resolve the views
// at each entry. Prove that index arithmetic stays linear across this batch
// before reading the backing bytes or changing either local binding.
struct TypedDotLoop {
    private indirect enum Index {
        case constant(Int64), local(Int), binary(NumericOperation, Index, Index)
    }
    enum Source { case local(Int), outer(Units) }
    private struct Input { let source: Source, index: Index }
    private let lhs, rhs: Input
    private let limit: Index
    let counter, accumulator, body, head, end: Int
    private let cost: Int

    init?(_ code: [Instruction], head: Int, edge: Int) {
        guard edge-head <= 120, edge-head >= 18, case .jump(let body) = code[head], body == head+1,
              case .jump(let back) = code[edge], back == head,
              case .jumpIfFalse(let end) = code[edge-1], end == edge+1 else { return nil }
        self.body = body
        self.head = head
        self.end = end
        var pc = body, skipped = 0
        func local() -> Int? {
            guard pc+1 < edge, case .localValue(_,_,let slot) = code[pc], case .read = code[pc+1] else { return nil }
            pc += 2
            skipped += 1
            return slot
        }
        func literal() -> Int64? {
            guard pc < edge, case .push(.number(let n)) = code[pc], let v = Int32(exactly:n) else { return nil }
            pc += 1
            return Int64(v)
        }
        func target() -> Int? {
            guard pc < edge, case .bindingReference(_,let ref) = code[pc], let slot = ref.writableLocalSlot else { return nil }
            pc += 1
            return slot
        }
        func arithmetic(_ op: NumericOperation) -> Bool {
            guard pc < edge, case .arithmetic(let found) = code[pc], found == op else { return false }
            pc += 1
            return true
        }
        func assign() -> Bool {
            guard pc+1 < edge, case .assign = code[pc], case .complete = code[pc+1] else { return false }
            pc += 2
            return true
        }
        func input() -> Input? {
            let source: Source
            if let r = local() { source = .local(r) }
            else if pc+1 < edge, case .readIdentifier(_,let ref) = code[pc], case .read = code[pc+1] {
                source = .outer(ref.key)
                pc += 2
                skipped += 1
            } else { return nil }
            var stack: [Index] = []
            while pc < edge {
                if let n = literal() { stack.append(.constant(n)) }
                else if let r = local() { stack.append(.local(r)) }
                else if case .arithmetic(let op) = code[pc], [.add,.subtract,.multiply,.bitOr,.left,.right].contains(op),
                        let b = stack.popLast(), let a = stack.popLast() {
                    stack.append(.binary(op,a,b))
                    pc += 1
                } else { break }
            }
            guard stack.count == 1, let index = stack.first, pc+1 < edge, case .indexedValue = code[pc],
                  case .read = code[pc+1] else { return nil }
            pc += 2
            skipped += 1
            if pc < edge, case .unary("+") = code[pc] { pc += 1 }
            return Input(source:source,index:index)
        }
        guard let sum = target(), local() == sum, let a = input(), let b = input(),
              arithmetic(.multiply), arithmetic(.add), assign(), let i = target(), sum != i,
              local() == i, literal() == 1, arithmetic(.add) else { return nil }
        if pc < edge, case .push(.number(0)) = code[pc] {
            guard literal() == 0, arithmetic(.bitOr) else { return nil }
        }
        guard assign(), local() == i else { return nil }
        if pc+1 < edge, case .push(.number(0)) = code[pc], case .arithmetic(.bitOr) = code[pc+1] {
            pc += 2
        }
        if let n = literal() { limit = .constant(n) }
        else if let r = local(), r != i, r != sum { limit = .local(r) }
        else { return nil }
        guard arithmetic(.unequal) || arithmetic(.strictUnequal) || arithmetic(.less), pc == edge-1 else { return nil }
        lhs = a
        rhs = b
        accumulator = sum
        counter = i
        cost = edge-head+1-skipped
    }

    private struct Stream {
        var reader: ByteStore.NumericReader
        let kind: ElementKind, offset, stride: Int

        init?(view: BinaryView, kind: ElementKind, index: Int, stride: Int) {
            offset = view.offset+index*kind.width
            guard let bytes = view.store.numericReader(at:offset) else { return nil }
            reader = bytes
            self.kind = kind
            self.stride = stride*kind.width
        }
    }

    func run(in realm: JavaScriptRealm, environment: ScopeHandle, budget: Int) -> (sum: Double, next: Int, index: Int, cost: Int)? {
        let locals = realm.scopes[environment].values
        func integer(_ slot: Int) -> Int64? {
            guard case .number(let n) = locals[slot:slot], let value = Int32(exactly:n) else { return nil }
            return Int64(value)
        }
        let upper: Int64
        switch limit {
        case .constant(let n): upper = n
        case .local(let r): guard let n = integer(r) else { return nil }; upper = n
        default: return nil
        }
        guard let start = integer(counter), start < upper, case .number(var sum) = locals[slot:accumulator] else { return nil }
        let count = min(256, Int(upper-start), budget/cost)
        guard count > 0 else { return nil }

        func stream(_ input: Input) -> Stream? {
            let value: Value?
            switch input.source {
            case .local(let r): value = locals[slot:r]
            case .outer(let name): value = realm.scalarBinding(name,environment:environment)
            }
            guard case .object(let id) = value, let view = realm.heap.read(id,{ $0.view }), let kind = view.kind,
                  !kind.isBig, let x = Self.line(input.index,start:start,count:count,counter:counter,accumulator:accumulator,integer:integer) else { return nil }
            let last = x.first + Int64(count-1)*x.stride
            guard min(x.first,last) >= 0, max(x.first,last) < view.length else { return nil }
            return Stream(view:view,kind:kind,index:Int(x.first),stride:Int(x.stride))
        }
        guard let a = stream(lhs), let b = stream(rhs) else { return nil }
        guard Self.accumulate(a,b,count:count,sum:&sum) else { return nil }
        let index = Int(start)+count
        let finished = index == upper
        return (sum,finished ? end : head,index,count*cost-1-(finished ? 1 : 0))
    }
    private static func accumulate(_ a: Stream, _ b: Stream, count: Int, sum: inout Double) -> Bool {
        var leftBytes = a.reader, rightBytes = b.reader
        var x = a.offset, y = b.offset
        if a.kind == .float32 && b.kind == .float32 {
            for _ in 0..<count {
                let left = UInt32(truncatingIfNeeded:leftBytes.bits(at:x,width:4))
                let right = UInt32(truncatingIfNeeded:rightBytes.bits(at:y,width:4))
                sum += Double(Float(bitPattern:left)) * Double(Float(bitPattern:right))
                x += a.stride
                y += b.stride
            }
        } else {
            for _ in 0..<count {
                let left = leftBytes.bits(at:x,width:a.kind.width)
                let right = rightBytes.bits(at:y,width:b.kind.width)
                guard case .number(let l) = a.kind.decode(left), case .number(let r) = b.kind.decode(right) else { return false }
                sum += l*r
                x += a.stride
                y += b.stride
            }
        }
        return true
    }

    private typealias Line = (first:Int64, stride:Int64)
    private static func line(_ index: Index, start: Int64, count: Int, counter: Int, accumulator: Int,
                             integer: (Int)->Int64?) -> Line? {
        func checked(_ first: Int64, _ stride: Int64) -> Line? {
            guard Int32(exactly:first) != nil, stride >= -Int64(UInt32.max), stride <= Int64(UInt32.max),
                  Int32(exactly:first + Int64(count-1)*stride) != nil else { return nil }
            return (first,stride)
        }
        func resolve(_ x: Index) -> Line? {
            switch x {
            case .constant(let n): return (n,0)
            case .local(let r):
                if r == counter { return (start,1) }
                guard r != accumulator, let n = integer(r) else { return nil }
                return (n,0)
            case .binary(let op,let a,let b):
                guard let x = resolve(a), let y = resolve(b) else { return nil }
                switch op {
                case .add: return checked(x.first+y.first,x.stride+y.stride)
                case .subtract: return checked(x.first-y.first,x.stride-y.stride)
                case .multiply:
                    if x.stride == 0 { return checked(x.first*y.first,x.first*y.stride) }
                    if y.stride == 0 { return checked(x.first*y.first,x.stride*y.first) }
                    return nil
                case .bitOr: return y.first == 0 && y.stride == 0 ? x : nil
                case .left, .right:
                    guard y.stride == 0 else { return nil }
                    let shift = Int(y.first & 31), divisor = Int64(1) << shift
                    if op == .left { return checked(x.first*divisor,x.stride*divisor) }
                    guard x.stride % divisor == 0 else { return nil }
                    return (x.first >> shift, x.stride / divisor)
                default: return nil
                }
            }
        }
        return resolve(index)
    }
}

extension TypedDotLoop {
    var sources: [Source] { [lhs.source,rhs.source] }
    var localInputs: Set<Int> {
        var slots: Set<Int> = [counter,accumulator]
        func collect(_ e: Index) {
            switch e {
            case .local(let r): slots.insert(r)
            case .binary(_,let a,let b): collect(a); collect(b)
            case .constant: break
            }
        }
        collect(lhs.index); collect(rhs.index); collect(limit)
        return slots
    }

    // A post-tested row may enclose an entire dot product. Bind its locals
    // to the enclosing register file once. A prior write into either input
    // range returns to the ordinary path before publishing any staged writes.
    struct Embedded {
        private let lhs, rhs: Index
        let counter, accumulator, bound: Int
        private let upper: Int64, tables: [Int], cost: Int
        fileprivate init?(_ dot: TypedDotLoop, mapping: [Int:Int], tables: [Int]) {
            guard case .constant(let upper) = dot.limit, (1...128).contains(upper),
                  let counter = mapping[dot.counter], let acc = mapping[dot.accumulator] else { return nil }
            func map(_ expr: Index) -> Index {
                switch expr {
                case .constant: expr
                case .local(let i): .local(mapping[i]!)
                case .binary(let op,let a,let b): .binary(op,map(a),map(b))
                }
            }
            self.upper = upper; self.counter = counter; accumulator = acc
            self.tables = tables; cost = dot.cost; bound = Int(upper)*dot.cost
            lhs = map(dot.lhs.index); rhs = map(dot.rhs.index)
        }

        func run<R: LoopRegisters & ~Copyable & ~Escapable>(_ registers: inout R, views: [BinaryView?],
                                                            patches: [DenseArrayWrites], budget: Int) -> Int? {
            guard let start = Int32(exactly:registers[register:counter]), start >= 0, Int64(start) < upper else { return nil }
            let count = Int(upper)-Int(start), spent = count*cost-2
            guard spent <= budget else { return nil }
            func stream(_ expr: Index, _ table: Int) -> Stream? {
                guard let view = views[table], let kind = view.kind, !kind.isBig,
                      let line = TypedDotLoop.line(expr,start:Int64(start),count:count,counter:counter,accumulator:accumulator,
                                                 integer:{ Int32(exactly:registers[register:$0]).map(Int64.init) }) else { return nil }
                let first = Int(line.first), stride = Int(line.stride), last = first+(count-1)*stride
                guard min(first,last) >= 0, max(first,last) < view.length,
                      !patches[table].overlaps(min(first,last)...max(first,last)) else { return nil }
                return Stream(view:view,kind:kind,index:first,stride:stride)
            }
            guard let a = stream(lhs,tables[0]), let b = stream(rhs,tables[1]) else { return nil }
            var sum = registers[register:accumulator]
            guard TypedDotLoop.accumulate(a,b,count:count,sum:&sum) else { return nil }
            registers[register:accumulator] = sum
            registers[register:counter] = Double(upper)
            return spent
        }
    }

    func embedded(mapping: [Int:Int], tables: [Int]) -> Embedded? { Embedded(self,mapping:mapping,tables:tables) }
}

// Dense arrays containing only Numbers need one Double per element. An array
// that receives a different kind of value converts to tagged values on demand.
struct PackedElements: RandomAccessCollection, ExpressibleByArrayLiteral {
    private var values: [Value]
    private(set) var numbers: [Double]?

    init(_ initial: [Value] = []) {
        values = initial
        if initial.count >= 64 { promoteNumbers() }
    }
    init(arrayLiteral elements: Value...) { self.init(elements) }

    var startIndex: Int { 0 }
    var endIndex: Int { numbers?.count ?? values.count }
    var boxed: [Value] { numbers?.map(Value.number) ?? values }

    private mutating func promoteNumbers() {
        guard values.allSatisfy({ if case .number = $0 { true } else { false } }) else { return }
        numbers = values.compactMap { if case .number(let n) = $0 { n } else { nil } }
        values = []
    }

    private mutating func materialize() {
        if let numbers { values = numbers.map(Value.number); self.numbers = nil }
    }

    subscript(i: Int) -> Value {
        get { if let numbers { return .number(numbers[i]) }; return values[i] }
        set {
            if numbers != nil, case .number(let n) = newValue { numbers![i] = n; return }
            materialize()
            values[i] = newValue
        }
    }

    mutating func append(_ value: Value) {
        if case .number(let n) = value {
            if numbers == nil && values.count == 63 { promoteNumbers() }
            if numbers != nil { numbers!.append(n); return }
        }
        materialize()
        values.append(value)
    }

    mutating func append(numbers new: [Double]) {
        if numbers == nil && values.isEmpty { numbers = new }
        else if numbers != nil { numbers!.append(contentsOf:new) }
        else { for n in new { append(.number(n)) } }
    }

    mutating func append<S: Sequence>(contentsOf items: S) where S.Element == Value {
        for value in items { append(value) }
    }

    // The caller has already ruled out holes and accessors. Nothing in
    // this search converts an object or invokes a user-defined operation.
    func search(_ item: Value, in range: Range<Int>, includes: Bool) -> Int? {
        if let numbers {
            guard case .number(let needle) = item else { return nil }
            if includes && needle.isNaN { return range.first { numbers[$0].isNaN } }
            return range.first { numbers[$0] == needle }
        }
        if case .object(let wanted) = item {
            for i in range {
                if case .object(let id) = values[i], id == wanted { return i }
            }
            return nil
        }
        if includes, case .number(let n) = item, n.isNaN {
            for i in range {
                if case .number(let x) = values[i], x.isNaN { return i }
            }
            return nil
        }
        return range.first { values[$0].same(item) }
    }

    mutating func removeFirst() -> Value {
        if numbers != nil { return .number(numbers!.removeFirst()) }
        return values.removeFirst()
    }

    mutating func popLast() -> Value? {
        if numbers != nil { return numbers!.popLast().map(Value.number) }
        return values.popLast()
    }

    mutating func removeLast(_ count: Int) {
        if numbers != nil { numbers!.removeLast(count) }
        else { values.removeLast(count) }
    }

    mutating func write(_ new: [Double], startingAt start: Int) {
        if numbers != nil {
            numbers!.replaceSubrange(start..<(start+new.count),with:new)
        } else {
            for (i,n) in new.enumerated() { values[start+i] = .number(n) }
        }
    }

    func slice(_ range: Range<Int>) -> PackedElements {
        if range == indices { return self }
        if let numbers {
            var slice = PackedElements()
            slice.numbers = Array(numbers[range])
            return slice
        }
        return PackedElements(Array(values[range]))
    }

    func visitValues(_ visit: (Value) -> Void) {
        values.forEach(visit)
    }
}

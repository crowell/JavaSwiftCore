// ECMAScript strings are sequences of 16-bit code units. Keep ordinary
// strings contiguous and share immutable subtrees for large repetitions,
// slices and concatenations. No Unicode normalization is performed.
private struct UTF16Fingerprint: Sendable {
    private static let base = UInt64.random(in: (1 << 32)...UInt64.max) | 1
    var hash: UInt64 = 0
    var power: UInt64 = 1
    init() {}
    init(_ units: ArraySlice<UInt16>) {
        for unit in units {
            hash = hash &* Self.base &+ UInt64(unit) &+ 1
            power = power &* Self.base
        }
    }
    func joined(_ tail: Self) -> Self {
        var result = Self()
        result.hash = hash &* tail.power &+ tail.hash
        result.power = power &* tail.power
        return result
    }
    func repeated(_ count: Int) -> Self {
        var result = Self(), step = self, remaining = count
        while remaining > 0 {
            if remaining & 1 != 0 { result = result.joined(step) }
            remaining >>= 1
            if remaining > 0 { step = step.joined(step) }
        }
        return result
    }
}

private final class UTF16Tree: Sendable {
    enum Contents: Sendable {
        case leaf(ArraySlice<UInt16>)
        case branch(UTF16Tree, UTF16Tree)
        case repeated(UTF16Tree)
    }

    let contents: Contents
    let count: Int
    let height: Int
    let fingerprint: UTF16Fingerprint
    private init(_ contents: Contents, count: Int, height: Int = 1) {
        self.contents = contents
        self.count = count
        self.height = height
        switch contents {
        case .leaf(let units): fingerprint = UTF16Fingerprint(units)
        case .branch(let l,let r): fingerprint = l.fingerprint.joined(r.fingerprint)
        case .repeated(let p): fingerprint = p.fingerprint.repeated(count/p.count)
        }
    }

    static func leaf(_ units: ArraySlice<UInt16>) -> UTF16Tree {
        UTF16Tree(.leaf(units),count:units.count)
    }
    private static func branch(_ a: UTF16Tree, _ b: UTF16Tree) -> UTF16Tree {
        UTF16Tree(.branch(a,b),count:a.count+b.count,height:max(a.height,b.height)+1)
    }
    private static func balanced(_ a: UTF16Tree, _ b: UTF16Tree) -> UTF16Tree {
        if a.height > b.height + 1, case .branch(let l,let r) = a.contents {
            if r.height > l.height, case .branch(let m,let n) = r.contents {
                return branch(branch(l,m),branch(n,b))
            }
            return branch(l,branch(r,b))
        }
        if b.height > a.height + 1, case .branch(let l,let r) = b.contents {
            if l.height > r.height, case .branch(let m,let n) = l.contents {
                return branch(branch(a,m),branch(n,r))
            }
            return branch(branch(a,l),r)
        }
        return branch(a,b)
    }
    static func joined(_ a: UTF16Tree, _ b: UTF16Tree) -> UTF16Tree {
        if a.count == 0 { return b }
        if b.count == 0 { return a }
        if a.height > b.height + 1, case .branch(let left,let right) = a.contents {
            return balanced(left,joined(right,b))
        }
        if b.height > a.height + 1, case .branch(let left,let right) = b.contents {
            return balanced(joined(a,left),right)
        }
        return branch(a,b)
    }
    func repeated(_ copies: Int) -> UTF16Tree {
        if copies == 0 { return Self.leaf([]) }
        if copies == 1 { return self }
        let pattern: UTF16Tree
        if case .repeated(let previous) = contents { pattern = previous } else { pattern = self }
        return UTF16Tree(.repeated(pattern),count:count*copies)
    }
    func sliced(_ range: Range<Int>) -> UTF16Tree {
        if range.count == count { return self }
        if range.isEmpty { return Self.leaf([]) }
        switch contents {
        case .leaf(let units):
            return Self.leaf(units[(units.startIndex + range.lowerBound)..<(units.startIndex + range.upperBound)])
        case .branch(let a,let b):
            if range.upperBound <= a.count { return a.sliced(range) }
            if range.lowerBound >= a.count { return b.sliced((range.lowerBound-a.count)..<(range.upperBound-a.count)) }
            return Self.joined(a.sliced(range.lowerBound..<a.count),b.sliced(0..<(range.upperBound-a.count)))
        case .repeated(let pattern):
            let offset = range.lowerBound % pattern.count
            let leading = offset == 0 ? 0 : min(range.count,pattern.count-offset)
            let rest = range.count-leading
            let start = pattern.sliced(offset..<(offset+leading))
            let middle = pattern.repeated(rest / pattern.count)
            return Self.joined(Self.joined(start,middle),pattern.sliced(0..<(rest % pattern.count)))
        }
    }

    // At a given offset the same leaf may cover many subsequent cycles.
    func run(at index: Int) -> (ArraySlice<UInt16>,Int,Int) {
        var node = self, offset = index
        var available = count-index
        while true {
            switch node.contents {
            case .leaf(let units): return (units,offset,available)
            case .repeated(let pattern):
                offset %= pattern.count
                if case .leaf(let units) = pattern.contents { return (units,offset,available) }
                available = min(available,pattern.count-offset)
                node = pattern
            case .branch(let l,let r):
                if offset < l.count {
                    available = min(available,l.count-offset)
                    node = l
                } else {
                    offset -= l.count
                    node = r
                }
            }
        }
    }
}

struct Units: RandomAccessCollection, MutableCollection, RangeReplaceableCollection, ExpressibleByArrayLiteral, Hashable, Sendable {
    private var flat: [UInt16] = []
    private var tree: UTF16Tree?
    init() {}
    init(arrayLiteral elements: UInt16...) { flat = elements }
    init<S: Sequence>(_ input: S) where S.Element == UInt16 { flat = Array(input) }
    init(_ value: Units) { self = value }
    init(_ input: Slice<Units>) { self = input.base.sliced(input.indices) }
    init(repeating value: UInt16, count: Int) {
        if count < 4096 { flat = Array(repeating:value,count:count) }
        else { tree = UTF16Tree.leaf([value]).repeated(count) }
    }
    private init(_ node: UTF16Tree) { tree = node }
    private var node: UTF16Tree { tree ?? UTF16Tree.leaf(flat[...]) }
    var startIndex: Int { 0 }
    var endIndex: Int { tree?.count ?? flat.count }
    var count: Int { endIndex }
    subscript(i: Int) -> UInt16 {
        get {
            guard let tree else { return flat[i] }
            precondition(i >= 0 && i < tree.count)
            let (leaf,offset,_) = tree.run(at:i)
            return leaf[leaf.startIndex+offset]
        }
        set {
            if tree == nil { flat[i] = newValue }
            else { replaceSubrange(i..<(i+1),with:CollectionOfOne(newValue)) }
        }
    }
    func decodedString(in bounds: Range<Int>) -> String {
        precondition(bounds.lowerBound >= 0 && bounds.upperBound <= count)
        guard !bounds.isEmpty else { return "" }
        guard let tree else { return String(decoding: flat[bounds], as: UTF16.self) }
        let (leaf, offset, available) = tree.run(at: bounds.lowerBound)
        let start = leaf.startIndex + offset
        if bounds.count <= available && bounds.count <= leaf.endIndex - start {
            return String(decoding: leaf[start..<(start + bounds.count)], as: UTF16.self)
        }
        return String(decoding: self[bounds], as: UTF16.self)
    }

    func sliced(_ bounds: Range<Int>) -> Units {
        precondition(bounds.lowerBound >= 0 && bounds.upperBound <= count)
        if bounds.count == count { return self }
        if bounds.isEmpty { return [] }
        if let tree { return Units(tree.sliced(bounds)) }
        return Units(flat[bounds])
    }
    func slice(from start: Double, to end: Double?) -> Units {
        func relative(_ value: Double) -> Int {
            if value.isNaN { return 0 }
            let n = value.rounded(.towardZero)
            if n >= Double(count) { return count }
            if n <= -Double(count) { return 0 }
            let i = Int(n)
            return i < 0 ? count + i : i
        }
        let lower = relative(start)
        let upper = end.map(relative) ?? count
        return sliced(lower..<Swift.max(lower, upper))
    }

    func repeated(to length: Int) -> Units {
        if isEmpty || length == 0 { return [] }
        if length <= count { return sliced(0..<length) }
        if length <= 2048 {
            var out: [UInt16] = []
            out.reserveCapacity(length)
            while out.count < length { out.append(contentsOf:prefix(length-out.count)) }
            return Units(out)
        }
        let source = node
        return Units(UTF16Tree.joined(source.repeated(length/count),source.sliced(0..<(length%count))))
    }
    static func + (a: Units, b: Units) -> Units {
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        if a.tree == nil && b.tree == nil && a.count+b.count <= 2048 { return Units(a.flat+b.flat) }
        return Units(UTF16Tree.joined(a.node,b.node))
    }
    mutating func append(_ unit: UInt16) {
        if tree == nil { flat.append(unit) } else { self = self + [unit] }
    }
    mutating func reserveCapacity(_ capacity: Int) {
        if tree == nil { flat.reserveCapacity(Swift.min(capacity,65536)) }
    }
    mutating func append(contentsOf units: Units) {
        if tree == nil && units.tree == nil && (units.count < 64 || count+units.count <= 2048) {
            flat.append(contentsOf:units.flat)
        } else { self = self + units }
    }
    mutating func append<S: Sequence>(contentsOf input: S) where S.Element == UInt16 {
        if tree == nil { flat.append(contentsOf:input) } else { append(contentsOf:Units(input)) }
    }
    static func += (a: inout Units, b: Units) { a.append(contentsOf:b) }
    mutating func replaceSubrange<C: Collection>(_ bounds: Range<Int>, with replacement: C) where C.Element == UInt16 {
        if tree == nil { flat.replaceSubrange(bounds,with:replacement); return }
        self = sliced(0..<bounds.lowerBound) + Units(replacement) + sliced(bounds.upperBound..<count)
    }

    static func codeUnitIndex(_ position: Double, count: Int) -> Int? {
        let n = position.isNaN ? 0 : position.rounded(.towardZero)
        return n >= 0 && n < Double(count) ? Int(n) : nil
    }

    // A sequential scan of a rope can reuse its current UTF-16 leaf. The
    // offset is in code units, including when a surrogate crosses two leaves.
    struct Reader {
        let text: Units
        private var leaf: ArraySlice<UInt16> = []
        private var start = 0, end = 0, offset = 0

        init(_ text: Units) { self.text = text }

        mutating func codeUnit(at position: Double) -> Double {
            guard let i = Units.codeUnitIndex(position,count:text.count) else { return .nan }
            if i < start || i >= end {
                let (data,local,available) = text.tree?.run(at:i) ?? (text.flat[...],i,text.count-i)
                leaf = data
                start = i
                end = i + Swift.min(available,data.count-local)
                offset = data.startIndex + local
            }
            return Double(leaf[offset + (i-start)])
        }
    }

    // Compare matching source spans without flattening either rope. ArraySlice
    // equality also handles identical storage without scanning a shared leaf.
    func matches(_ other: Units, in range: Range<Int>) -> Bool {
        guard range.lowerBound >= 0, range.upperBound <= count, range.upperBound <= other.count else { return false }
        var pos = range.lowerBound
        while pos < range.upperBound {
            let (a,i,n) = tree?.run(at:pos) ?? (flat[...],pos,count-pos)
            let (b,j,m) = other.tree?.run(at:pos) ?? (other.flat[...],pos,other.count-pos)
            let length = Swift.min(range.upperBound-pos,n,m,a.count-i,b.count-j)
            let x = a.startIndex+i, y = b.startIndex+j
            guard a[x..<(x+length)] == b[y..<(y+length)] else { return false }
            pos += length
        }
        return true
    }

    private func compare(_ other: Units) -> Int {
        if tree != nil && tree === other.tree { return 0 }
        let end = Swift.min(count,other.count)
        var pos = 0
        while pos < end {
            let (a,i,n) = tree?.run(at:pos) ?? (flat[...],pos,count-pos)
            let (b,j,m) = other.tree?.run(at:pos) ?? (other.flat[...],pos,other.count-pos)
            let length = Swift.min(n,m)
            // Two periodic sequences that agree for a full period of each
            // agree throughout the overlap (Fine–Wilf).
            let check = Swift.min(length,a.count+b.count)
            for k in 0..<check {
                let left = a[a.startIndex+(i+k)%a.count], right = b[b.startIndex+(j+k)%b.count]
                if left != right { return left < right ? -1 : 1 }
            }
            pos += length
        }
        return count == other.count ? 0 : count < other.count ? -1 : 1
    }
    static func == (a: Units, b: Units) -> Bool {
        if a.count != b.count { return false }
        if a.tree == nil && b.tree == nil { return a.flat == b.flat }
        if let l = a.tree, let r = b.tree, l.fingerprint.hash != r.fingerprint.hash { return false }
        return a.compare(b) == 0
    }
    func lexicographicallyPrecedes(_ other: Units) -> Bool {
        if tree == nil && other.tree == nil { return flat.lexicographicallyPrecedes(other.flat) }
        return compare(other) < 0
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(count)
        if count <= 256 {
            // Pack short identifiers into full words. Use the same order for
            // ropes and flat strings so equal sequences always hash alike.
            var index = 0
            while index + 4 <= count {
                let low = UInt64(self[index]) | (UInt64(self[index + 1]) << 16)
                let high = UInt64(self[index + 2]) | (UInt64(self[index + 3]) << 16)
                hasher.combine(low | (high << 32))
                index += 4
            }
            while index < count { hasher.combine(self[index]); index += 1 }
        } else {
            hasher.combine((tree?.fingerprint ?? UTF16Fingerprint(flat[...])).hash)
        }
    }
}


extension Units: Encodable {
    func encode(to encoder: any Encoder) throws {
        var values = encoder.unkeyedContainer()
        for unit in self { try values.encode(unit) }
    }
}

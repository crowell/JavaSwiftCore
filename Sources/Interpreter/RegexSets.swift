// The matcher tries class strings longest-first, in either matching direction.
struct RXStrings {
    let singles: Set<UInt32>
    let forward, backward: [UInt32:[[UInt32]]]
    let empty: Bool, mayContainStrings: Bool

    init(_ sequences: [[UInt32]], property: Bool = false) {
        var singles: Set<UInt32> = [], forward: [UInt32:[[UInt32]]] = [:], backward: [UInt32:[[UInt32]]] = [:]
        var empty = false
        for seq in sequences {
            if let first = seq.first, let last = seq.last {
                if seq.count == 1 { singles.insert(first) }
                else { forward[first,default:[]].append(seq); backward[last,default:[]].append(seq) }
            } else { empty = true }
        }
        self.singles = singles; self.forward = forward; self.backward = backward
        self.empty = empty; mayContainStrings = property || empty || !forward.isEmpty
    }

    init(emoji encoded: [String]) {
        var entries: [[UInt32]] = []
        for group in encoded {
            for entry in group.split(separator:" ") {
                if entry.contains("-") {
                    let range = entry.split(separator:"-").compactMap { UInt32($0,radix:16) }
                    if range.count == 2 { for c in range[0]...range[1] { entries.append([c]) } }
                } else { entries.append(entry.split(separator:":").compactMap { UInt32($0,radix:16) }) }
            }
        }
        self.init(entries,property:true)
    }
}

extension RXSet {
    var mayContainStrings: Bool {
        switch self {
        case .strings(let set): return set.mayContainStrings
        case .union(let parts): return parts.contains(where: { $0.mayContainStrings })
        case .intersection(let l, let r): return l.mayContainStrings && r.mayContainStrings
        case .difference(let l, _): return l.mayContainStrings
        default: return false
        }
    }

    func lengths<Points: RandomAccessCollection>(_ points: Points, _ pos: Int, backwards: Bool, flags: RXFlags) -> Set<Int>
    where Points.Element == UInt32, Points.Index == Int {
        let idx = backwards ? pos-1 : pos, valid = idx >= 0 && idx < points.count
        switch self {
        case .strings(let strings):
            var lengths: Set<Int> = strings.empty ? [0] : []
            guard valid else { return lengths }
            if matches(points[idx],flags) { lengths.insert(1) }
            let index = backwards ? strings.backward : strings.forward
            for key in rxVariants(points[idx],flags) {
                for seq in index[key] ?? [] {
                    let start = backwards ? pos-seq.count : pos
                    if start >= 0 && seq.count <= points.count-start && seq.indices.allSatisfy({ i in
                        let a = seq[i], b = points[start+i]
                        return a == b || flags.ignoreCase && rxFold(a,unicode:true) == rxFold(b,unicode:true)
                    }) { lengths.insert(seq.count) }
                }
            }
            return lengths
        case .union(let sets): return sets.reduce(into:Set<Int>()) { $0.formUnion($1.lengths(points,pos,backwards:backwards,flags:flags)) }
        case .intersection(let a,let b): return a.lengths(points,pos,backwards:backwards,flags:flags).intersection(b.lengths(points,pos,backwards:backwards,flags:flags))
        case .difference(let a,let b): return a.lengths(points,pos,backwards:backwards,flags:flags).subtracting(b.lengths(points,pos,backwards:backwards,flags:flags))
        default: return valid && matches(points[idx],flags) ? [1] : []
        }
    }
}

extension RXParser {
    private func checkClassCharacter(_ c: UInt32) throws {
        guard c < 128 else { return }
        if c == 0 || "()[]{}/-|".utf8.contains(UInt8(c)) { throw RXSyntax.pattern("invalid class set character") }
        if peek() == c && "!#$%&*+,.:;<=>?@^`~".utf8.contains(UInt8(c)) {
            throw RXSyntax.pattern("invalid operation in class set")
        }
    }

    mutating func classOperand(_ depth: Int) throws -> RXSet {
        guard let c = peek() else { throw RXSyntax.pattern("missing terminating ] for character class") }
        i += 1
        if c == 45 || c == 38 {
            guard let next = peek() else { throw RXSyntax.pattern("missing terminating ] for character class") }
            if next == c {
                let detail = peek(1) == nil || peek(1) == c ? "invalid class set character" : "invalid operation in class set"
                throw RXSyntax.pattern(detail)
            }
        }
        if c == 91 { return try characterClass(depth+1) }
        if c == 92 {
            if take(113) {
                guard take(123) else { throw RXSyntax.pattern("invalid escaped character for Unicode pattern") }
                var alternatives: [[UInt32]] = [], seq: [UInt32] = []
                while let x = peek() {
                    i += 1
                    if x == 125 { alternatives.append(seq); return .strings(RXStrings(alternatives)) }
                    if x == 124 { alternatives.append(seq); seq = []; continue }
                    if x == 92 {
                        guard case .range(let a,let b) = try escape(inClass:true), a == b else { throw RXSyntax.pattern("invalid escaped character for Unicode pattern") }
                        seq.append(a)
                    } else {
                        try checkClassCharacter(x); seq.append(x)
                    }
                }
                throw RXSyntax.pattern("missing terminating } for class string disjunction")
            }
            return try escape(inClass:true)
        }
        try checkClassCharacter(c)
        return .range(c,c)
    }

    mutating func unicodeClass(_ depth: Int, inverse: Bool) throws -> RXSet {
        var union: [RXSet] = [], binary: UInt32?, ranged = false
        while peek() != 93 {
            let first = try classOperand(depth)
            if peek() == 45 && peek(1) != 45 {
                i += 1
                guard binary == nil else { throw RXSyntax.pattern("invalid operation in class set") }
                guard peek() != nil else { throw RXSyntax.pattern("missing terminating ] for character class") }
                if case .strings = first { throw RXSyntax.pattern("invalid operation in class set") }
                if peek() == 91 || peek() == 92 && peek(1) == 113 { throw RXSyntax.pattern("invalid class set character") }
                let last = try classOperand(depth)
                guard case .range(let a,let aa) = first, case .range(let b,let bb) = last, a == aa, b == bb else {
                    throw RXSyntax.pattern("invalid range in character class for Unicode pattern")
                }
                guard a <= b else { throw RXSyntax.pattern("range out of order in character class") }
                union.append(.range(a,b)); ranged = true
            } else { union.append(first) }
            if let op = peek(), (op == 38 || op == 45), peek(1) == op {
                guard let next = peek(2), next != op else { throw RXSyntax.pattern("invalid class set character") }
                guard !ranged, binary == op || binary == nil && union.count == 1 else { throw RXSyntax.pattern("invalid operation in class set") }
                binary = op; i += 2
                guard peek() != 93 else { throw RXSyntax.pattern("invalid class set character") }
            } else if binary != nil && peek() != 93 { throw RXSyntax.pattern(peek() == nil ? "missing terminating ] for character class" : "invalid operation in class set") }
        }
        i += 1
        let result: RXSet
        if let binary, let first = union.first {
            guard union.count < 32 else { throw Problem.limit("character set operations") }
            result = union.dropFirst().reduce(first) { binary == 38 ? .intersection($0,$1) : .difference($0,$1) }
        } else { result = .union(union) }
        if inverse && result.mayContainStrings { throw RXSyntax.pattern("negated class set may contain strings") }
        return inverse ? .inverse(result) : result
    }
}

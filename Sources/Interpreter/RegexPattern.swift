enum RXSyntax: Error {
    case flags, pattern(String)
    func message(literal: Bool) -> String {
        switch self {
        case .flags: return literal ? "Invalid regular expression: invalid flags" : "Invalid flags supplied to RegExp constructor."
        case .pattern(let detail): return "Invalid regular expression: " + detail
        }
    }
}

struct RXFlags {
    let units: Units
    let unicode: Bool
    let ignoreCase: Bool
    let multiline: Bool
    let dotAll: Bool
    init(_ flags: Units) throws {
        let valid = Units("dgimsuvy".utf16)
        guard flags.allSatisfy(valid.contains), Set(flags).count == flags.count,
              !(flags.contains(117) && flags.contains(118)) else { throw RXSyntax.flags }
        units = valid.filter(flags.contains)
        unicode = flags.contains(117) || flags.contains(118)
        ignoreCase = flags.contains(105); multiline = flags.contains(109); dotAll = flags.contains(115)
    }
}

struct RXInput {
    enum Storage {
        case units(Units)
        case points([UInt32], offsets: [Int]?)
    }
    let unicode: Bool
    let storage: Storage
    var patternPoints: [UInt32] {
        switch storage {
        case .units(let text): return text.map(UInt32.init)
        case .points(let points,_): return points
        }
    }
    init(_ text: Units, unicode: Bool) {
        self.unicode = unicode
        if !unicode {
            // Prefix matches on long strings may inspect only a few units.
            // Legacy matching can use those units and their offsets directly.
            storage = text.count >= 4096 ? .units(text) : .points(text.map(UInt32.init),offsets:nil)
            return
        }
        var points: [UInt32] = [], offsets: [Int] = [], i = 0
        while i < text.count {
            offsets.append(i)
            var c = UInt32(text[i]); i += 1
            if (0xd800...0xdbff).contains(c), i < text.count, (0xdc00...0xdfff).contains(text[i]) {
                c = 0x10000 + (c-0xd800)*1024 + UInt32(text[i])-0xdc00
                i += 1
            }
            points.append(c)
        }
        offsets.append(i)
        storage = .points(points,offsets:offsets)
    }
}

private func rxFoldTable(_ encoded: String) -> (fold:[UInt32:UInt32],variants:[UInt32:[UInt32]]) {
    var fold: [UInt32:UInt32] = [:], variants: [UInt32:[UInt32]] = [:]
    for pair in encoded.split(separator:" ") {
        let parts = pair.split(separator:":")
        if parts.count == 2, let a = UInt32(parts[0],radix:16), let b = UInt32(parts[1],radix:16) {
            fold[a] = b; variants[b,default:[]].append(a)
        }
    }
    return (fold,variants)
}
private let rxCaseEquivalents = rxFoldTable(rxFoldPairs)
private let rxLegacyEquivalents = rxFoldTable(rxLegacyFoldPairs)

func rxFold(_ c: UInt32, unicode: Bool) -> UInt32 {
    if c < 128 {
        if unicode && (65...90).contains(c) { return c + 32 }
        if !unicode && (97...122).contains(c) { return c - 32 }
        return c
    }
    let table = unicode ? rxCaseEquivalents : rxLegacyEquivalents
    return table.fold[c] ?? c
}

func rxVariants(_ c: UInt32, _ f: RXFlags) -> [UInt32] {
    if !f.ignoreCase { return [c] }
    let folded = rxFold(c,unicode:f.unicode)
    let table = f.unicode ? rxCaseEquivalents : rxLegacyEquivalents
    return [folded] + (table.variants[folded] ?? [])
}

indirect enum RXSet {
    case strings(RXStrings)
    case range(UInt32, UInt32), union([RXSet]), inverse(RXSet), intersection(RXSet,RXSet), difference(RXSet,RXSet)
    case digits, word, space, property([ClosedRange<UInt32>], negated: Bool)

    func matches(_ c: UInt32, _ f: RXFlags) -> Bool {
        switch self {
        case .range(let lo,let hi):
            if c >= lo && c <= hi { return true }
            guard f.ignoreCase else { return false }
            if c < 128 && hi < 128 {
                guard (65...90).contains(c) || (97...122).contains(c) else { return false }
                let otherCase = c ^ 32
                return lo <= otherCase && otherCase <= hi
            }
            let folded = rxFold(c,unicode:f.unicode)
            if lo == hi { return folded == rxFold(lo,unicode:f.unicode) }
            if folded >= lo && folded <= hi { return true }
            let table = f.unicode ? rxCaseEquivalents : rxLegacyEquivalents
            return table.variants[folded]?.contains(where: { lo <= $0 && $0 <= hi }) ?? false
        case .strings(let set): return rxVariants(c,f).contains(where:set.singles.contains)
        case .digits: return (48...57).contains(c)
        case .space: return c <= 65535 && isJSSpace(UInt16(c))
        case .word:
            let x = f.unicode && f.ignoreCase ? rxFold(c,unicode:true) : c
            return (65...90).contains(x) || (97...122).contains(x) || (48...57).contains(x) || x == 95
        case .union(let sets): return sets.contains { $0.matches(c,f) }
        case .inverse(let s): return !s.matches(c,f)
        case .intersection(let a,let b): return a.matches(c,f) && b.matches(c,f)
        case .difference(let a,let b): return a.matches(c,f) && !b.matches(c,f)
        case .property(let ranges, let negated):
            func contains(_ x: UInt32) -> Bool {
                var lo = 0, hi = ranges.count
                while lo < hi {
                    let m = (lo+hi)/2, range = ranges[m]
                    if x < range.lowerBound { hi = m } else if x > range.upperBound { lo = m+1 } else { return true }
                }
                return false
            }
            // The pinned JSC evaluates Unicode property escapes against the original code point.
            return contains(c) != negated
        }
    }
}

private func rxPropertySet(_ text: String, negated: Bool) throws -> RXSet {
    let parts = text.split(separator:"=",omittingEmptySubsequences:false)
    var name = text
    if parts.count == 2 {
        let canon = ["General_Category":"gc","gc":"gc","Script":"sc","sc":"sc","Script_Extensions":"scx","scx":"scx"]
        guard let prop = canon[String(parts[0])] else { throw RXSyntax.pattern("invalid property expression") }
        name = prop + "=" + String(parts[1])
    }
    guard let encoded = rxUnicodeRanges(name) else { throw RXSyntax.pattern("invalid property expression") }
    let ranges = try encoded.split(separator:" ").map { entry -> ClosedRange<UInt32> in
        let pair = entry.split(separator:"-")
        guard let first = pair.first.flatMap({UInt32($0,radix:16)}), let last = pair.last.flatMap({UInt32($0,radix:16)}) else { throw InterpreterFault.invalidProgram }
        return first...last
    }
    return .property(ranges,negated:negated)
}

indirect enum RXNode {
    case set(RXSet), dot, anchor(UInt32), reference(Int), named(Units)
    case modifiers(RXFlags,RXFlags,RXNode)
    case sequence([RXNode]), choice([RXNode]), capture(Range<Int>,RXNode)
    case assertion(RXNode, positive: Bool, backwards: Bool)
    case repetition(RXNode, Int, Int?, greedy: Bool, captures: Range<Int>)
}

struct RXParser {
    let pattern: [UInt32]
    var flags: RXFlags
    var needsOffsetCheck = false
    var i = 0, captureCount = 0
    var names: [(Units,Int)] = []
    var references: [Units] = []
    private var branchPath: [Int:Int] = [:], namedPaths: [Units:[[Int:Int]]] = [:]
    private let hasNamed: Bool
    private let groupEnds: [Int: Int]
    private let total: Int
    init(_ text: Units, _ flags: RXFlags) {
        self.flags = flags
        let chars = RXInput(text,unicode:flags.unicode).patternPoints
        pattern = chars
        var n = 0, j = 0, classDepth = 0, named = false
        let nestedClasses = flags.units.contains(118)
        var open: [Int] = [], ends: [Int: Int] = [:]
        while j < chars.count {
            let c = chars[j]; j += 1
            if c == 92 { j += 1; continue }
            if c == 91 && (classDepth == 0 || nestedClasses) { classDepth += 1; continue }
            if c == 93 && classDepth > 0 { classDepth -= 1; continue }
            guard classDepth == 0 else { continue }
            if c == 40 {
                open.append(j - 1)
                if j == chars.count || chars[j] != 63 { n += 1 }
                else if j+2 < chars.count && chars[j+1] == 60 && ![33,61].contains(chars[j+2]) { n += 1; named = true }
            } else if c == 41, let start = open.popLast() { ends[start] = j - 1 }
        }
        groupEnds = ends
        total = n; hasNamed = named
    }
    func peek(_ d: Int = 0) -> UInt32? { i+d < pattern.count ? pattern[i+d] : nil }
    mutating func take(_ c: UInt32) -> Bool { if peek() == c { i += 1; return true }; return false }
    mutating func parse() throws -> RXNode {
        guard total <= 32_768 else { throw RXSyntax.pattern("too many captures") }
        let node = try alternatives(0)
        if needsOffsetCheck { _ = try node.checkedInputPosition(from:0,unicode:flags.unicode) }
        guard i == pattern.count else { throw RXSyntax.pattern("unmatched parentheses") }
        guard references.allSatisfy({ key in names.contains { $0.0 == key } }) else { throw RXSyntax.pattern("invalid \\k<> named backreference") }
        return node
    }
    mutating func alternatives(_ depth: Int) throws -> RXNode {
        guard depth < 32 else { throw Problem.limit("regular expression nesting") }
        let disjunction = i
        defer { branchPath[disjunction] = nil }
        var branches: [RXNode] = []
        repeat {
            branchPath[disjunction] = branches.count
            var seq: [RXNode] = []
            while let c = peek(), c != 41 && c != 124 {
                let before = captureCount + 1
                let node = try atom(depth)
                if let (lo,hi) = try quantifier() {
                    if lo >= 4096 { needsOffsetCheck = true }
                    if case .anchor = node { throw RXSyntax.pattern("invalid quantifier") }
                    if case .assertion(_,_,let back) = node, flags.unicode || back { throw RXSyntax.pattern("invalid quantifier") }
                    seq.append(.repetition(node,lo,hi,greedy:!take(63),captures:before..<captureCount+1))
                } else { seq.append(node) }
            }
            branches.append(.sequence(seq))
        } while take(124)
        return branches.count == 1 ? branches[0] : .choice(branches)
    }
    mutating func decimal() -> UInt64? {
        guard let c = peek(), (48...57).contains(c) else { return nil }
        var n: UInt64 = 0
        while let x = peek(), (48...57).contains(x) {
            let digit = UInt64(x - 48)
            n = n > (UInt64.max - digit) / 10 ? UInt64.max : n * 10 + digit
            i += 1
        }
        return n
    }
    mutating func quantifier(forContentRule: Bool = false) throws -> (Int,Int?)? {
        if take(42) { return (0,nil) }; if take(43) { return (1,nil) }; if take(63) { return (0,1) }
        let start = i
        if take(123), let n = decimal() {
            let m = take(44) ? decimal() : n
            if take(125) {
                guard n != UInt64.max else { throw RXSyntax.pattern("number too large in {} quantifier") }
                if let m, m < n { throw RXSyntax.pattern("numbers out of order in {} quantifier") }
                // The content rule compiler uses UInt32.max for an unbounded maximum.
                if forContentRule {
                    return (Int(clamping:n), m.flatMap { $0 >= UInt32.max ? nil : Int($0) })
                }
                return (Int(min(n, UInt64(UInt32.max))),m.flatMap { $0 >= UInt32.max ? nil : Int($0) })
            }
        }
        i = start
        return nil
    }
    mutating func groupName() throws -> Units {
        var units: Units = []
        while let c = peek(), c != 62 {
            i += 1
            let cp: UInt32
            if c == 92 { guard take(117), let u = unicodeEscape(braces:true) else { throw RXSyntax.pattern("invalid group specifier name") }; cp = u }
            else if (0xd800...0xdbff).contains(c), let low = peek(), (0xdc00...0xdfff).contains(low) {
                i += 1; cp = 0x10000 + (c - 0xd800) * 1024 + low - 0xdc00
            } else { cp = c }
            guard let s = Unicode.Scalar(cp), cp == 36 || cp == 95 || (units.isEmpty ? s.properties.isIDStart : s.properties.isIDContinue || cp == 0x200c || cp == 0x200d) else { throw RXSyntax.pattern("invalid group specifier name") }
            units += String(s).utf16
        }
        guard !units.isEmpty, take(62) else { throw RXSyntax.pattern("invalid group specifier name") }
        return units
    }
    mutating func atom(_ depth: Int) throws -> RXNode {
        guard let c = peek() else { throw Problem.js("SyntaxError") }
        i += 1
        switch c {
        case 46: return .dot
        case 94,36: return .anchor(c)
        case 91: return .set(try characterClass(depth))
        case 92:
            if take(98) { return .anchor(98) }; if take(66) { return .anchor(66) }
            if peek() == 107 && (hasNamed || flags.unicode) { guard peek(1) == 60 else { throw Problem.js("SyntaxError") }; i += 2; let n = try groupName(); references.append(n); return .named(n) }
            if let x = peek(), (49...57).contains(x) {
                let save = i
                if let n = decimal(), n <= total { return .reference(Int(n)) }
                if flags.unicode { throw RXSyntax.pattern("invalid backreference for Unicode pattern") }
                i = save
            }
            return .set(try escape(inClass:false))
        case 40:
            // Adjacent ordinary groups around the same body need one parse
            // frame. Number their captures in opening-parenthesis order.
            if var end = groupEnds[i-1], peek() != 63 || peek(1) == 58 {
                let first = captureCount + 1
                var levels = 0
                while true {
                    if take(63) { i += 1 } else { captureCount += 1 }
                    levels += 1
                    guard peek() == 40, groupEnds[i] == end-1, peek(1) != 63 || peek(2) == 58 else { break }
                    i += 1
                    end -= 1
                }
                let captures = first..<(captureCount + 1)
                let inner = try alternatives(depth + 1)
                guard i == end else { throw Problem.js("SyntaxError") }
                i += levels
                return captures.isEmpty ? inner : .capture(captures, inner)
            }
            var capture: Int?, assertion: (Bool,Bool)?, modified: RXFlags?
            if take(63) {
                if take(58) {}
                else if take(61) { assertion = (true,false) }
                else if take(33) { assertion = (false,false) }
                else if take(60) {
                    if take(61) { assertion = (true,true) }
                    else if take(33) { assertion = (false,true) }
                    else {
                        let n = try groupName()
                        for previous in namedPaths[n] ?? [] {
                            guard previous.contains(where: { key, value in branchPath[key].map { $0 != value } ?? false }) else { throw RXSyntax.pattern("duplicate group specifier name") }
                        }
                        namedPaths[n,default:[]].append(branchPath)
                        captureCount += 1; capture = captureCount; names.append((n,captureCount))
                    }
                } else {
                    guard let flag = peek(), [105,109,115,45].contains(flag) else {
                        throw RXSyntax.pattern("unrecognized character after (?")
                    }
                    var add: Units = [], remove: Units = [], subtracting = false
                    while let flag = peek(), flag != 58 {
                        i += 1
                        if flag == 45 {
                            guard !subtracting else { throw RXSyntax.pattern("invalid regular expression modifier") }
                            subtracting = true
                        } else {
                            guard [105,109,115].contains(flag) else { throw RXSyntax.pattern("unrecognized character after (?") }
                            let unit = UInt16(flag)
                            guard !(subtracting ? remove : add).contains(unit) else { throw RXSyntax.pattern("invalid regular expression modifier") }
                            if subtracting { remove.append(unit) } else { add.append(unit) }
                        }
                    }
                    let both = add + remove
                    guard !both.isEmpty, Set(both).count == both.count else { throw RXSyntax.pattern("invalid regular expression modifier") }
                    guard take(58) else { throw RXSyntax.pattern("missing )") }
                    modified = try RXFlags(flags.units.filter { !both.contains($0) } + add)
                }
            } else { captureCount += 1; capture = captureCount }
            let outer = flags
            if let modified { flags = modified }
            defer { flags = outer }
            let inner = try alternatives(depth+1)
            guard take(41) else { throw RXSyntax.pattern("missing )") }
            if let modified { return .modifiers(outer,modified,inner) }
            if let assertion { return .assertion(inner,positive:assertion.0,backwards:assertion.1) }
            if let capture { return .capture(capture..<(capture+1),inner) }
            return inner
        case 42,43,63: throw RXSyntax.pattern("nothing to repeat")
        case 123:
            i -= 1
            if try quantifier() != nil || flags.unicode { throw Problem.js("SyntaxError") }
            i += 1
        case 125,93: if flags.unicode { throw RXSyntax.pattern("unmatched ] or } bracket for Unicode pattern") }
        default: break
        }
        return .set(.range(c,c))
    }
    mutating func hexDigits(_ count: Int) -> UInt32? {
        let start = i; var n: UInt32 = 0
        for _ in 0..<count {
            guard let x = peek(), let digit = hexValue(x) else { i = start; return nil }
            i += 1; n = n*16+digit
        }
        return n
    }
    func hexValue(_ c: UInt32) -> UInt32? {
        if (48...57).contains(c) { return c-48 }
        if (65...70).contains(c) { return c-55 }
        if (97...102).contains(c) { return c-87 }
        return nil
    }
    mutating func unicodeEscape(braces: Bool) -> UInt32? {
        if braces && take(123) {
            let start = i; var n: UInt32 = 0
            while let c = peek(), let d = hexValue(c) { i += 1; n = n*16+d; if n > 0x10ffff { return nil } }
            guard i > start, take(125) else { return nil }
            return n
        }
        guard let c = hexDigits(4) else { return nil }
        if braces && (0xd800...0xdbff).contains(c), peek() == 92, peek(1) == 117 {
            let save = i; i += 2
            if let low = hexDigits(4), (0xdc00...0xdfff).contains(low) { return 0x10000+(c-0xd800)*1024+low-0xdc00 }
            i = save
        }
        return c
    }
    mutating func escape(inClass: Bool) throws -> RXSet {
        guard var c = peek() else { throw RXSyntax.pattern(#"\ at end of pattern"#) }
        i += 1
        switch c {
        case 100: return .digits
        case 68: return .inverse(.digits)
        case 119: return .word
        case 87: return .inverse(.word)
        case 115: return .space
        case 83: return .inverse(.space)
        case 112,80:
            if flags.unicode {
                guard take(123) else { throw RXSyntax.pattern("invalid property expression") }
                let start = i
                while let x = peek(), x != 125 { i += 1 }
                guard take(125) else { throw RXSyntax.pattern("invalid property expression") }
                let name = String(decoding:pattern[start..<i-1],as:UTF32.self)
                if flags.units.contains(118), let emoji = rxEmojiSequences(name) {
                    guard c == 112 else { throw RXSyntax.pattern("negated class set may contain strings") }
                    return .strings(RXStrings(emoji:emoji))
                }
                return try rxPropertySet(name,negated:c == 80)
            }
        case 110: c=10
        case 114: c=13
        case 116: c=9
        case 118: c=11
        case 102: c=12
        case 98 where inClass: c=8
        case 107 where hasNamed: throw RXSyntax.pattern("invalid escaped character for Unicode pattern")
        case 99:
            if let x = peek(), (65...90).contains(x) || (97...122).contains(x) || inClass && !flags.unicode && ((48...57).contains(x) || x == 95) { i += 1; c = x % 32 }
            else if flags.unicode { throw RXSyntax.pattern("invalid escaped character for Unicode pattern") }
            else { i -= 1; c = 92 }
        case 120,117:
            if let n = c == 120 ? hexDigits(2) : unicodeEscape(braces:flags.unicode) { c = n }
            else if flags.unicode { throw RXSyntax.pattern("invalid escaped character for Unicode pattern") }
        case 48...57:
            if flags.unicode {
                guard c == 48, !(peek().map { (48...57).contains($0) } ?? false) else { throw RXSyntax.pattern("invalid escaped character for Unicode pattern") }
                c = 0
            } else if c < 56 {
                c -= 48
                for _ in 0..<(c < 4 ? 2 : 1) {
                    if let x = peek(), (48...55).contains(x) { i += 1; c = c*8+x-48 } else { break }
                }
            }
        default:
            if flags.unicode, !"^$\\.*+?()[]{}|/".utf8.contains(UInt8(clamping:c)), !(inClass && (c == 45 || flags.units.contains(118) && c < 128 && "!#%&,:;<=>@~`".utf8.contains(UInt8(c)))) { throw RXSyntax.pattern("invalid escaped character for Unicode pattern") }
        }
        return .range(c,c)
    }
    mutating func classItem(_ depth: Int) throws -> RXSet {
        guard let c = peek() else { throw RXSyntax.pattern("missing terminating ] for character class") }
        i += 1
        if c == 92 { return try escape(inClass:true) }
        if c == 91 && flags.units.contains(118) { return try characterClass(depth+1) }
        return .range(c,c)
    }
    mutating func characterClass(_ depth: Int) throws -> RXSet {
        guard depth < 32 else { throw Problem.limit("character class nesting") }
        let inverse = take(94)
        if flags.units.contains(118) { return try unicodeClass(depth,inverse:inverse) }
        var sets: [RXSet] = []
        while peek() != 93 {
            let first = try classItem(depth)
            if peek() == 45, peek(1) != 93 {
                i += 1
                let second = try classItem(depth)
                if case .range(let a,let aa) = first, case .range(let b,let bb) = second, a == aa, b == bb {
                    guard a <= b else { throw RXSyntax.pattern("range out of order in character class") }
                    sets.append(.range(a,b))
                } else {
                    guard !flags.unicode else { throw RXSyntax.pattern("invalid range in character class for Unicode pattern") }
                    sets += [first,.range(45,45),second]
                }
            } else { sets.append(first) }
        }
        i += 1
        return inverse ? .inverse(.union(sets)) : .union(sets)
    }
}

private extension RXNode {
    // JSC stores prechecked input offsets as unsigned 32-bit UTF-16 counts.
    // A repeated parenthesized body has its own bounds check on each entry.
    func checkedInputPosition(from start: Int, unicode: Bool) throws -> Int {
        func advance(_ width: Int, _ count: Int) throws -> Int {
            guard count <= (Int(UInt32.max)-start)/width else { throw RXSyntax.pattern("pattern exceeds string length limits") }
            return start + width*count
        }
        func width(of set: RXSet) -> Int {
            guard unicode else { return 1 }
            switch set {
            case .range(let first,_): return first > 65535 ? 2 : 1
            case .union(let sets): return !sets.isEmpty && sets.allSatisfy({ width(of:$0) == 2 }) ? 2 : 1
            case .property(let ranges,let negated): return !negated && ranges.first.map { $0.lowerBound > 65535 } == true ? 2 : 1
            default: return 1
            }
        }
        switch self {
        case .set(let set): return try advance(width(of:set),1)
        case .dot: return try advance(1,1)
        case .sequence(let nodes):
            var position = start
            for node in nodes { position = try node.checkedInputPosition(from:position,unicode:unicode) }
            return position
        case .choice(let nodes):
            var minimum = Int(UInt32.max)
            for node in nodes { minimum = min(minimum,try node.checkedInputPosition(from:start,unicode:unicode)) }
            return minimum
        case .assertion(let body,_,let backwards):
            _ = try body.checkedInputPosition(from:backwards ? 0 : start,unicode:unicode)
            return start
        case .modifiers(_,_,let body),.capture(_,let body): return try body.checkedInputPosition(from:start,unicode:unicode)
        case .repetition(let body,let lo,let hi,_,_):
            if hi == 0 { return start }
            switch body {
            case .set(let set): return try advance(width(of:set),lo)
            case .dot: return try advance(1,lo)
            case .assertion where lo == 0: return start
            default:
                let end = try body.checkedInputPosition(from:start,unicode:unicode)
                if lo == 1 {
                    if hi != 1 { _ = try body.checkedInputPosition(from:end,unicode:unicode) }
                    return end
                }
                return start
            }
        case .reference,.named,.anchor: return start
        }
    }
}

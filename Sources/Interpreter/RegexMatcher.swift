private indirect enum RXOp {
    case strings(RXSet), consume(RXSet), dot, anchor(UInt32), reference([Int]), options(RXFlags), begin(Int), end(Int), fork(Int), jump(Int)
    case scan(RXSet?, Int, Int?, greedy: Bool)
    case look([RXOp], positive: Bool, backwards: Bool)
    case loop(Int, Int?, greedy: Bool, exit: Int, captures: Range<Int>), again(Int)
}

private struct RXCompiler {
    var ops: [RXOp] = []
    let names: [(Units, Int)]
    let backwards: Bool

    mutating func emit(_ node: RXNode) {
        switch node {
        case .set(let set): ops.append(set.mayContainStrings ? .strings(set) : .consume(set))
        case .dot: ops.append(.dot)
        case .anchor(let c): ops.append(.anchor(c))
        case .reference(let id): ops.append(.reference([id]))
        case .named(let name):
            ops.append(.reference(names.filter { $0.0 == name }.map { $0.1 }))
        case .modifiers(let outer,let inner,let body):
            ops.append(.options(inner)); emit(body); ops.append(.options(outer))
        case .sequence(let seq):
            if backwards { for child in seq.reversed() { emit(child) } }
            else { for child in seq { emit(child) } }
        case .choice(let branches):
            var jumps: [Int] = []
            for (i,node) in branches.enumerated() {
                let fork = ops.count
                if i+1 < branches.count { ops.append(.fork(0)) }
                emit(node)
                if i+1 < branches.count {
                    jumps.append(ops.count); ops.append(.jump(0))
                    ops[fork] = .fork(ops.count)
                }
            }
            for jump in jumps { ops[jump] = .jump(ops.count) }
        case .capture(let captures, let body):
            for id in captures { ops.append(.begin(id)) }
            emit(body)
            for id in captures.reversed() { ops.append(.end(id)) }
        case .assertion(let body, let positive, let back):
            var inner = RXCompiler(names:names, backwards:back)
            inner.emit(body)
            ops.append(.look(inner.ops, positive:positive, backwards:back))
        case .repetition(let atom,let min,let max,let greedy,let captures):
            switch atom {
            case .dot: ops.append(.scan(nil,min,max,greedy:greedy)); return
            case .set(let set) where !set.mayContainStrings:
                ops.append(.scan(set,min,max,greedy:greedy)); return
            default: break
            }
            let start = ops.count
            ops.append(.jump(0)); emit(atom); ops.append(.again(start))
            ops[start] = .loop(min,max,greedy:greedy,exit:ops.count,captures:captures)
        }
    }
}

private extension RXNode {
    var requiresFirstCharacter: Bool {
        switch self {
        case .dot: return true
        case .set(let set): return !set.mayContainStrings
        case .sequence(let terms): return terms.first?.requiresFirstCharacter == true
        case .choice(let branches): return branches.allSatisfy { $0.requiresFirstCharacter }
        case .capture(_, let body), .modifiers(_, _, let body): return body.requiresFirstCharacter
        case .repetition(let body, let minimum, _, _, _): return minimum > 0 && body.requiresFirstCharacter
        default: return false
        }
    }
}

private extension RXSet {
    var hasOnlyASCIIRanges: Bool {
        switch self {
        case .range(_, let upper): return upper < 128
        case .union(let members) where members.count <= 16:
            return members.allSatisfy {
                if case .range(_, let upper) = $0 { return upper < 128 }
                return false
            }
        default: return false
        }
    }
}

// An ASCII class can also match a non-ASCII point with the same case fold.
private func rxASCIIIndex(_ point: UInt32, flags: RXFlags) -> Int? {
    let value = point >= 128 && flags.ignoreCase ? rxFold(point, unicode: flags.unicode) : point
    return value < 128 ? Int(value) : nil
}

private struct RXStartFilter {
    let low: UInt64, high: UInt64

    init?(_ node: RXNode, flags: RXFlags) {
        guard case .choice(let branches) = node, branches.count <= 64 else { return nil }
        var low: UInt64 = 0, high: UInt64 = 0
        for branch in branches {
            // Every alternative must consume one of these characters before
            // it can succeed. An empty branch or an assertion uses the VM.
            guard case .sequence(let terms) = branch, case .set(let set)? = terms.first,
                  set.hasOnlyASCIIRanges else { return nil }
            for i in 0..<128 where set.matches(UInt32(i), flags) {
                if i < 64 { low |= UInt64(1) << i }
                else { high |= UInt64(1) << (i - 64) }
            }
        }
        self.low = low
        self.high = high
    }

    func contains(_ point: UInt32, flags: RXFlags) -> Bool {
        guard let i = rxASCIIIndex(point, flags: flags) else { return false }
        return (i < 64 ? low : high) & (UInt64(1) << (i & 63)) != 0
    }
}

// Shift-And tracks matched prefixes in a machine word. Each alternative occupies
// a separate run of bits. Equal widths make the first end also the earliest start.
private struct RXFixedSearch {
    let width: Int
    let starts: UInt64
    let ends: UInt64
    let masks: [UInt64]

    init?(_ node: RXNode, flags: RXFlags) {
        let branches: [RXNode]
        if case .choice(let choices) = node { branches = choices } else { branches = [node] }
        guard case .sequence(let first)? = branches.first, first.count >= 2,
              branches.count <= UInt64.bitWidth / first.count else { return nil }
        let width = first.count
        var sets: [RXSet] = []
        for branch in branches {
            guard case .sequence(let terms) = branch, terms.count == width else { return nil }
            for term in terms {
                guard case .set(let set) = term, set.hasOnlyASCIIRanges else { return nil }
                sets.append(set)
            }
        }

        var masks = [UInt64](repeating: 0, count: 128)
        var starts: UInt64 = 0
        for (position, set) in sets.enumerated() {
            let bit = UInt64(1) << position
            if position % width == 0 { starts |= bit }
            for ascii in masks.indices where set.matches(UInt32(ascii), flags) {
                masks[ascii] |= bit
            }
        }
        self.width = width
        self.masks = masks
        self.starts = starts
        ends = starts << (width - 1)
    }

    func find<Points: RandomAccessCollection>(in points: Points, from start: Int, sticky: Bool,
                                              flags: RXFlags) -> Range<Int>?
    where Points.Element == UInt32, Points.Index == Int {
        guard width <= points.endIndex - start else { return nil }
        let end = sticky ? start + width : points.endIndex
        var state: UInt64 = 0
        for index in start..<end {
            let mask = rxASCIIIndex(points[index], flags: flags).map { masks[$0] } ?? 0
            state = ((state << 1) | starts) & mask
            if state & ends != 0 { return (index + 1 - width)..<(index + 1) }
        }
        return nil
    }
}

private struct RXState {
    var pc = 0, pos: Int
    var options: RXFlags?
    var starts: [Int:Int] = [:], captures: [Int:Range<Int>] = [:]
    var loops: [Int:(Int,Int)] = [:]
}

private enum RXChoice {
    case state(RXState)
    // Adjacent backtracking positions share all capture and loop state.
    case positions(RXState, last: Int, step: Int)
}

private func rxLine(_ c: UInt32) -> Bool { c <= 65535 && isLineEnd(UInt16(c)) }

private func rxRun<Points: RandomAccessCollection>(_ code: [RXOp], points: Points, flags: RXFlags,
                   backwards: Bool, initial: RXState, budget: inout Int, splitEnd: Bool = false) throws -> RXState?
where Points.Element == UInt32, Points.Index == Int {
    var choices: [RXChoice] = []
    let step = backwards ? -1 : 1, pointCount = points.count
    var state = initial
    while true {
        path: while true {
            if state.pc == code.count { return state }
            guard budget > 0, choices.count < 65_536 else { throw Problem.limit("regular expression matching work") }
            budget -= 1
            let pc = state.pc, pos = state.pos, next = backwards ? pos-1 : pos
            state.pc += 1
            let flags = state.options ?? flags
            switch code[pc] {
            case .options(let value): state.options = value
            case .strings(let set):
                var lengths = set.lengths(points,pos,backwards:backwards,flags:flags).sorted()
                guard let first = lengths.popLast() else { break path }
                for n in lengths { var other = state; other.pos += step*n; choices.append(.state(other)) }
                state.pos += step*first
            case .consume(let set):
                guard next >= 0, next < pointCount, set.matches(points[next],flags) else { break path }
                state.pos += step
            case .scan(let set, let minimum, let maximum, let greedy):
                var count = 0, index = next
                while index >= 0 && index < pointCount && count < (maximum ?? Int.max) {
                    if let set { if !set.matches(points[index],flags) { break } }
                    else if !flags.dotAll && rxLine(points[index]) { break }
                    guard budget > 0 else { throw Problem.limit("regular expression matching work") }
                    budget -= 1; count += 1; index += step
                }
                guard count >= minimum else { break path }
                let first = greedy ? count : minimum, last = greedy ? minimum : count
                state.pos = pos + first*step
                if first != last {
                    var alternate = state
                    let delta = greedy ? -step : step
                    alternate.pos += delta
                    choices.append(.positions(alternate,last:pos+last*step,step:delta))
                }
            case .dot:
                guard next >= 0, next < pointCount, flags.dotAll || !rxLine(points[next]) else { break path }
                state.pos += step
            case .anchor(let c):
                if c == 94 {
                    guard pos == 0 || flags.multiline && rxLine(points[pos-1]) else { break path }
                } else if c == 36 {
                    guard pos == pointCount ? !splitEnd : flags.multiline && rxLine(points[pos]) else { break path }
                } else {
                    let before = pos > 0 && RXSet.word.matches(points[pos-1],flags)
                    let after = pos < pointCount && RXSet.word.matches(points[pos],flags)
                    guard (before != after) == (c == 98) else { break path }
                }
            case .begin(let id): state.starts[id] = pos
            case .end(let id):
                if let start = state.starts[id] { state.captures[id] = min(start,pos)..<max(start,pos) }
            case .reference(let ids):
                guard let range = ids.lazy.compactMap({ state.captures[$0] }).first else { continue }
                let start = backwards ? pos-range.count : pos
                guard start >= 0, range.count <= pointCount-start else { break path }
                for i in 0..<range.count {
                    let a = points[start+i], b = points[range.lowerBound+i]
                    guard a == b || flags.ignoreCase && rxFold(a,unicode:flags.unicode) == rxFold(b,unicode:flags.unicode) else { break path }
                }
                state.pos += step * range.count
            case .jump(let i): state.pc = i
            case .fork(let i):
                var alternate = state; alternate.pc = i; choices.append(.state(alternate))
            case .look(let child, let positive, let back):
                let probe = RXState(pos:pos,captures:state.captures)
                let result = try rxRun(child,points:points,flags:flags,backwards:back,initial:probe,budget:&budget,splitEnd:splitEnd)
                guard (result != nil) == positive else { break path }
                if let result { state.captures = result.captures }
            case .loop(let minimum, let maximum, let greedy, let exit, let captures):
                let count = state.loops[pc]?.0 ?? 0
                var stop = state
                stop.pc = exit; stop.loops[pc] = nil
                if let maximum, count >= maximum { state = stop; continue }
                state.loops[pc] = (count,pos)
                for id in captures { state.captures[id] = nil }
                if count >= minimum {
                    if greedy { choices.append(.state(stop)) } else { choices.append(.state(state)); state = stop }
                }
            case .again(let start):
                guard case .loop(let minimum,_,_,_,_) = code[start], let (count,before) = state.loops[start] else { throw InterpreterFault.invalidProgram }
                guard before != pos || count < minimum else { break path }
                state.loops[start] = (count+1,pos); state.pc = start
            }
        }
        guard let choice = choices.popLast() else { return nil }
        switch choice {
        case .state(let saved): state = saved
        case .positions(let saved,let last,let step):
            state = saved
            if saved.pos != last {
                var following = saved; following.pos += step
                choices.append(.positions(following,last:last,step:step))
            }
        }
    }
}

// Compiled programs are immutable. Each guest RegExp object owns its lastIndex.
final class JSRegExp {
    private enum Program {
        case fixed(RXFixedSearch)
        case backtracking([RXOp], RXStartFilter?)
    }
    let pattern: Units, flags: RXFlags, names: [(Units,Int)], captureCount: Int
    private let program: Program
    private let requiresFirstCharacter: Bool
    init(_ pattern: Units, _ flagText: Units, entireInput: Bool = false) throws {
        self.pattern = pattern
        flags = try RXFlags(flagText)
        guard pattern.count <= 1_048_576 else { throw RXSyntax.pattern("regular expression too large") }
        var parser = RXParser(pattern,flags)
        let node = try parser.parse()
        requiresFirstCharacter = node.requiresFirstCharacter
        names = parser.names; captureCount = parser.captureCount
        if !entireInput, let search = RXFixedSearch(node, flags: flags) {
            program = .fixed(search)
            return
        }
        var compiler = RXCompiler(names:names,backwards:false)
        // Add boundaries to the compiled expression so an invalid raw pattern
        // cannot become valid through concatenation with a wrapper group.
        if entireInput { compiler.ops.append(.anchor(94)) }
        compiler.emit(node)
        if entireInput { compiler.ops.append(.anchor(36)) }
        program = .backtracking(compiler.ops, entireInput ? nil : RXStartFilter(node, flags: flags))
    }

    func match(_ text: RXInput, at offset: Int, sticky: Bool) throws -> [Range<Int>?]? {
        switch text.storage {
        case .units(let units): return try match(units.lazy.map(UInt32.init),offsets:nil,at:offset,sticky:sticky)
        case .points(let points,let offsets): return try match(points,offsets:offsets,at:offset,sticky:sticky)
        }
    }

    private func match<Points: RandomAccessCollection>(_ points: Points, offsets: [Int]?, at offset: Int,
                                                      sticky: Bool) throws -> [Range<Int>?]?
    where Points.Element == UInt32, Points.Index == Int {
        let pointCount = points.count
        guard offset <= (offsets?.last ?? pointCount) else { return nil }
        var firstStart = max(0, offset)
        if let offsets {
            var lo = 0, hi = offsets.count
            while lo+1 < hi {
                let mid = (lo+hi)/2
                if offsets[mid] <= offset { lo = mid } else { hi = mid }
            }
            firstStart = lo
            // A consuming Unicode atom cannot start on the trail surrogate of
            // a pair. JSC resumes a non-sticky search at the next boundary.
            if offsets[lo] < offset {
                // A zero-width match can still occur at the exact UTF-16
                // cursor. Lookbehind sees the leading surrogate, forward
                // atoms cannot consume the trailing one, and this is not $.
                if !requiresFirstCharacter, case .backtracking(let ops,_) = program {
                    var prefix = Array(points.prefix(lo))
                    prefix.append(0xd800 + ((points[lo] - 0x10000) >> 10))
                    var budget = 2_000_000 + prefix.count
                    if let state = try rxRun(ops,points:prefix,flags:flags,backwards:false,
                                             initial:RXState(pos:prefix.count),budget:&budget,splitEnd:true) {
                        func unit(_ index: Int) -> Int { index == prefix.count ? offset : offsets[index] }
                        return (0...captureCount).map { id in
                            if id == 0 { return offset..<offset }
                            guard let range = state.captures[id] else { return nil }
                            return unit(range.lowerBound)..<unit(range.upperBound)
                        }
                    }
                }
                if sticky { return nil }
                firstStart += 1
            }
        }
        let code: [RXOp], startFilter: RXStartFilter?
        switch program {
        case .backtracking(let ops, let filter): (code, startFilter) = (ops, filter)
        case .fixed(let search):
            guard let range = search.find(in: points, from: firstStart, sticky: sticky, flags: flags) else { return nil }
            if let offsets { return [offsets[range.lowerBound]..<offsets[range.upperBound]] }
            return [range]
        }
        // Allow one linear scan of an accepted input in addition to the
        // bounded backtracking work. Legacy-mode indices are UTF-16 units.
        var budget = 2_000_000 + pointCount
        var lastStart = sticky ? firstStart : pointCount
        if case .anchor(94) = code.first, !flags.multiline {
            guard firstStart == 0 else { return nil }
            lastStart = 0
        }
        for i in firstStart...lastStart {
            if let startFilter {
                guard i < pointCount, startFilter.contains(points[i], flags: flags) else { continue }
            } else if case .consume(let first) = code.first,
               i == pointCount || !first.matches(points[i], flags) { continue }
            if let s = try rxRun(code,points:points,flags:flags,backwards:false,initial:RXState(pos:i),budget:&budget) {
                return (0...captureCount).map { id in
                    let capture = id == 0 ? i..<s.pos : s.captures[id]
                    guard let offsets, let capture else { return capture }
                    return offsets[capture.lowerBound]..<offsets[capture.upperBound]
                }
            }
        }
        return nil
    }
}

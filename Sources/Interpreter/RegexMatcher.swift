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

private func rxRun(_ code: [RXOp], input: RXInput, flags: RXFlags, backwards: Bool,
                   initial: RXState, budget: inout Int) throws -> RXState? {
    var choices: [RXChoice] = [.state(initial)]
    let points = input.points, step = backwards ? -1 : 1
    while let choice = choices.popLast() {
        var state: RXState
        switch choice {
        case .state(let saved): state = saved
        case .positions(let saved,let last,let step):
            state = saved
            if saved.pos != last {
                var following = saved; following.pos += step
                choices.append(.positions(following,last:last,step:step))
            }
        }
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
                guard points.indices.contains(next), set.matches(points[next],flags) else { break path }
                state.pos += step
            case .scan(let set, let minimum, let maximum, let greedy):
                var count = 0, index = next
                while points.indices.contains(index) && count < (maximum ?? Int.max) {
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
                guard points.indices.contains(next), flags.dotAll || !rxLine(points[next]) else { break path }
                state.pos += step
            case .anchor(let c):
                if c == 94 {
                    guard pos == 0 || flags.multiline && rxLine(points[pos-1]) else { break path }
                } else if c == 36 {
                    guard pos == points.count || flags.multiline && rxLine(points[pos]) else { break path }
                } else {
                    let before = pos > 0 && RXSet.word.matches(points[pos-1],flags)
                    let after = pos < points.count && RXSet.word.matches(points[pos],flags)
                    guard (before != after) == (c == 98) else { break path }
                }
            case .begin(let id): state.starts[id] = pos
            case .end(let id):
                if let start = state.starts[id] { state.captures[id] = min(start,pos)..<max(start,pos) }
            case .reference(let ids):
                guard let range = ids.lazy.compactMap({ state.captures[$0] }).first else { continue }
                let start = backwards ? pos-range.count : pos
                guard start >= 0, range.count <= points.count-start else { break path }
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
                let result = try rxRun(child,input:input,flags:flags,backwards:back,initial:probe,budget:&budget)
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
    }
    return nil
}

struct JSRegExp {
    let pattern: Units, flags: RXFlags, names: [(Units,Int)], captureCount: Int
    private let code: [RXOp]
    init(_ pattern: Units, _ flagText: Units, entireInput: Bool = false) throws {
        self.pattern = pattern
        flags = try RXFlags(flagText)
        guard pattern.count <= 1_048_576 else { throw RXSyntax.pattern("regular expression too large") }
        var parser = RXParser(pattern,flags)
        let node = try parser.parse()
        names = parser.names; captureCount = parser.captureCount
        var compiler = RXCompiler(names:names,backwards:false)
        // Add boundaries to the compiled expression so an invalid raw pattern
        // cannot become valid through concatenation with a wrapper group.
        if entireInput { compiler.ops.append(.anchor(94)) }
        compiler.emit(node)
        if entireInput { compiler.ops.append(.anchor(36)) }
        code = compiler.ops
    }

    func match(_ text: RXInput, at offset: Int, sticky: Bool) throws -> [Range<Int>?]? {
        guard let end = text.offsets.last, offset <= end else { return nil }
        var lo = 0, hi = text.offsets.count
        while lo+1 < hi {
            let mid = (lo+hi)/2
            if text.offsets[mid] <= offset { lo = mid } else { hi = mid }
        }
        // Allow one linear scan of an accepted input in addition to the
        // bounded backtracking work. Legacy-mode indices are UTF-16 units.
        var budget = 2_000_000 + text.points.count
        var lastStart = sticky ? lo : text.points.count
        if case .anchor(94) = code.first, !flags.multiline {
            guard lo == 0 else { return nil }
            lastStart = 0
        }
        for i in lo...lastStart {
            if case .consume(let first) = code.first,
               i == text.points.count || !first.matches(text.points[i], flags) { continue }
            if let s = try rxRun(code,input:text,flags:flags,backwards:false,initial:RXState(pos:i),budget:&budget) {
                return (0...captureCount).map { id in
                    (id == 0 ? i..<s.pos : s.captures[id]).map { text.offsets[$0.lowerBound]..<text.offsets[$0.upperBound] }
                }
            }
        }
        return nil
    }
}

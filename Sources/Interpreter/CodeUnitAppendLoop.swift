// Follow one provably uniform path through a counted loop on ASCII input.
// All branches and local assignments below come from guest instructions. The
// first code unit outside the proven range resumes the original loop body.
struct CodeUnitAppendLoop {
    private enum Term: Equatable {
        case local(Int), reference(Int), unit, number(Double), null, bool(Bool), undefined, length
        case readUnit(Int), append(Int), remainder(Int,Int), nextIndex
    }
    private struct Path {
        var stack: [Term] = [], values: [Int:Term] = [:], guards: [Int:Term] = [:]
        var input: Int?, output: Int?, completion: Term?
        var indexedBytes = false
        var cost = 0
        var decreasing: [Int:Int] = [:]

        mutating func requiring(_ slot: Int, _ term: Term) -> Bool {
            if let old = guards[slot] { return old == term }
            guards[slot] = term
            return true
        }

        mutating func truth(_ term: Term) -> Bool? {
            switch term {
            case .null, .undefined: return false
            case .bool(let yes): return yes
            case .number(let n): return n != 0 && !n.isNaN
            case .local(let slot): return requiring(slot,.null) ? false : nil
            default: return nil
            }
        }

        mutating func binary(_ op: NumericOperation, _ a: Term, _ b: Term, counter: Int, bound: Int) -> Term? {
            if a == .local(counter), b == .number(1), op == .add { return .nextIndex }
            // The batch runs only for integral 0 <= i < bound.
            if a == .nextIndex, b == .local(bound), op == .lessEqual { return .bool(true) }
            if a == .unit, b == .null, op == .strictEqual { return .bool(false) }
            guard case .number(let y) = b else { return nil }
            if case .local(let i) = a, op == .subtract, let delta = Int(exactly:y),
               (1...65536).contains(delta), decreasing[i] == nil {
                decreasing[i] = delta
                return .remainder(i,delta)
            }
            if case .remainder = a {
                if op == .less && y <= 0 { return .bool(false) }
                if op == .greater && y < 0 { return .bool(true) }
                return nil
            }
            let lo, hi: Double
            switch a {
            case .number(let x): lo = x; hi = x
            case .unit: lo = 0; hi = 127
            default: return nil
            }
            switch op {
            case .less, .lessEqual, .greater, .greaterEqual:
                let low = op.numberResult(lo,y), high = op.numberResult(hi,y)
                return low == high ? .bool(low != 0) : nil
            case .bitAnd where a == .unit && (uint32(y) & 127) == 127: return .unit
            default:
                guard lo == hi else { return nil }
                switch op.evaluate(lo,y) {
                case .bool(let yes): return .bool(yes)
                case .number(let n): return .number(n)
                default: return nil
                }
            }
        }

        mutating func walk(_ code: [Instruction], body: Int, update: Int, end: Int, counter: Int, bound: Int, inlineUpdate: Bool) -> Bool {
            var pc = body, blocks = 0
            while pc != update {
                guard (body..<end).contains(pc), cost < 512 else { return false }
                let i = pc
                pc += 1; cost += 1
                switch code[i] {
                case .jump(let dest), .branch(let dest,scopes:0,handlers:0): pc = dest
                case .enterBlock(let kinds,let functions) where kinds.isEmpty && functions.isEmpty:
                    blocks += 1
                case .leave where blocks > 0:
                    blocks -= 1
                case .duplicate, .dispatchSwitch:
                    guard let value = stack.last else { return false }
                    stack.append(value)
                case .bindingReference(_,let site):
                    guard let slot = site.writableLocalSlot else { return false }
                    stack.append(.reference(slot))
                case .readForUpdate:
                    guard case .reference(let slot) = stack.last else { return false }
                    stack.append(values[slot] ?? .local(slot))
                case .assign:
                    guard let term = stack.popLast(), case .reference(let slot) = stack.popLast(),
                          ![input,output].contains(slot),
                          slot != counter || (inlineUpdate && term == .nextIndex && values[counter] == nil) else { return false }
                    switch term {
                    case .number, .unit, .bool, .null, .undefined, .length, .remainder, .nextIndex: break
                    default: return false
                    }
                    values[slot] = term; stack.append(term)
                case .localValue(_,_,let slot):
                    guard pc < end, case .read = code[pc] else { return false }
                    pc += 1; stack.append(values[slot] ?? .local(slot))
                case .indexedValue:
                    guard pc < end, case .read = code[pc], stack.popLast() == .local(counter),
                          case .local(let slot) = stack.popLast(),
                          input == nil || (indexedBytes && input == slot) else { return false }
                    pc += 1
                    input = slot
                    indexedBytes = true
                    stack.append(.unit)
                case .push(.number(let n)): stack.append(.number(n))
                case .push(.null): stack.append(.null)
                case .push(.bool(let yes)): stack.append(.bool(yes))
                case .memberValue(let key,true):
                    guard pc+1 < end, case .property = code[pc], case .prepareCall = code[pc+1],
                          case .local(let slot) = stack.popLast() else { return false }
                    pc += 2
                    if key == Self.charCodeKey { stack.append(.readUnit(slot)) }
                    else if key == Self.pushKey { stack.append(.append(slot)) }
                    else { return false }
                case .call(1,false):
                    guard let arg = stack.popLast(), let method = stack.popLast() else { return false }
                    switch method {
                    case .readUnit(let slot):
                        guard !indexedBytes, arg == .local(counter), input == nil || input == slot else { return false }
                        input = slot; stack.append(.unit)
                    case .append(let slot):
                        guard arg == .unit, output == nil else { return false }
                        output = slot; stack.append(.length)
                    default: return false
                    }
                case .arithmetic(let op):
                    guard let b = stack.popLast(), let a = stack.popLast(), let v = binary(op,a,b,counter:counter,bound:bound) else { return false }
                    stack.append(v)
                case .shortCircuit(let op,let dest):
                    guard op == "||" || op == "&&", let t = stack.popLast(), let yes = truth(t) else { return false }
                    if yes == (op == "||") { stack.append(t); pc = dest }
                case .jumpIfFalse(let dest):
                    guard let term = stack.popLast(), let yes = truth(term) else { return false }
                    if !yes { pc = dest }
                case .clearCompletion: completion = .undefined
                case .complete: guard let t = stack.popLast() else { return false }; completion = t
                case .discard: guard stack.popLast() != nil else { return false }
                default: return false
                }
            }
            return stack.isEmpty && blocks == 0
        }
        static let pushKey = Units("push".utf16), charCodeKey = Units("charCodeAt".utf16)
    }

    private let path: Path
    private let input, output, counter, bound, iterationCost: Int
    let body, test: Int

    init?(_ code: [Instruction], branch: Int) {
        let test = branch-6
        guard test >= 0, case .jump(let body) = code[branch], body < code.count,
              case .localValue(_,_,let counter) = code[test], case .read = code[test+1],
              case .localValue(_,_,let bound) = code[test+2], bound != counter, case .read = code[test+3],
              case .arithmetic(.less) = code[test+4], case .jumpIfFalse(let end) = code[test+5],
              end > body, end <= code.count, end-body <= 768 else { return nil }
        let inlineUpdate = body == branch+2
        if inlineUpdate {
            guard case .jump(test) = code[branch+1] else { return nil }
        } else {
            guard body == branch+5, case .updateIdentifier(_,_,1,_,counter) = code[branch+1],
                  case .update(1,_) = code[branch+2], case .discard = code[branch+3],
                  case .jump(test) = code[branch+4] else { return nil }
        }
        var path = Path()
        guard path.walk(code,body:body,update:branch+1,end:end,counter:counter,bound:bound,inlineUpdate:inlineUpdate),
              !inlineUpdate || path.values[counter] == .nextIndex,
              let input = path.input, let output = path.output, input != output,
              [input,output,bound].allSatisfy({ path.values[$0] == nil }),
              path.decreasing.allSatisfy({ i,delta in path.values[i] == .remainder(i,delta) }),
              path.guards.allSatisfy({ slot,t in path.values[slot] == nil || path.values[slot] == t }) else { return nil }
        if let last = path.completion {
            switch last { case .unit,.number,.bool,.length,.null,.undefined,.remainder,.nextIndex: break; default: return nil }
        }
        self.path = path; self.input = input; self.output = output; self.counter = counter; self.bound = bound
        self.test = test; self.body = body
        iterationCost = path.cost + (inlineUpdate ? 6 : 8)
    }

    func run(in realm: JavaScriptRealm, environment: ScopeHandle, budget: Int) -> (cost:Int, completion:Value?)? {
        let locals = realm.scopes[environment].values
        guard case .number(let i) = locals[slot:counter], let start = Int(exactly:i), start >= 0,
              case .number(let n) = locals[slot:bound], let limit = Int(exactly:n), limit > start,
              case .object(let id) = locals[slot:output], let length = realm.heap.read(id,{ $0.arrayLength }),
              realm.directDataProperty(id,Path.pushKey)?.same(realm.builtin("Array.prototype.push")) == true else { return nil }
        enum Source { case text(Units), bytes(BinaryView) }
        let source: Source, available: Int
        if path.indexedBytes {
            guard case .object(let buffer) = locals[slot:input],
                  let view = realm.heap.read(buffer,{ $0.proxy == nil ? $0.view : nil }),
                  view.kind == .uint8 || view.kind == .clamped, !view.store.shared,
                  let size = view.byteCount, start < size else { return nil }
            source = .bytes(view)
            available = size
        } else {
            guard case .string(let text) = locals[slot:input], start < text.count,
                  let proto = realm.prototypes["String"],
                  realm.directDataProperty(proto,Path.charCodeKey)?.same(realm.builtin("String.prototype.charCodeAt")) == true else { return nil }
            source = .text(text)
            available = text.count
        }
        for (slot,expected) in path.guards {
            switch (locals[slot:slot],expected) {
            case (.null,.null): break
            case (.number(let n),.number(let x)) where n == x: break
            default: return nil
            }
        }
        var count = min(budget/iterationCost, min(limit,available)-start, Int(UInt32.max-length), 8192)
        for (slot,delta) in path.decreasing {
            guard case .number(let initial) = locals[slot:slot] else { return nil }
            if initial == .infinity { continue }
            guard let exact = Int(exactly:initial), (0...9_007_199_254_740_991).contains(exact) else { return nil }
            count = min(count,exact/delta)
        }
        guard count > 0 else { return nil }
        var bytes: [Value] = []
        bytes.reserveCapacity(count)
        switch source {
        case .text(let text):
            var reader = Units.Reader(text)
            for index in start..<start+count {
                let unit = reader.codeUnit(at:Double(index))
                guard unit < 128 else { break }
                bytes.append(.number(unit))
            }
        case .bytes(let view):
            guard var reader = view.store.numericReader(at:view.offset+start) else { return nil }
            for index in start..<start+count {
                let byte = reader.bits(at:view.offset+index,width:1)
                guard byte < 128 else { break }
                bytes.append(.number(Double(byte)))
            }
        }
        guard let last = bytes.last, let end = realm.heap.pushPacked(id,count:Int(length),values:bytes) else { return nil }
        func value(_ term: Term) -> Value {
            switch term {
            case .unit: last
            case .number(let n): .number(n)
            case .bool(let b): .bool(b)
            case .null: .null
            case .length: .number(Double(end))
            case .nextIndex: .number(Double(start+bytes.count))
            case .remainder(let slot,let delta):
                if case .number(let initial) = locals[slot:slot] { .number(initial-Double(bytes.count*delta)) }
                else { .undefined }
            default: .undefined
            }
        }
        var writes = path.values.map { ($0.key,value($0.value)) }
        if path.values[counter] == nil { writes.append((counter,.number(Double(start+bytes.count)))) }
        for (slot,v) in writes { realm.scopes[environment].values[slot:slot] = v }
        return (bytes.count*iterationCost-5,path.completion.map(value))
    }
}

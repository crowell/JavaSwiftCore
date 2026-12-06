// Batch a counted loop whose body applies numeric arithmetic to one array
// element. Expressions come from the guest bytecode; only invariant numeric
// inputs and primitive string data may be hoisted across iterations.
struct IndexedNumericLoop {
    private enum Node {
        case counter, literal(Double), local(Int), binding(Units), length(Int)
        case binary(NumericOperation, Int, Int), codeUnit(text: Int, index: Int)
    }
    private enum Operand { case local(Int), register(Int), method(Int) }
    private struct Expressions {
        let counter: Int
        var nodes: [Node] = [.counter]
        var varies = [true]
        var texts: [Int] = []
        var needsMethod = false

        mutating func emit(_ node: Node, varying: Bool = false) -> Int {
            nodes.append(node)
            varies.append(varying)
            return nodes.count - 1
        }
        mutating func text(_ slot: Int) -> Int {
            if let i = texts.firstIndex(of:slot) { return i }
            texts.append(slot)
            return texts.count-1
        }
        mutating func number(_ operand: Operand?) -> Int? {
            switch operand {
            case .register(let r): return r
            case .local(let slot): return slot == counter ? 0 : emit(.local(slot))
            default: return nil
            }
        }
        mutating func parse(_ code: [Instruction], _ range: Range<Int>) -> Int? {
            var pc = range.lowerBound, stack: [Operand] = []
            while pc < range.upperBound {
                switch code[pc] {
                case .push(.number(let n)): stack.append(.register(emit(.literal(n))))
                case .localValue(_,_,let slot):
                    guard pc+1 < range.upperBound, case .read = code[pc+1] else { return nil }
                    stack.append(.local(slot))
                    pc += 1
                case .readIdentifier(_,let site):
                    guard pc+1 < range.upperBound, case .read = code[pc+1] else { return nil }
                    stack.append(.register(emit(.binding(site.key))))
                    pc += 1
                case .memberValue(let key, let callee):
                    guard pc+2 < range.upperBound, case .local(let slot) = stack.popLast(), slot != counter else { return nil }
                    let id = text(slot)
                    if !callee, key == Units("length".utf16), case .indexedValue = code[pc+1], case .read = code[pc+2] {
                        stack.append(.register(emit(.length(id))))
                    } else if callee, key == Units("charCodeAt".utf16), case .property = code[pc+1], case .prepareCall = code[pc+2] {
                        stack.append(.method(id))
                        needsMethod = true
                    } else { return nil }
                    pc += 2
                case .call(1,false):
                    guard let index = number(stack.popLast()), case .method(let id) = stack.popLast() else { return nil }
                    stack.append(.register(emit(.codeUnit(text:id,index:index), varying:varies[index])))
                case .arithmetic(let op):
                    guard Self.numeric(op), let b = number(stack.popLast()), let a = number(stack.popLast()) else { return nil }
                    stack.append(.register(emit(.binary(op,a,b), varying:varies[a] || varies[b])))
                default: return nil
                }
                pc += 1
            }
            return stack.count == 1 ? number(stack.last) : nil
        }
        static func numeric(_ op: NumericOperation) -> Bool {
            switch op {
            case .add, .subtract, .multiply, .divide, .remainder, .bitAnd, .bitOr, .bitXor, .left, .right, .unsignedRight: true
            default: false
            }
        }
    }

    private let expressions: Expressions
    private enum Step {
        case binary(Int, NumericOperation, Int, Int)
        case remainder(Int, Int, UInt32)
        case codeUnit(Int, Int, Int)
    }
    private let fixed: [Int]
    private let varying: [Step]
    private let limit, stride, index, operand, array: Int
    private let inclusive: Bool
    private let operation: NumericOperation
    private let testCost, iterationCost: Int
    let body, test: Int

    init?(_ code: [Instruction], branch: Int) {
        guard branch >= 4, case .jump(let body) = code[branch], body >= branch+5, body < code.count,
              case .jumpIfFalse(let end) = code[branch-1], end > body+6, end <= code.count,
              end-branch < 160, case .jump(let test) = code[body-1], test >= 0, test+3 < branch-1,
              case .localValue(_,_,let counter) = code[test], case .read = code[test+1],
              case .arithmetic(let cmp) = code[branch-2], cmp == .less || cmp == .lessEqual,
              case .jump(let update) = code[end-1], update == branch+1 else { return nil }
        var builder = Expressions(counter:counter)
        guard let bound = builder.parse(code,test+2..<branch-2), !builder.varies[bound] else { return nil }
        let step: Int
        if case .bindingReference(_,let site) = code[update], site.writableLocalSlot == counter,
           case .readForUpdate = code[update+1], update+2 < body-4,
           case .arithmetic(.add) = code[body-4], case .assign = code[body-3], case .discard = code[body-2],
           let r = builder.parse(code,update+2..<body-4), !builder.varies[r] {
            step = r
        } else if body == update+4, case .updateIdentifier(_,_,1,_,let writable) = code[update], writable == counter,
                  case .update(1,_) = code[update+1], case .discard = code[update+2] {
            step = builder.emit(.literal(1))
        } else { return nil }
        var first = body
        if case .jump(let next) = code[first], next == first+1 { first += 1 }
        guard first+3 < end-4, case .localValue(_,_,let array) = code[first], array != counter,
              case .read = code[first+1], case .complete = code[end-2], case .assign = code[end-3],
              case .arithmetic(let op) = code[end-4], Expressions.numeric(op),
              let split = (first+2..<end-4).first(where:{ if case .indexedReadForUpdate = code[$0] { true } else { false } }),
              split+2 < end-4, case .readForUpdate = code[split+1],
              let index = builder.parse(code,first+2..<split), let rhs = builder.parse(code,split+2..<end-4) else { return nil }
        self.test = test
        self.body = body
        self.array = array
        limit = bound
        stride = step
        self.index = index
        operand = rhs
        operation = op
        inclusive = cmp == .lessEqual
        expressions = builder
        fixed = builder.nodes.indices.dropFirst().filter { !builder.varies[$0] }
        var steps: [Step] = []
        for r in builder.nodes.indices.dropFirst() where builder.varies[r] {
            switch builder.nodes[r] {
            case .binary(.remainder,let a,let b):
                if case .literal(let divisor) = builder.nodes[b], let d = UInt32(exactly:divisor), d.nonzeroBitCount == 1 {
                    steps.append(.remainder(r,a,d))
                } else { steps.append(.binary(r,.remainder,a,b)) }
            case .binary(let op,let a,let b): steps.append(.binary(r,op,a,b))
            case .codeUnit(let text,let index): steps.append(.codeUnit(r,text,index))
            default: return nil
            }
        }
        varying = steps
        func dispatches(_ range: Range<Int>) -> Int {
            var pc = range.lowerBound, count = 0
            while pc < range.upperBound {
                switch code[pc] {
                case .localValue, .readIdentifier, .indexedReadForUpdate, .updateIdentifier: pc += 2
                case .memberValue: pc += 3
                default: pc += 1
                }
                count += 1
            }
            return count
        }
        testCost = dispatches(test..<update)
        iterationCost = dispatches(update..<end)
    }

    struct Result {
        let counterSlot: Int
        let counter, completion: Double
        let cost: Int
    }

    func run(in realm: JavaScriptRealm, environment: ScopeHandle, budget: Int) -> Result? {
        let values = realm.scopes[environment].values
        guard budget >= iterationCost, case .number(let counter) = values[slot:expressions.counter],
              case .object(let id) = values[slot:array], realm.heap.read(id, { $0.arrayLength != nil && $0.view == nil }) else { return nil }
        var texts: [Units.Reader] = []
        for slot in expressions.texts {
            guard case .string(let text) = values[slot:slot] else { return nil }
            texts.append(Units.Reader(text))
        }
        if expressions.needsMethod {
            guard let proto = realm.prototypes["String"],
                  case .constructor("String.prototype.charCodeAt",_) = realm.directDataProperty(proto,Units("charCodeAt".utf16)) else { return nil }
        }
        var regs = [Double](repeating:0,count:expressions.nodes.count)
        for r in fixed {
            switch expressions.nodes[r] {
            case .counter: return nil
            case .literal(let n): regs[r] = n
            case .local(let slot):
                guard case .number(let n) = values[slot:slot] else { return nil }
                regs[r] = n
            case .binding(let key):
                guard case .number(let n) = realm.scalarBinding(key,environment:environment) else { return nil }
                regs[r] = n
            case .length(let text): regs[r] = Double(texts[text].text.count)
            case .binary(let op,let a,let b): regs[r] = op.numberResult(regs[a],regs[b])
            case .codeUnit(let text,let index): regs[r] = texts[text].codeUnit(at:regs[index])
            }
        }
        let step = regs[stride], upper = regs[limit]
        guard step > 0, step.isFinite else { return nil }
        return realm.heap.withWritableDenseElements(id) { elements -> Result? in
            execute(elements:&elements,regs:&regs,texts:&texts,start:counter,upper:upper,step:step,budget:budget)
        } ?? nil
    }

    private func execute(elements: inout PackedElements, regs: inout [Double], texts: inout [Units.Reader],
                         start: Double, upper: Double, step: Double, budget: Int) -> Result? {
        var counter = start
        var cost = 0, completion = 0.0
        let count = min(256, 1 + (budget-iterationCost)/(testCost+iterationCost))
        iterations: for _ in 0..<count {
            guard inclusive ? counter <= upper : counter < upper else { break }
            regs[0] = counter
            for operation in varying {
                switch operation {
                case .binary(let r,let op,let a,let b): regs[r] = op.numberResult(regs[a],regs[b])
                case .codeUnit(let r,let text,let i): regs[r] = texts[text].codeUnit(at:regs[i])
                case .remainder(let r,let a,let d):
                    let n = regs[a]
                    if n.sign == .plus, let i = UInt32(exactly:n) { regs[r] = Double(i & (d-1)) }
                    else { regs[r] = n.truncatingRemainder(dividingBy:Double(d)) }
                }
            }
            guard let raw = UInt32(exactly:regs[index]), raw < UInt32.max, Int(raw) <= elements.count else { break }
            let i = Int(raw)
            let lhs: Double
            if i == elements.count { lhs = .nan }
            else {
                switch elements[i] {
                case .number(let n): lhs = n
                case .undefined: lhs = .nan
                default: break iterations
                }
            }
            let n = operation.numberResult(lhs,regs[operand])
            if i == elements.count { elements.append(.number(n)) }
            else { elements[i] = .number(n) }
            cost += cost == 0 ? iterationCost : testCost+iterationCost
            completion = n
            counter += step
        }
        return cost == 0 ? nil : Result(counterSlot:expressions.counter,counter:counter,completion:completion,cost:cost)
    }
}

// A counted loop builds a vector from a sequence of products. There are
// two useful access patterns: consecutive rows times a fixed vector, and
// a fixed row times consecutive columns. The bytecode supplies every index,
// including the order of the terms and the loop bound.
struct PackedDotLoop {
    private struct Term {
        let left, right: Int
    }
    private let terms: [Term]
    private let output, left, right: Int
    private let outputRow, leftRow: Int?
    let test, body, counter, count, cost: Int

    init?(_ code: [Instruction], branch: Int) {
        guard branch >= 5, case .jump(let body) = code[branch], body == branch+5,
              body < code.count, case .jumpIfFalse(let end) = code[branch-1],
              end > body+6, end <= code.count, end-body < 512,
              case .jump(let test) = code[body-1], test >= 0, test+5 == branch,
              case .localValue(_,_,let counter) = code[test], case .read = code[test+1],
              case .push(.number(let bound)) = code[test+2], case .arithmetic(.less) = code[test+3],
              let count = Int(exactly:bound), (1...64).contains(count),
              case .updateIdentifier(_,_,1,_,let slot) = code[branch+1], slot == counter,
              case .update(1,_) = code[branch+2], case .discard = code[branch+3],
              case .assign = code[end-3], case .complete = code[end-2],
              case .jump(let update) = code[end-1], update == branch+1 else { return nil }

        var pc = body, skipped = 0
        if case .jump(let next) = code[pc], next == pc+1 { pc += 1 }
        func local() -> Int? {
            guard pc+1 < end-3, case .localValue(_,_,let slot) = code[pc],
                  case .read = code[pc+1] else { return nil }
            pc += 2
            skipped += 1
            return slot
        }
        func indexed() -> Bool {
            guard pc+1 < end-3, case .indexedValue = code[pc], case .read = code[pc+1] else { return false }
            pc += 2
            skipped += 1
            return true
        }
        func offset() -> Int? {
            guard pc < end-3, case .push(.number(let n)) = code[pc],
                  let k = Int(exactly:n), k >= 0, k < Int(UInt32.max) else { return nil }
            pc += 1
            return k
        }
        guard let output = local(), output != counter, let first = local() else { return nil }
        if first != counter {
            guard indexed(), local() == counter else { return nil }
        }
        guard pc < end-3, case .property = code[pc] else { return nil }
        pc += 1
        var terms: [Term] = []
        var operands: (Int,Int,Int)?
        while pc < end-3 {
            guard let a = local(), a != counter, let row = local(), indexed(),
                  let i = offset(), indexed(), let b = local(), b != counter,
                  let j = offset(), indexed() else { return nil }
            if row != counter {
                guard local() == counter, indexed() else { return nil }
            }
            if let operands {
                guard operands == (a,b,row) else { return nil }
            } else { operands = (a,b,row) }
            guard pc < end-3, case .arithmetic(.multiply) = code[pc] else { return nil }
            pc += 1
            if !terms.isEmpty {
                guard pc < end-3, case .arithmetic(.add) = code[pc] else { return nil }
                pc += 1
            }
            terms.append(Term(left:i,right:j))
        }
        guard let (a,b,row) = operands, !terms.isEmpty else { return nil }
        self.terms = terms
        self.counter = counter
        self.count = count
        self.test = test
        self.body = body
        self.output = output
        self.outputRow = first == counter ? nil : first
        self.left = a
        self.leftRow = row == counter ? nil : row
        self.right = b
        // The VM has already tested the first iteration and charged its
        // branch. Local, indexed and counter reads each skip one opcode.
        cost = count * (end-update-skipped-1) + (count-1) * (update-test-1)
    }

    func run(in realm: JavaScriptRealm, environment: ScopeHandle, budget: Int) -> Double? {
        guard cost <= budget else { return nil }
        let locals = realm.scopes[environment].values
        return run(heap:realm.heap) { locals[slot:$0] }
    }

    func run(heap: HeapStorage, read: (Int) -> Value?) -> Double? {
        guard case .number(0) = read(counter),
              case .object(let base) = read(output),
              case .object(let a) = read(left), case .object(let b) = read(right) else { return nil }
        func row(_ id: Int, _ slot: Int) -> Int? {
            guard case .number(let n) = read(slot), let k = Int(exactly:n),
                  k >= 0, k < Int(UInt32.max), case .object(let r) = heap.existingArrayElement(id,at:k) else { return nil }
            return r
        }
        let destination: Int
        if let outputRow {
            guard let id = row(base,outputRow), id != base else { return nil }
            destination = id
        } else { destination = base }
        guard destination != a, destination != b,
              heap.canWritePackedPrefix(destination,count:0) else { return nil }
        // No writes until every access has proved to be an own numeric
        // element. Start with the first product to preserve negative zero.
        var results = [Double](repeating:0,count:count)
        if let leftRow {
            guard let source = row(a,leftRow), source != destination else { return nil }
            for (k,term) in terms.enumerated() {
                guard case .number(let x) = heap.existingArrayElement(source,at:term.left),
                      case .object(let r) = heap.existingArrayElement(b,at:term.right), r != destination,
                      let elements = heap.existingNumericPrefix(r,writing:false), elements.count >= count else { return nil }
                for i in 0..<count {
                    guard case .number(let y) = elements[i] else { return nil }
                    let product = x*y
                    results[i] = k == 0 ? product : results[i]+product
                }
            }
        } else {
            for i in 0..<count {
                guard case .object(let r) = heap.existingArrayElement(a,at:i), r != destination,
                      let elements = heap.existingNumericPrefix(r,writing:false) else { return nil }
                var result = 0.0
                for (k,term) in terms.enumerated() {
                    guard term.left < elements.count, case .number(let x) = elements[term.left],
                          case .number(let y) = heap.existingArrayElement(b,at:term.right) else { return nil }
                    let product = x*y
                    result = k == 0 ? product : result+product
                }
                results[i] = result
            }
        }
        heap.commitPackedPrefix(destination) { $0.append(numbers:results) }
        return results[count-1]
    }
}

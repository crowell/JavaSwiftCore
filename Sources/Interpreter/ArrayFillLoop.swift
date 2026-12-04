// Batch consecutive indexed stores in counted loops. A guarded suffix can run
// arbitrary guest code. Stop before it and resume the original bytecode.
struct ArrayFillLoop {
    enum Operand {
        case number(Double), local(String)
    }
    struct Boundary {
        let counter: String
        let limit: Operand
        let inclusive: Bool
    }
    let counter: String
    let upper: Operand
    let inclusive: Bool
    let array: String
    let index: String
    let callsPush: Bool
    let separateIndex: Bool
    let freshBindings: Bool
    let boundary: Boundary?
    let test: Int
    let body: Int

    static func recognize(_ code: [Instruction], test: Int, branch: Int, update: Int, end: Int) -> Self? {
        guard case .jump(let body) = code[branch] else { return nil }
        var p = test
        func name() -> String? {
            guard p < end, case .name(let s) = code[p], s.utf8.allSatisfy({ $0 < 128 }) else { return nil }
            p += 1
            return s
        }
        func read() -> Bool {
            guard p < end, case .read = code[p] else { return false }
            p += 1
            return true
        }
        func operand() -> Operand? {
            if p < end, case .push(.number(let d)) = code[p] { p += 1; return .number(d) }
            guard let s = name(), read() else { return nil }
            return .local(s)
        }
        guard let counter = name(), read(), let upper = operand(), p + 2 == branch,
              case .binary(let comparison) = code[p], ["<", "<="].contains(comparison),
              case .jumpIfFalse(let finish) = code[p+1], finish == end else { return nil }
        p = update
        let fresh: Bool
        if case .nextIteration = code[p] { fresh = true; p += 1 } else { fresh = false }
        guard name() == counter, p + 3 == body, case .update(1, _) = code[p],
              case .discard = code[p+1], case .jump(test) = code[p+2] else { return nil }
        p = body
        let block: Bool
        if case .enterBlock(let bindings, let functions) = code[p], bindings.isEmpty && functions.isEmpty {
            block = true; p += 1
        } else if case .jump(let next) = code[p], next == p + 1 {
            block = false; p += 1
        } else { block = false }
        guard let array = name(), read(), p < end else { return nil }
        let index: String, callsPush: Bool
        if case .push(.string(let key)) = code[p], key == Units("push".utf16) {
            guard p+2 < end, case .property = code[p+1], case .prepareCall = code[p+2] else { return nil }
            p += 3
            index = counter
            callsPush = true
        } else {
            guard let subscriptName = name(), p < end else { return nil }
            index = subscriptName
            callsPush = false
            if index != counter {
                guard case .update(1, prefix:false) = code[p] else { return nil }
                p += 1
            } else if !read() { return nil }
            guard p < end, case .property = code[p] else { return nil }
            p += 1
        }
        guard name() == counter, read(), p+2 < end, case .complete = code[p+1] else { return nil }
        if callsPush {
            guard case .call(1,construct:false) = code[p] else { return nil }
        } else if case .assign = code[p] {} else { return nil }
        p += 2
        var boundary: Boundary?
        if case .clearCompletion = code[p] {
            p += 1
            guard let checked = name(), checked == index || checked == counter, read(), let limit = operand(),
                  p + 1 < end, case .binary(let op) = code[p], ["===", "==", ">=", ">"].contains(op),
                  case .jumpIfFalse(let skip) = code[p+1], skip > p, skip < end else { return nil }
            boundary = Boundary(counter: checked, limit: limit, inclusive: op == ">")
            p = skip
        }
        if block {
            guard p < end, case .leave = code[p] else { return nil }; p += 1
        }
        guard p + 1 == end, case .jump(update) = code[p] else { return nil }
        return Self(counter: counter, upper: upper, inclusive: comparison == "<=", array: array,
                    index:index, callsPush:callsPush, separateIndex:index != counter, freshBindings: fresh,
                    boundary: boundary, test: test, body: body)
    }
}

// Small integer indices are shared by arrays regardless of their contents.
private let smallIndexKeys = (0..<16_384).map { PropertyKey.string(Units(String($0).utf16)) }
func indexedKey(_ i: Int) -> PropertyKey {
    smallIndexKeys.indices.contains(i) ? smallIndexKeys[i] : .string(Units(String(i).utf16))
}

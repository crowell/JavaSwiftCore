// A straight-line register expression with up to four products. Keep the
// source addition order and both IEEE operations at every term.
struct ProductSum {
    let sources: SIMD8<UInt16>
    let terms: Int

    static func fold(_ code: inout [PrimitiveLoop.Operation?], entries: Set<Int>, registers: Int, live: [Int]) {
        // The builder allocates a fresh result register for each expression.
        // Only discard intermediate registers whose sole reader is in the sum.
        guard registers <= Int(UInt16.max) else { return }
        var uses = [Int](repeating:0,count:registers)
        for r in live { uses[r] += 1 }
        for op in code {
            switch op {
            case nil, .charge, .branch, .clear, .completeString: break
            case .binary(_,_,let a,let b): uses[a] += 1; uses[b] += 1
            case .move(_,let r), .negate(_,let r), .not(_,let r), .increment(let r,_), .completeNumber(let r),
                 .completeBool(let r), .whenFalse(let r,_), .element(_,_,let r), .codeUnit(_,_,let r),
                 .mask(_,let r,_), .left(_,let r,_), .right(_,let r,_), .unsignedRight(_,let r,_):
                uses[r] += 1
            case .storeElement(_,let i,let v): uses[i] += 1; uses[v] += 1
            default: return
            }
        }
        var i = 0
        while i < code.count {
            guard case .binary(let initial,.multiply,let a,let b) = code[i] else { i += 1; continue }
            var indices = SIMD8<UInt16>(repeating:0)
            indices[0] = UInt16(a)
            indices[1] = UInt16(b)
            var count = 1, total = initial, next = i+1
            while count < 4, next+1 < code.count, !entries.contains(next), !entries.contains(next+1),
                  uses[total] == 1, case .binary(let product,.multiply,let x,let y) = code[next], uses[product] == 1,
                  case .binary(let sum,.add,let left,let right) = code[next+1], left == total, right == product {
                indices[2*count] = UInt16(x)
                indices[2*count+1] = UInt16(y)
                count += 1
                total = sum
                next += 2
            }
            if count > 1 {
                code[i] = .productSum(total,ProductSum(sources:indices,terms:count))
                for pc in i+1..<next { code[pc] = nil }
            }
            i = next
        }
    }
}

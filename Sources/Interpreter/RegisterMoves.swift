// Coalesce single-use temporaries inside one basic block before packing runs
// of register copies. A branch can still enter at every original target.
struct RegisterMoves {
    let indices: SIMD8<UInt16>
    let count: Int

    static func fold(_ code: inout [PrimitiveLoop.Operation?], entries: Set<Int>, registers: Int, live: [Int], literals: [Int:Double]) {
        guard registers <= Int(UInt16.max) else { return }
        var uses = [Int](repeating:0,count:registers)
        for r in live { uses[r] += 1 }
        for op in code {
            switch op {
            case nil, .charge, .branch, .clear, .completeString: break
            case .binary(_,_,let a,let b): uses[a] += 1; uses[b] += 1
            case .productSum(_,let sum):
                for i in 0..<sum.terms*2 { uses[Int(sum.sources[i])] += 1 }
            case .move(_,let r), .negate(_,let r), .not(_,let r), .increment(let r,_), .completeNumber(let r),
                 .completeBool(let r), .whenFalse(let r,_), .element(_,_,let r), .codeUnit(_,_,let r),
                 .mask(_,let r,_), .left(_,let r,_), .right(_,let r,_), .unsignedRight(_,let r,_):
                uses[r] += 1
            case .storeElement(_,let i,let v): uses[i] += 1; uses[v] += 1
            default: return
            }
        }
        var previous: Int?
        for pc in code.indices {
            if entries.contains(pc) { previous = nil }
            guard let op = code[pc] else { continue }
            if case .move(let dest,let r) = op, uses[r] == 1, let prior = previous,
               let replacement = redirect(code[prior],from:r,to:dest) {
                code[prior] = replacement
                code[pc] = nil
                continue
            }
            if case .mask(let dest,let r,let mask) = op, uses[r] == 1, let prior = previous,
               case .right(let result,let source,let shift) = code[prior], result == r {
                code[prior] = .rightMask(dest,source,shift,mask)
                code[pc] = nil
                continue
            }
            previous = pc
        }

        BitFields.fold(&code,entries:entries)
        ConsecutiveStores.fold(&code,entries:entries,uses:uses,literals:literals)
        var positions: [Int] = []
        func flush() {
            if positions.count >= 2 {
                var pairs = SIMD8<UInt16>(repeating:0)
                for (n,pc) in positions.enumerated() {
                    guard case .move(let to,let from) = code[pc] else { preconditionFailure() }
                    pairs[n*2] = UInt16(to)
                    pairs[n*2+1] = UInt16(from)
                    code[pc] = nil
                }
                code[positions[0]] = .moves(RegisterMoves(indices:pairs,count:positions.count))
            }
            positions.removeAll(keepingCapacity:true)
        }
        for pc in code.indices {
            if entries.contains(pc) { flush() }
            guard let op = code[pc] else { continue }
            if case .move = op {
                positions.append(pc)
                if positions.count == 4 { flush() }
            } else { flush() }
        }
        flush()
    }

    private static func redirect(_ op: PrimitiveLoop.Operation?, from r: Int, to d: Int) -> PrimitiveLoop.Operation? {
        switch op {
        case .move(r,let x): .move(d,x)
        case .productSum(r,let sum): .productSum(d,sum)
        case .binary(r,let op,let a,let b): .binary(d,op,a,b)
        case .element(r,let t,let i): .element(d,t,i)
        case .mask(r,let a,let m): .mask(d,a,m)
        case .rightMask(r,let a,let s,let m): .rightMask(d,a,s,m)
        case .left(r,let a,let s): .left(d,a,s)
        case .right(r,let a,let s): .right(d,a,s)
        case .unsignedRight(r,let a,let s): .unsignedRight(d,a,s)
        case .negate(r,let a): .negate(d,a)
        case .not(r,let a): .not(d,a)
        default: nil
        }
    }
}

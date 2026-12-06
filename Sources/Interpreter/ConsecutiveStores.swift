// Four stores to consecutive elements of the same array. The index additions
// are removable only for known integer offsets and single-use temporaries.
enum ConsecutiveStores {
    static func fold(_ code: inout [PrimitiveLoop.Operation?], entries: Set<Int>, uses: [Int], literals: [Int:Double]) {
        var sequence: [Int] = []
        for pc in code.indices {
            if entries.contains(pc) { sequence.removeAll(keepingCapacity:true) }
            guard let op = code[pc] else { continue }
            switch op {
            case .storeElement, .binary(_, .add, _, _): sequence.append(pc)
            default: sequence.removeAll(keepingCapacity:true); continue
            }
            if sequence.count > 7 { sequence.removeFirst() }
            guard sequence.count == 7, case .storeElement(let t,let base,let v) = code[sequence[0]] else { continue }
            var sources = SIMD4<UInt16>(repeating:UInt16(v)), valid = true
            for lane in 1...3 {
                guard case .binary(let temp,.add,let a,let b) = code[sequence[2*lane-1]], uses[temp] == 1,
                      a == base && literals[b] == Double(lane) || b == base && literals[a] == Double(lane),
                      case .storeElement(t,temp,let source) = code[sequence[2*lane]] else { valid = false; break }
                sources[lane] = UInt16(source)
            }
            if valid {
                code[sequence[0]] = .storeFour(t,base,sources)
                for n in sequence.dropFirst() { code[n] = nil }
                sequence.removeAll(keepingCapacity:true)
            }
        }
    }
}

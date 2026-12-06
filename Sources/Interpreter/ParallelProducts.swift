// Four independent sums with the same scalar factors can share factor loads.
// Each lane evaluates the original multiply and add sequence in source order.
final class ParallelProducts {
    let destinations, factors: SIMD4<UInt16>
    let first, second, third, fourth: SIMD4<UInt16>
    let terms: Int

    private init?(group: [(Int,ProductSum)]) {
        let reference = group[0].1
        var written = Set<Int>()
        var outputs = SIMD4<UInt16>(repeating:0), weights = SIMD4<UInt16>(repeating:0)
        var columns = [SIMD4<UInt16>](repeating:.zero,count:4)
        for (lane,item) in group.enumerated() {
            let (r,sum) = item
            guard sum.terms == reference.terms, !written.contains(r) else { return nil }
            for term in 0..<sum.terms {
                let a = sum.sources[2*term], b = sum.sources[2*term+1]
                guard b == reference.sources[2*term+1], !written.contains(Int(a)), !written.contains(Int(b)) else { return nil }
                columns[term][lane] = a
                weights[term] = b
            }
            written.insert(r)
            outputs[lane] = UInt16(r)
        }
        destinations = outputs; factors = weights
        first = columns[0]; second = columns[1]; third = columns[2]; fourth = columns[3]
        terms = reference.terms
    }

    static func fold(_ code: inout [PrimitiveLoop.Operation?], entries: Set<Int>) {
        var pending: [(pc:Int,result:(Int,ProductSum))] = []
        for pc in code.indices {
            if entries.contains(pc) { pending.removeAll(keepingCapacity:true) }
            guard let op = code[pc] else { continue }
            guard case .productSum(let r,let sum) = op else { pending.removeAll(keepingCapacity:true); continue }
            pending.append((pc,(r,sum)))
            if pending.count == 4 {
                if let group = ParallelProducts(group:pending.map(\.result)) {
                    for item in pending.dropFirst() { code[item.pc] = nil }
                    code[pending[0].pc] = .parallelProducts(group)
                    pending.removeAll(keepingCapacity:true)
                } else { pending.removeFirst() }
            }
        }
    }
}

// Extract independent fields from one ToInt32 conversion while preserving
// the sign extension and mask of each original JavaScript bitwise expression.
struct BitFields {
    let source: Int
    let mask: UInt32
    let outputs: SIMD4<UInt16>
    let shifts: SIMD4<UInt8>

    static func fold(_ code: inout [PrimitiveLoop.Operation?], entries: Set<Int>) {
        var start = 0, source = 0, mask: UInt32 = 0
        var positions: [Int] = [], outputs = SIMD4<UInt16>(repeating:0), shifts = SIMD4<UInt8>(repeating:0)
        for pc in code.indices {
            if entries.contains(pc) { positions.removeAll(keepingCapacity:true) }
            guard let op = code[pc] else { continue }
            let dest: Int, word: Int, shift: UInt32, bits: UInt32
            switch op {
            case .mask(let d,let w,let m): (dest,word,shift,bits) = (d,w,0,m)
            case .rightMask(let d,let w,let s,let m): (dest,word,shift,bits) = (d,w,s,m)
            default: positions.removeAll(keepingCapacity:true); continue
            }
            if word != source || bits != mask { positions.removeAll(keepingCapacity:true) }
            if positions.isEmpty { start = pc; source = word; mask = bits }
            outputs[positions.count] = UInt16(dest)
            shifts[positions.count] = UInt8(shift)
            positions.append(pc)
            if positions.count == 4 {
                code[start] = .bitFields(BitFields(source:source,mask:mask,outputs:outputs,shifts:shifts))
                for i in positions.dropFirst() { code[i] = nil }
                positions.removeAll(keepingCapacity:true)
            } else if dest == word { positions.removeAll(keepingCapacity:true) }
        }
    }
}

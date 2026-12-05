// The module validator has already checked the types of these straight-line
// instructions. Branch targets and the original instruction offsets are kept.
final class WasmScalarPair {
    enum Right { case local(Int), constant(UInt64) }
    enum Destination { case stack, local(Int), tee(Int), branch(Int) }
    let left, operation, length: Int
    let right: Right
    let destination: Destination

    init?(_ code: [WasmOp], at pc: Int) {
        guard pc+2 < code.count, code[pc].opcode == 0x20, code[pc+2].numericArity == 2 else { return nil }
        left = code[pc].a
        switch code[pc+1].opcode {
        case 0x20: right = .local(code[pc+1].a)
        case 0x41...0x44: right = .constant(code[pc+1].bits)
        default: return nil
        }
        operation = code[pc+2].opcode
        if pc+3 < code.count {
            switch code[pc+3].opcode {
            case 0x21: destination = .local(code[pc+3].a); length = 4
            case 0x22: destination = .tee(code[pc+3].a); length = 4
            case 0x0d: destination = .branch(code[pc+3].a); length = 4
            default: destination = .stack; length = 3
            }
        } else { destination = .stack; length = 3 }
    }
}

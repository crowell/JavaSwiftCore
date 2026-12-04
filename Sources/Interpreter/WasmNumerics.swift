struct WasmTrap: Error { let message: String; init(_ message: String) { self.message = message } }

private func wasmInteger<U: FixedWidthInteger & UnsignedInteger,S: FixedWidthInteger & SignedInteger>(
    _ code: Int, _ a: U, _ b: U, signed: S.Type
) throws -> UInt64 {
    let x = S(truncatingIfNeeded:a), y = S(truncatingIfNeeded:b)
    let shift = Int(truncatingIfNeeded:b) & (U.bitWidth-1)
    let value: U
    switch code {
    case 0: value = U(a.leadingZeroBitCount)
    case 1: value = U(a.trailingZeroBitCount)
    case 2: value = U(a.nonzeroBitCount)
    case 3: value = a &+ b
    case 4: value = a &- b
    case 5: value = a &* b
    case 6:
        guard b != 0 else { throw WasmTrap("Division by zero") }
        guard x != S.min || y != -1 else { throw WasmTrap("Integer overflow") }
        value = U(truncatingIfNeeded:x/y)
    case 7:
        guard b != 0 else { throw WasmTrap("Division by zero") }
        value = a/b
    case 8:
        guard b != 0 else { throw WasmTrap("Division by zero") }
        value = y == -1 ? 0 : U(truncatingIfNeeded:x%y)
    case 9:
        guard b != 0 else { throw WasmTrap("Division by zero") }
        value = a%b
    case 10: value = a & b
    case 11: value = a | b
    case 12: value = a ^ b
    case 13: value = a<<shift
    case 14: value = U(truncatingIfNeeded:x>>shift)
    case 15: value = a>>shift
    case 16: value = (a<<shift) | (a>>(U.bitWidth-shift))
    case 17: value = (a>>shift) | (a<<(U.bitWidth-shift))
    default: throw InterpreterFault.invalidProgram
    }
    return UInt64(truncatingIfNeeded:value)
}
private func wasmCompare<U: FixedWidthInteger & UnsignedInteger,S: FixedWidthInteger & SignedInteger>(
    _ code: Int, _ a: U, _ b: U, signed: S.Type
) -> Bool {
    let x = S(truncatingIfNeeded:a), y = S(truncatingIfNeeded:b)
    switch code {
    case 0: return a == b
    case 1: return a != b
    case 2: return x < y
    case 3: return a < b
    case 4: return x > y
    case 5: return a > b
    case 6: return x <= y
    case 7: return a <= b
    case 8: return x >= y
    default: return a >= b
    }
}
private func wasmFloatCompare<T: BinaryFloatingPoint>(_ code: Int, _ a: T, _ b: T) -> Bool {
    switch code { case 0: a == b; case 1: a != b; case 2: a < b; case 3: a > b; case 4: a <= b; default: a >= b }
}
private func wasmFloat<T: BinaryFloatingPoint>(_ code: Int, _ a: T, _ b: T) -> T {
    switch code {
    case 0: return abs(a)
    case 1: return -a
    case 2: return a.rounded(.up)
    case 3: return a.rounded(.down)
    case 4: return a.rounded(.towardZero)
    case 5: return a.rounded(.toNearestOrEven)
    case 6: return a.squareRoot()
    case 7: return a+b
    case 8: return a-b
    case 9: return a*b
    case 10: return a/b
    case 11,12:
        if a.isNaN || b.isNaN { return .nan }
        if a == 0 && b == 0 {
            if code == 11 { return a.sign == .minus ? a : b }
            return a.sign == .plus ? a : b
        }
        return code == 11 ? min(a,b) : max(a,b)
    default: return b.sign == .minus ? -abs(a) : abs(a)
    }
}
func wasmTruncate(_ x: Double, width: Int, signed: Bool, saturate: Bool) throws -> UInt64 {
    if x.isNaN {
        if saturate { return 0 }
        throw WasmTrap("Out of bounds Trunc operation")
    }
    let truncated = x.rounded(.towardZero)
    let maxBits = width == 32 ? UInt64(UInt32.max) : UInt64.max
    if signed {
        let low = width == 32 ? UInt64(0x8000_0000) : UInt64(1)<<63
        if let n = Int64(exactly:truncated), width == 64 || Int32(exactly:n) != nil { return UInt64(bitPattern:n) & maxBits }
        if saturate { return truncated < 0 ? low : low-1 }
    } else {
        if let n = UInt64(exactly:truncated), n <= maxBits { return n }
        if saturate { return truncated < 0 ? 0 : maxBits }
    }
    throw WasmTrap("Out of bounds Trunc operation")
}
func wasmNumeric(_ op: Int, _ a: UInt64, _ b: UInt64) throws -> UInt64 {
    let i = UInt32(truncatingIfNeeded:a), j = UInt32(truncatingIfNeeded:b)
    switch op {
    case 0x45: return i == 0 ? 1 : 0
    case 0x46...0x4f: return wasmCompare(op-0x46,i,j,signed:Int32.self) ? 1 : 0
    case 0x50: return a == 0 ? 1 : 0
    case 0x51...0x5a: return wasmCompare(op-0x51,a,b,signed:Int64.self) ? 1 : 0
    case 0x5b...0x60: return wasmFloatCompare(op-0x5b,Float(bitPattern:i),Float(bitPattern:j)) ? 1 : 0
    case 0x61...0x66: return wasmFloatCompare(op-0x61,Double(bitPattern:a),Double(bitPattern:b)) ? 1 : 0
    case 0x67...0x78: return try wasmInteger(op-0x67,i,j,signed:Int32.self)
    case 0x79...0x8a: return try wasmInteger(op-0x79,a,b,signed:Int64.self)
    case 0x8b...0x98: return UInt64(wasmFloat(op-0x8b,Float(bitPattern:i),Float(bitPattern:j)).bitPattern)
    case 0x99...0xa6: return wasmFloat(op-0x99,Double(bitPattern:a),Double(bitPattern:b)).bitPattern
    case 0xa7,0xbc,0xbe: return UInt64(i)
    case 0xbd,0xbf: return a
    case 0xa8...0xab,0xae...0xb1,0xfc00...0xfc07:
        let sat = op >= 0xfc00
        let n = sat ? op-0xfc00 : op >= 0xae ? 4+op-0xae : op-0xa8
        let input = n & 2 == 0 ? Double(Float(bitPattern:i)) : Double(bitPattern:a)
        return try wasmTruncate(input,width:n < 4 ? 32 : 64,signed:n & 1 == 0,saturate:sat)
    case 0xac: return UInt64(bitPattern:Int64(Int32(bitPattern:i)))
    case 0xad: return UInt64(i)
    case 0xb2: return UInt64(Float(Int32(bitPattern:i)).bitPattern)
    case 0xb3: return UInt64(Float(i).bitPattern)
    case 0xb4: return UInt64(Float(Int64(bitPattern:a)).bitPattern)
    case 0xb5: return UInt64(Float(a).bitPattern)
    case 0xb6: return UInt64(Float(Double(bitPattern:a)).bitPattern)
    case 0xb7: return Double(Int32(bitPattern:i)).bitPattern
    case 0xb8: return Double(i).bitPattern
    case 0xb9: return Double(Int64(bitPattern:a)).bitPattern
    case 0xba: return Double(a).bitPattern
    case 0xbb: return Double(Float(bitPattern:i)).bitPattern
    case 0xc0: return UInt64(UInt32(bitPattern:Int32(Int8(truncatingIfNeeded:i))))
    case 0xc1: return UInt64(UInt32(bitPattern:Int32(Int16(truncatingIfNeeded:i))))
    case 0xc2: return UInt64(bitPattern:Int64(Int8(truncatingIfNeeded:a)))
    case 0xc3: return UInt64(bitPattern:Int64(Int16(truncatingIfNeeded:a)))
    case 0xc4: return UInt64(bitPattern:Int64(Int32(truncatingIfNeeded:a)))
    default: throw InterpreterFault.invalidProgram
    }
}

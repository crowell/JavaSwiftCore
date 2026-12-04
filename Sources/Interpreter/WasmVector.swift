struct WasmVector {
    var low: UInt64 = 0, high: UInt64 = 0
    static func mask(_ width: Int) -> UInt64 { UInt64.max >> (64-width*8) }
    func lane(_ i: Int, width: Int) -> UInt64 {
        let offset = i*width, bits = offset < 8 ? low : high
        return (bits >> ((offset & 7)*8)) & Self.mask(width)
    }
    mutating func put(_ bits: UInt64, lane: Int, width: Int) {
        let offset = lane*width, shift = (offset & 7)*8, mask = Self.mask(width)
        let value = (bits & mask)<<shift
        if offset < 8 { low = (low & ~(mask<<shift)) | value }
        else { high = (high & ~(mask<<shift)) | value }
    }
    static func sign(_ v: UInt64, width: Int) -> Int64 {
        let shift = 64-width*8
        return Int64(bitPattern:v<<shift)>>shift
    }
    static func make(width: Int, _ f: (Int) throws -> UInt64) rethrows -> WasmVector {
        var v = WasmVector()
        for i in 0..<16/width { v.put(try f(i),lane:i,width:width) }
        return v
    }
}

extension WasmVectorOpcode {
    var signature: WasmSignature {
        let p: [WasmType], r: [WasmType]
        switch action {
        case .const: p = []; r = [.v128]
        case .load,.loadPad32,.loadPad64,.loadExtend8S,.loadExtend8U,.loadExtend16S,.loadExtend16U,.loadExtend32S,.loadExtend32U,
             .loadSplat8,.loadSplat16,.loadSplat32,.loadSplat64: p = [.i32]; r = [.v128]
        case .loadLane8,.loadLane16,.loadLane32,.loadLane64: p = [.i32,.v128]; r = [.v128]
        case .store,.storeLane8,.storeLane16,.storeLane32,.storeLane64: p = [.i32,.v128]; r = []
        case .splat: p = [scalar]; r = [.v128]
        case .extractLane: p = [.v128]; r = [scalar]
        case .replaceLane: p = [.v128,scalar]; r = [.v128]
        case .anyTrue,.allTrue,.bitmask: p = [.v128]; r = [.i32]
        case .shl,.shr: p = [.v128,.i32]; r = [.v128]
        case .bitwiseSelect,.relaxedMAdd,.relaxedNMAdd,.relaxedLaneSelect,.relaxedDotI8x16I7x16Add: p = [.v128,.v128,.v128]; r = [.v128]
        case .not,.abs,.neg,.popcnt,.ceil,.floor,.trunc,.nearest,.sqrt,.extendLow,.extendHigh,.extaddPairwise,
             .convertLow,.convert,.truncSat,.relaxedTruncSat,.demote,.promote: p = [.v128]; r = [.v128]
        default: p = [.v128,.v128]; r = [.v128]
        }
        return WasmSignature(parameters:p,results:r)
    }
    var memoryWidth: Int? {
        switch action {
        case .load,.store: 16
        case .loadExtend8S,.loadExtend8U,.loadExtend16S,.loadExtend16U,.loadExtend32S,.loadExtend32U,
             .loadSplat64,.loadPad64,.loadLane64,.storeLane64: 8
        case .loadSplat32,.loadPad32,.loadLane32,.storeLane32: 4
        case .loadSplat16,.loadLane16,.storeLane16: 2
        case .loadSplat8,.loadLane8,.storeLane8: 1
        default: nil
        }
    }
}

private func wasmVectorFloat<T: BinaryFloatingPoint>(_ op: WasmLaneOperation, _ x: T, _ y: T, _ z: T) throws -> T {
    switch op {
    case .add: x+y
    case .sub: x-y
    case .mul: x*y
    case .div: x/y
    case .abs: abs(x)
    case .neg: -x
    case .sqrt: x.squareRoot()
    case .ceil: x.rounded(.up)
    case .floor: x.rounded(.down)
    case .trunc: x.rounded(.towardZero)
    case .nearest: x.rounded(.toNearestOrEven)
    case .min,.relaxedMin: x.isNaN || y.isNaN ? .nan : x == y ? (x.sign == .minus ? x : y) : min(x,y)
    case .max,.relaxedMax: x.isNaN || y.isNaN ? .nan : x == y ? (x.sign == .plus ? x : y) : max(x,y)
    case .pmin: y < x ? y : x
    case .pmax: x < y ? y : x
    case .relaxedMAdd: z.addingProduct(x,y)
    case .relaxedNMAdd: z.addingProduct(-x,y)
    default: throw InterpreterFault.invalidProgram
    }
}
func wasmVectorResult(_ op: WasmOp, descriptor d: WasmVectorOpcode, args: [WasmValue]) throws -> WasmValue {
    let zero = WasmVector()
    let a = args.first?.vector ?? zero, b = args.dropFirst().first?.vector ?? zero, c = args.dropFirst(2).first?.vector ?? zero
    let width = d.width, count = 16/width, mask = WasmVector.mask(width), action = d.action
    func build(_ w: Int, _ body: (Int) throws -> UInt64) rethrows -> WasmValue { .vector(try WasmVector.make(width:w,body)) }
    func extend(_ vec: WasmVector, _ i: Int, _ w: Int) -> UInt64 {
        let n = vec.lane(i,width:w)
        return d.signed ? UInt64(bitPattern:WasmVector.sign(n,width:w)) : n
    }
    func clamp(_ n: Int64, _ w: Int, signed: Bool) -> UInt64 {
        let upper = (Int64(1)<<(w*8-(signed ? 1 : 0)))-1, lower: Int64 = signed ? -upper-1 : 0
        return UInt64(bitPattern:min(upper,max(lower,n)))
    }
    switch action {
    case .const: return .vector(WasmVector(low:op.bits,high:op.high))
    case .splat: return build(width) { _ in args[0].raw }
    case .extractLane:
        var n = extend(a,op.a,width)
        if d.scalar == .i32 { n &= 0xffff_ffff }
        return .bits(n)
    case .replaceLane:
        var v = a; v.put(args[1].raw,lane:op.a,width:width); return .vector(v)
    case .shuffle: return build(1) { i in let j = op.labels[i]; return (j<16 ? a : b).lane(j & 15,width:1) }
    case .swizzle,.relaxedSwizzle: return build(1) { i in let j = b.lane(i,width:1); return j < 16 ? a.lane(Int(j),width:1) : 0 }
    case .anyTrue: return .bits(a.low | a.high == 0 ? 0 : 1)
    case .allTrue: return .bits((0..<count).allSatisfy { a.lane($0,width:width) != 0 } ? 1 : 0)
    case .bitmask:
        var m: UInt64 = 0
        for i in 0..<count { m |= (a.lane(i,width:width)>>(width*8-1))<<i }
        return .bits(m)
    case .extaddPairwise: return build(width*2) { i in extend(a,2*i,width) &+ extend(a,2*i+1,width) }
    case .extendLow,.extendHigh,.extmulLow,.extmulHigh:
        let upper = action == .extendHigh || action == .extmulHigh
        return build(width) { i in
            let lane = i+(upper ? count : 0), x = extend(a,lane,width/2)
            return action == .extmulLow || action == .extmulHigh ? x &* extend(b,lane,width/2) : x
        }
    case .narrow:
        return build(width/2) { i in
            let v = (i < count ? a : b).lane(i % count,width:width)
            return clamp(WasmVector.sign(v,width:width),width/2,signed:d.signed)
        }
    case .dotProduct,.relaxedDotI8x16I7x16,.relaxedDotI8x16I7x16Add:
        let w = action == .dotProduct ? 2 : 1, group = width/w
        return build(width) { i in
            var sum = action == .relaxedDotI8x16I7x16Add ? c.lane(i,width:width) : 0
            for j in 0..<group {
                let k = group*i+j
                sum = sum &+ UInt64(bitPattern:WasmVector.sign(a.lane(k,width:w),width:w) * WasmVector.sign(b.lane(k,width:w),width:w))
            }
            return sum
        }
    case .promote: return build(8) { i in Double(Float(bitPattern:UInt32(a.lane(i,width:4)))).bitPattern }
    case .demote: return build(4) { i in i < 2 ? UInt64(Float(Double(bitPattern:a.lane(i,width:8))).bitPattern) : 0 }
    case .convert,.convertLow:
        let w = action == .convertLow ? 8 : 4
        return build(w) { i in
            let n = UInt32(a.lane(i,width:4)), x = d.signed ? Double(Int32(bitPattern:n)) : Double(n)
            return w == 8 ? x.bitPattern : UInt64(Float(x).bitPattern)
        }
    case .truncSat,.relaxedTruncSat:
        return try build(4) { i in
            guard i < count else { return 0 }
            let n = a.lane(i,width:width)
            let x = width == 4 ? Double(Float(bitPattern:UInt32(n))) : Double(bitPattern:n)
            return try wasmTruncate(x,width:32,signed:d.signed,saturate:true)
        }
    default: break
    }
    return try build(width) { i in
        let x = a.lane(i,width:width), y = b.lane(i,width:width), z = c.lane(i,width:width)
        let sx = WasmVector.sign(x,width:width), sy = WasmVector.sign(y,width:width)
        let float = d.scalar == .f32 || d.scalar == .f64
        let fx = d.scalar == .f32 ? Double(Float(bitPattern:UInt32(truncatingIfNeeded:x))) : Double(bitPattern:x)
        let fy = d.scalar == .f32 ? Double(Float(bitPattern:UInt32(truncatingIfNeeded:y))) : Double(bitPattern:y)
        switch action {
        case .equal: return (float ? fx == fy : x == y) ? mask : 0
        case .notEqual: return (float ? fx != fy : x != y) ? mask : 0
        case .lessThan: return (float ? fx < fy : d.signed ? sx < sy : x < y) ? mask : 0
        case .greaterThan: return (float ? fx > fy : d.signed ? sx > sy : x > y) ? mask : 0
        case .lessThanOrEqual: return (float ? fx <= fy : d.signed ? sx <= sy : x <= y) ? mask : 0
        case .greaterThanOrEqual: return (float ? fx >= fy : d.signed ? sx >= sy : x >= y) ? mask : 0
        default: break
        }
        if float {
            if width == 4 { return try UInt64(wasmVectorFloat(action,Float(bitPattern:UInt32(x)),Float(bitPattern:UInt32(y)),Float(bitPattern:UInt32(z))).bitPattern) }
            return try wasmVectorFloat(action,Double(bitPattern:x),Double(bitPattern:y),Double(bitPattern:z)).bitPattern
        }
        switch action {
        case .not: return ~x
        case .and: return x & y
        case .andnot: return x & ~y
        case .or: return x | y
        case .xor: return x ^ y
        case .bitwiseSelect,.relaxedLaneSelect: return (x & z) | (y & ~z)
        case .abs: return sx < 0 ? 0 &- x : x
        case .neg: return 0 &- x
        case .popcnt: return UInt64(x.nonzeroBitCount)
        case .add: return x &+ y
        case .sub: return x &- y
        case .mul: return x &* y
        case .addSat: return clamp(d.signed ? sx+sy : Int64(x)+Int64(y),width,signed:d.signed)
        case .subSat: return clamp(d.signed ? sx-sy : Int64(x)-Int64(y),width,signed:d.signed)
        case .avgRound: return (x+y+1)>>1
        case .min: return d.signed ? UInt64(bitPattern:min(sx,sy)) : min(x,y)
        case .max: return d.signed ? UInt64(bitPattern:max(sx,sy)) : max(x,y)
        case .shl,.shr:
            let n = args[1].index & (width*8-1)
            if action == .shl { return x<<n }
            return d.signed ? UInt64(bitPattern:sx>>n) : x>>n
        case .mulSat,.relaxedQ15Mulr: return clamp((sx*sy+16384)>>15,width,signed:true)
        default: throw InterpreterFault.invalidProgram
        }
    }
}

func wasmVectorMemory(_ op: WasmOp, descriptor d: WasmVectorOpcode, args: [WasmValue], store: ByteStore) throws -> WasmValue? {
    guard let bytes = d.memoryWidth else { throw InterpreterFault.invalidProgram }
    let start = args[0].index + op.b
    _ = try wasmRange(start,bytes,limit:store.count,message:"Out of bounds memory access")
    var v = args.dropFirst().first?.vector ?? WasmVector()
    switch d.action {
    case .load: return .vector(WasmVector(low:store.read(at:start,width:8,little:true),high:store.read(at:start+8,width:8,little:true)))
    case .store:
        try store.write(v.low,at:start,width:8,little:true); try store.write(v.high,at:start+8,width:8,little:true); return nil
    case .loadLane8,.loadLane16,.loadLane32,.loadLane64:
        v.put(store.read(at:start,width:bytes,little:true),lane:op.labels[0],width:bytes); return .vector(v)
    case .storeLane8,.storeLane16,.storeLane32,.storeLane64:
        try store.write(v.lane(op.labels[0],width:bytes),at:start,width:bytes,little:true); return nil
    case .loadPad32,.loadPad64: return .vector(WasmVector(low:store.read(at:start,width:bytes,little:true)))
    case .loadSplat8,.loadSplat16,.loadSplat32,.loadSplat64:
        let value = store.read(at:start,width:bytes,little:true)
        return .vector(WasmVector.make(width:bytes) { _ in value })
    default:
        let sub = op.opcode-0xfd0000
        guard (1...6).contains(sub) else { throw InterpreterFault.invalidProgram }
        let sourceWidth = 1<<((sub-1)/2)
        return .vector(WasmVector.make(width:sourceWidth*2) { i in
            let bits = store.read(at:start+i*sourceWidth,width:sourceWidth,little:true)
            return d.signed ? UInt64(bitPattern:WasmVector.sign(bits,width:sourceWidth)) : bits
        })
    }
}

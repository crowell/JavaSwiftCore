// Signed magnitude with little-endian 32-bit limbs. Products and carries fit in UInt64.
struct BigInteger: Hashable, Comparable {
    private(set) var words: [UInt32]
    private(set) var negative: Bool
    static let zero = BigInteger([])
    static let one = BigInteger([1])
    // JavaScriptCore limits magnitudes to 1,048,576 bits.
    static let wordLimit = 1_048_576 / UInt32.bitWidth
    static var tooLarge: Problem { .js("RangeError","Out of memory: BigInt generated from this operation is too big") }

    init(_ magnitude: [UInt32], negative: Bool = false) {
        words = magnitude
        while words.last == 0 { words.removeLast() }
        self.negative = !words.isEmpty && negative
    }

    var isZero: Bool { words.isEmpty }
    var bitCount: Int { words.last.map { (words.count - 1) * 32 + (32 - $0.leadingZeroBitCount) } ?? 0 }
    var negated: Self { Self(words, negative: !negative) }
    var magnitude: Self { Self(words) }

    static func < (a: Self, b: Self) -> Bool {
        if a.negative != b.negative { return a.negative }
        let less: Bool
        if a.words.count != b.words.count { less = a.words.count < b.words.count }
        else {
            if a.words == b.words { return false }
            less = a.words.reversed().lexicographicallyPrecedes(b.words.reversed())
        }
        return a.negative ? !less : less
    }

    private func limb(_ i: Int) -> UInt32 { i < words.count ? words[i] : 0 }

    static func parse(_ text: Units) throws -> Self? {
        guard let start = text.firstIndex(where: { !isJSSpace($0) }),
              let end = text.lastIndex(where: { !isJSSpace($0) }) else { return .zero }
        var i = start
        let signed = text[i] == 43 || text[i] == 45
        let negative = text[i] == 45
        if signed { i += 1 }
        var radix: UInt64 = 10
        if !signed, i < end, text[i] == 48 {
            switch text[i+1] {
            case 120, 88: radix = 16
            case 111, 79: radix = 8
            case 98, 66: radix = 2
            default: break
            }
            if radix != 10 { i += 2 }
        }
        // JSC checks for an empty prefixed literal before trimming trailing
        // whitespace. The decimal grammar also accepts a sign on its own.
        guard i <= end else { return radix == 10 || i < text.count ? .zero : nil }
        func digit(_ c: UInt16) -> UInt32? {
            switch c {
            case 48...57: return UInt32(c-48)
            case 65...70: return UInt32(c-55)
            case 97...102: return UInt32(c-87)
            default: return nil
            }
        }
        while i <= end && text[i] == 48 { i += 1 }
        if i > end { return .zero }
        guard let first = digit(text[i]), first < radix else { return nil }
        if radix != 10 {
            let width = radix.trailingZeroBitCount
            let bits = (end-i)*width + UInt32.bitWidth-first.leadingZeroBitCount
            guard bits <= wordLimit*32 else { throw Self.tooLarge }
            var words: [UInt32] = []
            words.reserveCapacity((bits+31)/32)
            var carry: UInt64 = 0, filled = 0
            for index in stride(from:end,through:i,by:-1) {
                guard let d = digit(text[index]), d < radix else { return nil }
                carry |= UInt64(d) << filled
                filled += width
                if filled >= 32 {
                    words.append(UInt32(truncatingIfNeeded:carry))
                    carry >>= 32
                    filled -= 32
                }
            }
            if carry != 0 { words.append(UInt32(carry)) }
            return Self(words,negative:negative)
        }
        // Accumulate up to nine decimal digits per limb pass. The multiplier
        // fits in 32 bits, including when the previous limb and carry are full.
        var words: [UInt32] = []
        while i <= end {
            var factor: UInt64 = 1, carry: UInt64 = 0
            let stop = min(i+9,end+1)
            while i < stop {
                guard let d = digit(text[i]), d < 10 else { return nil }
                factor *= 10; carry = carry*10 + UInt64(d); i += 1
            }
            for j in words.indices {
                let value = UInt64(words[j])*factor + carry
                words[j] = UInt32(truncatingIfNeeded:value)
                carry = value >> 32
            }
            if carry != 0 { words.append(UInt32(carry)) }
            guard words.count <= wordLimit else { throw Self.tooLarge }
        }
        return Self(words,negative:negative)
    }

    func string(radix: UInt32 = 10) -> String {
        if isZero { return "0" }
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz".utf8)
        var digits: [UInt8] = []
        if radix.nonzeroBitCount == 1 {
            let width = radix.trailingZeroBitCount
            for offset in stride(from:0,to:bitCount,by:width) {
                let index = offset/32, shift = offset%32
                let pair = UInt64(words[index]) | UInt64(limb(index+1)) << 32
                digits.append(alphabet[Int((pair >> shift) & UInt64(radix-1))])
            }
        } else {
            var divisor = UInt64(radix), chunkSize = 1
            while divisor <= UInt64(UInt32.max)/UInt64(radix) {
                divisor *= UInt64(radix); chunkSize += 1
            }
            var dividend = words
            while !dividend.isEmpty {
                var carry: UInt64 = 0
                for i in dividend.indices.reversed() {
                    let value = (carry << 32) | UInt64(dividend[i])
                    dividend[i] = UInt32(value/divisor)
                    carry = value%divisor
                }
                while dividend.last == 0 { dividend.removeLast() }
                let start = digits.count
                repeat {
                    digits.append(alphabet[Int(carry % UInt64(radix))])
                    carry /= UInt64(radix)
                } while carry != 0
                if !dividend.isEmpty {
                    digits.append(contentsOf:repeatElement(48,count:chunkSize-(digits.count-start)))
                }
            }
        }
        if negative { digits.append(45) }
        return String(decoding:digits.reversed(),as:UTF8.self)
    }

    func adding(_ b: Self) throws -> Self {
        if negative != b.negative {
            if magnitude == b.magnitude { return .zero }
            let useLeft = magnitude > b.magnitude
            let a = useLeft ? self : b, small = useLeft ? b : self
            var result = a.words
            var borrow: UInt64 = 0
            for i in result.indices {
                let sub = UInt64(small.limb(i)) + borrow
                let current = UInt64(result[i])
                result[i] = UInt32(truncatingIfNeeded: current &- sub)
                borrow = current < sub ? 1 : 0
            }
            return Self(result, negative: a.negative)
        }
        var out: [UInt32] = [], carry: UInt64 = 0
        for i in 0..<max(words.count,b.words.count) {
            let v = UInt64(limb(i)) + UInt64(b.limb(i)) + carry
            out.append(UInt32(truncatingIfNeeded: v)); carry = v >> 32
        }
        if carry != 0 { out.append(UInt32(carry)) }
        guard out.count <= Self.wordLimit else { throw Self.tooLarge }
        return Self(out, negative: negative)
    }

    func times(_ b: Self) throws -> Self {
        if isZero || b.isZero { return .zero }
        guard words.count + b.words.count <= Self.wordLimit + 1 else { throw Self.tooLarge }
        var out = [UInt32](repeating: 0, count: words.count + b.words.count)
        for i in words.indices {
            var carry: UInt64 = 0
            for j in b.words.indices {
                let v = UInt64(words[i]) * UInt64(b.words[j]) + UInt64(out[i+j]) + carry
                out[i+j] = UInt32(truncatingIfNeeded: v); carry = v >> 32
            }
            out[i+b.words.count] = UInt32(carry)
        }
        let value = Self(out, negative: negative != b.negative)
        guard value.words.count <= Self.wordLimit else { throw Self.tooLarge }
        return value
    }

    func shifted(_ n: Int) throws -> Self {
        if n == 0 || isZero { return self }
        if n > 0 {
            let offset = n/32, bits = n%32
            guard offset <= Self.wordLimit && words.count + offset <= Self.wordLimit else { throw Self.tooLarge }
            var out = [UInt32](repeating: 0, count: offset)
            var carry: UInt64 = 0
            for w in words {
                let v = (UInt64(w) << bits) | carry
                out.append(UInt32(truncatingIfNeeded: v)); carry = v >> 32
            }
            if carry != 0 { out.append(UInt32(carry)) }
            guard out.count <= Self.wordLimit else { throw Self.tooLarge }
            return Self(out, negative: negative)
        }
        let offset = (-n)/32, bits = (-n)%32
        if offset >= words.count { return negative ? Self.one.negated : .zero }
        var out: [UInt32] = []
        for i in offset..<words.count {
            let v = (UInt64(limb(i+1)) << 32) | UInt64(words[i])
            out.append(UInt32(truncatingIfNeeded: v >> bits))
        }
        let rounded = Self(out, negative: negative)
        let discarded = words[..<offset].contains { $0 != 0 } || (words[offset] & ((UInt32(1) << bits) - 1)) != 0
        return negative && discarded ? try rounded.adding(Self.one.negated) : rounded
    }

    func divided(_ divisor: Self) throws -> (Self, Self) {
        guard let highWord = divisor.words.last else { throw Problem.js("RangeError","0 is an invalid divisor value.") }
        if magnitude < divisor.magnitude { return (.zero,self) }
        let negativeQuotient = negative != divisor.negative
        if divisor.words.count == 1 {
            var quotient = words
            let denominator = UInt64(highWord)
            var remainder: UInt64 = 0
            for i in quotient.indices.reversed() {
                let pair = remainder << 32 | UInt64(quotient[i])
                quotient[i] = UInt32(pair / denominator)
                remainder = pair % denominator
            }
            return (Self(quotient,negative:negativeQuotient), Self([UInt32(remainder)],negative:negative))
        }

        // Long division in base 2^32 (Knuth, Algorithm D). Normalizing
        // the leading divisor word bounds each quotient-digit estimate.
        let shift = highWord.leadingZeroBitCount
        func normalized(_ input: [UInt32]) -> [UInt32] {
            var result = input, carry: UInt64 = 0
            for i in result.indices {
                let pair = UInt64(result[i]) << shift | carry
                result[i] = UInt32(truncatingIfNeeded:pair)
                carry = pair >> 32
            }
            result.append(UInt32(carry))
            return result
        }
        var dividend = normalized(words)
        let denominator = normalized(divisor.words)
        let n = divisor.words.count
        let leading = UInt64(denominator[n-1]), next = UInt64(denominator[n-2])
        let base = UInt64(1) << 32
        var quotient = [UInt32](repeating:0,count:words.count-n+1)
        for offset in quotient.indices.reversed() {
            let pair = UInt64(dividend[offset+n]) << 32 | UInt64(dividend[offset+n-1])
            var digit = min(pair / leading,base-1)
            var residual = pair - digit * leading
            while residual < base && digit * next > (residual << 32 | UInt64(dividend[offset+n-2])) {
                digit -= 1
                residual += leading
            }
            var borrow: UInt64 = 0
            for i in 0..<n {
                let product = digit * UInt64(denominator[i]) + borrow
                let low = UInt32(truncatingIfNeeded:product)
                let old = dividend[offset+i]
                dividend[offset+i] = old &- low
                borrow = (product >> 32) + (old < low ? 1 : 0)
            }
            let top = UInt64(dividend[offset+n])
            dividend[offset+n] = UInt32(truncatingIfNeeded:top &- borrow)
            if top < borrow {
                // The estimate can still exceed the quotient by one.
                digit -= 1
                var carry: UInt64 = 0
                for i in 0..<n {
                    let sum = UInt64(dividend[offset+i]) + UInt64(denominator[i]) + carry
                    dividend[offset+i] = UInt32(truncatingIfNeeded:sum)
                    carry = sum >> 32
                }
                dividend[offset+n] &+= UInt32(carry)
            }
            quotient[offset] = UInt32(digit)
        }
        let remainder = try Self(Array(dividend.prefix(n))).shifted(-shift)
        return (Self(quotient,negative:negativeQuotient), negative ? remainder.negated : remainder)
    }

    func truncated(to width: Int, signed: Bool) throws -> Self {
        if width == 0 || isZero { return .zero }
        if signed && bitCount < width || !signed && !negative && bitCount <= width { return self }
        guard width <= Self.wordLimit * 32 else { throw Self.tooLarge }

        let count = (width + 31) / 32, last = count - 1
        let highMask = UInt32.max >> ((32 - width % 32) % 32)
        var result = (0..<count).map(limb)
        func negateBits(_ words: inout [UInt32]) {
            var carry: UInt64 = 1
            for i in words.indices {
                let n = UInt64(~words[i]) + carry
                words[i] = UInt32(truncatingIfNeeded: n)
                carry = n >> 32
            }
        }
        if negative { negateBits(&result) }
        result[last] &= highMask
        let sign = signed && result[last] & (UInt32(1) << ((width - 1) % 32)) != 0
        if sign { negateBits(&result); result[last] &= highMask }
        return Self(result, negative: sign)
    }

    func bitwise(_ op: String, _ b: Self) -> Self {
        let count = max(words.count,b.words.count) + 1
        func complement(_ value: Self) -> [UInt32] {
            var carry: UInt64 = value.negative ? 1 : 0
            return (0..<count).map { i in
                let v = UInt64(value.negative ? ~value.limb(i) : value.limb(i)) + carry
                carry = v >> 32
                return UInt32(truncatingIfNeeded: v)
            }
        }
        let a = complement(self), rhs = complement(b)
        var result = zip(a,rhs).map { x,y in op == "&" ? x & y : (op == "|" ? x | y : x ^ y) }
        let neg = (result.last ?? 0) >> 31 != 0
        if neg {
            var carry: UInt64 = 1
            for i in result.indices {
                let v = UInt64(~result[i]) + carry
                result[i] = UInt32(truncatingIfNeeded: v); carry = v >> 32
            }
        }
        return Self(result, negative: neg)
    }

    static func from(_ n: Double) throws -> Self {
        guard n.isFinite, n.rounded(.towardZero) == n else { throw Problem.js("RangeError") }
        if n == 0 { return .zero }
        let raw = abs(n).bitPattern, exponent = Int(raw >> 52) - 1023
        let m = (raw & 0xfffffffffffff) | (UInt64(1) << 52)
        let integral = try Self([UInt32(truncatingIfNeeded:m),UInt32(m >> 32)]).shifted(exponent-52)
        return n < 0 ? integral.negated : integral
    }

    // Integer Newton iteration starts above the root and decreases to its floor.
    func root(cubic: Bool) throws -> Self {
        let value = magnitude
        if value <= .one { return self }
        let degree = cubic ? 3 : 2
        var x = try Self.one.shifted((value.bitCount + degree - 1) / degree)
        while true {
            let divisor = try cubic ? x.times(x) : x
            let quotient = try value.divided(divisor).0
            let next = try cubic ? x.shifted(1).adding(quotient).divided(Self([3])).0 :
                x.adding(quotient).shifted(-1)
            if next >= x { return negative ? x.negated : x }
            x = next
        }
    }

    func operate(_ op: String, _ b: Self) throws -> Value {
        switch op {
        case "+": return try .bigint(adding(b))
        case "-": return try .bigint(adding(b.negated))
        case "*": return try .bigint(times(b))
        case "/": return try .bigint(divided(b).0)
        case "%": return try .bigint(divided(b).1)
        case "&","|","^": return .bigint(bitwise(op,b))
        case "<<",">>":
            let n = b.words.count > 1 ? Int(UInt32.max) : Int(b.limb(0))
            return try .bigint(shifted((op == "<<") != b.negative ? n : -n))
        case ">>>": throw Problem.js("TypeError")
        case "**":
            if b.negative { throw Problem.js("RangeError") }
            if b.isZero { return .bigint(.one) }
            if isZero || self == .one { return .bigint(self) }
            if self == Self.one.negated { return .bigint(b.limb(0) & 1 == 0 ? .one : self) }
            guard b.words.count <= 1, b.limb(0) < Self.wordLimit*32 else { throw Self.tooLarge }
            if words.count == 1 && words[0] == 2 {
                let value = try Self.one.shifted(Int(b.limb(0)))
                return .bigint(negative && b.limb(0) & 1 != 0 ? value.negated : value)
            }
            var n = b.limb(0), power = self, result = Self.one
            while n > 0 {
                if n & 1 != 0 { result = try result.times(power) }
                n >>= 1
                if n > 0 { power = try power.times(power) }
            }
            return .bigint(result)
        default: throw InterpreterFault.invalidProgram
        }
    }
}

// Compare without converting the integer to binary64, including beyond 2^53.
func compareBigInt(_ a: BigInteger, _ value: Value, op: String, reversed: Bool) throws -> Value? {
    guard ["==", "!=", "<", ">", "<=", ">="].contains(op) else { return nil }
    func order(_ b: BigInteger) -> Int { a < b ? -1 : a > b ? 1 : 0 }
    let relation: Int?
    switch value {
    case .bigint(let b): relation = order(b)
    case .string(let text): relation = try BigInteger.parse(text).map(order)
    case .symbol where op == "==" || op == "!=": relation = nil
    case .symbol: throw Problem.js("TypeError")
    case .null where op == "==" || op == "!=": relation = nil
    case .number, .bool, .null, .undefined:
        let n = try value.numeric()
        if n.isNaN { relation = nil }
        else if n == .infinity { relation = -1 }
        else if n == -.infinity { relation = 1 }
        else {
            let whole = n.rounded(.towardZero)
            let c = try order(.from(whole))
            relation = c == 0 && n != whole ? (n > whole ? -1 : 1) : c
        }
    default: throw Problem.unsupported("object-to-primitive conversion")
    }
    guard var c = relation else { return .bool(op == "!=") }
    if reversed { c = -c }
    switch op {
    case "==": return .bool(c == 0)
    case "!=": return .bool(c != 0)
    case "<": return .bool(c < 0)
    case ">": return .bool(c > 0)
    case "<=": return .bool(c <= 0)
    default: return .bool(c >= 0)
    }
}

extension JavaScriptRealm {
    func installBigIntMath() {
        guard let id = objectID(builtin("BigInt")) else { return }
        for name in ["abs","cbrt","max","min","pow","sign","sqrt"] {
            heap[id].hidden(name, builtin("BigInt." + name))
        }
    }

    func bigIntMath(_ name: String, _ args: [Value]) throws -> Value {
        if name == "BigInt.min" || name == "BigInt.max" {
            guard case .bigint(var result) = args.first else { throw typeError(name + " requires every argument to be a BigInt") }
            for argument in args.dropFirst() {
                guard case .bigint(let n) = argument else { throw typeError(name + " requires every argument to be a BigInt") }
                result = name == "BigInt.min" ? min(result,n) : max(result,n)
            }
            return .bigint(result)
        }
        if name == "BigInt.pow" {
            guard case .bigint(let base) = args.first else { throw typeError(name + " requires the first argument to be a BigInt") }
            guard case .bigint(let exponent) = args.dropFirst().first else { throw typeError(name + " requires the second argument to be a BigInt") }
            if exponent.negative { throw GuestThrow(value:newError("RangeError",message:Units("Negative exponent is not allowed".utf16))) }
            return try base.operate("**",exponent)
        }
        let requirement = name + " requires the argument to be a " + (name == "BigInt.sqrt" ? "positive BigInt" : "BigInt")
        guard case .bigint(let n) = args.first else { throw typeError(requirement) }
        switch name {
        case "BigInt.abs": return .bigint(n.magnitude)
        case "BigInt.sign": return .bigint(n.isZero ? .zero : n.negative ? BigInteger.one.negated : .one)
        case "BigInt.cbrt": return try .bigint(n.root(cubic:true))
        case "BigInt.sqrt":
            guard !n.negative else { throw GuestThrow(value:newError("RangeError",message:Units(requirement.utf16))) }
            return try .bigint(n.root(cubic:false))
        default: throw InterpreterFault.invalidProgram
        }
    }
}

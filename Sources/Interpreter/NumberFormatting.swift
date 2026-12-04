// A finite binary64 is an integer significand times an exact power of two.
private func binaryParts(_ n: Double) -> (BigInteger, Int) {
    let bits = abs(n).bitPattern
    let exponent = Int(bits >> 52), fraction = bits & 0x000f_ffff_ffff_ffff
    let mantissa = exponent == 0 ? fraction : fraction | (1 << 52)
    return (BigInteger([UInt32(truncatingIfNeeded: mantissa), UInt32(mantissa >> 32)]), exponent == 0 ? -1074 : exponent - 1075)
}

private func powerOfFive(_ exponent: Int) throws -> BigInteger {
    var n = exponent, base = BigInteger([5]), result = BigInteger.one
    while n > 0 {
        if n & 1 != 0 { result = try result.times(base) }
        n >>= 1
        if n > 0 { base = try base.times(base) }
    }
    return result
}

private func exactDecimal(_ n: Double) throws -> (digits: [UInt8], point: Int) {
    if n == 0 { return ([48],1) }
    let (mantissa, shift) = binaryParts(n)
    let integer = try shift >= 0 ? mantissa.shifted(shift) : mantissa.times(powerOfFive(-shift))
    let digits = Array(integer.string().utf8)
    return (digits, digits.count + min(0, shift))
}

private func roundedDecimal(_ digits: [UInt8], keep: Int) -> [UInt8] {
    if keep < 0 { return [48] }
    var result = Array(digits.prefix(keep))
    if keep < digits.count && digits[keep] >= 53 {
        while result.last == 57 { result.removeLast() }
        if result.isEmpty { return [49] + Array(repeating: 48, count: keep) }
        result[result.count-1] += 1
    }
    result += Array(repeating: 48, count: max(0, keep-result.count))
    return result.isEmpty ? [48] : result
}

private func decimalPoint(_ digits: [UInt8], _ point: Int) -> String {
    let s = String(decoding: digits, as: UTF8.self)
    if point <= 0 { return "0." + String(repeating: "0", count: -point) + s }
    if point >= digits.count { return s + String(repeating: "0", count: point-digits.count) }
    return String(s.prefix(point)) + "." + String(s.dropFirst(point))
}

private func scientific(_ digits: [UInt8], exponent: Int) -> String {
    decimalPoint(digits, 1) + "e" + (exponent >= 0 ? "+" : "") + String(exponent)
}

private func radixText(_ n: Double, radix: Int) throws -> String {
    if !n.isFinite || n == 0 || radix == 10 { return numberText(n) }
    let (significand, shift) = binaryParts(n)
    let numer = try significand.shifted(max(0, shift))
    let denom = try BigInteger.one.shifted(max(0, -shift))
    var (integer, remainder) = try numer.divided(denom)
    let sign = n < 0 ? "-" : ""
    if remainder.isZero { return sign + integer.string(radix: UInt32(radix)) }
    let base = BigInteger([UInt32(radix)]), alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz".utf8)
    var digits: [Int] = [], scale = BigInteger.one
    // Stop once a radix fraction rounds back to the original binary64.
    let half = try denom.shifted(1)
    while !remainder.isZero {
        let (digit, rest) = try remainder.times(base).divided(denom)
        digits.append(Int(digit.words.first ?? 0))
        remainder = rest; scale = try scale.times(base)
        let twice = try remainder.shifted(1)
        let canRoundDown = twice < scale || twice == scale && n.bitPattern & 1 == 0
        let distanceUp = try half.adding(twice.negated)
        let canRoundUp = distanceUp < scale || distanceUp == scale && n.bitPattern & 1 == 0
        if canRoundDown || canRoundUp {
            if canRoundUp && (!canRoundDown || twice >= denom) {
                var i = digits.count
                while i > 0 && digits[i-1] == radix-1 { i -= 1 }
                digits.removeLast(digits.count-i)
                if i == 0 { integer = try integer.adding(.one) } else { digits[i-1] += 1 }
            }
            break
        }
    }
    while digits.last == 0 { digits.removeLast() }
    return sign + integer.string(radix: UInt32(radix)) + (digits.isEmpty ? "" : "." + String(decoding: digits.map { alphabet[$0] }, as: UTF8.self))
}

extension JavaScriptRealm {
    func numberFormat(_ method: String, _ receiver: Value, _ a: Value) throws -> Value {
        let v = objectID(receiver).flatMap { heap[$0].boxed } ?? receiver
        guard case .number(let x) = v else { throw Problem.js("TypeError") }
        let short = a.same(.undefined), arg = try short ? 0 : numberValue(a).rounded(.towardZero)
        let precision = arg.isNaN ? 0 : arg
        if method == "toString" {
            guard short || (2...36).contains(precision) else { throw rangeError("toString() radix argument must be between 2 and 36") }
            return try .string(Units(radixText(x, radix: short ? 10 : Int(precision)).utf16))
        }
        if method == "toPrecision" && short || method != "toFixed" && !x.isFinite { return .string(Units(numberText(x).utf16)) }
        guard ((method == "toPrecision" ? 1.0 : 0.0)...100).contains(precision) else { throw Problem.js("RangeError") }
        let p = Int(precision), sign = x < 0 ? "-" : ""
        if method == "toFixed" && (!x.isFinite || abs(x) >= 1e21) { return .string(Units(numberText(x).utf16)) }
        let (digits, point) = try exactDecimal(x)
        let body: String
        if method == "toFixed" {
            var rounded = roundedDecimal(digits, keep: point+p)
            if rounded.count <= p { rounded = Array(repeating: 48, count: p+1-rounded.count) + rounded }
            body = decimalPoint(rounded, rounded.count - p)
        } else if method == "toExponential" && short {
            let text = numberText(abs(x)).split(separator: "e")
            var d = Array(text[0].utf8.filter { $0 != 46 })
            var e = (text[0].split(separator: ".").first?.count ?? 1) - 1 + (text.count == 2 ? Int(text[1]) ?? 0 : 0)
            while d.count > 1 && d.first == 48 { d.removeFirst(); e -= 1 }
            while d.count > 1 && d.last == 48 { d.removeLast() }
            body = scientific(d, exponent: e)
        } else {
            let count = method == "toExponential" ? p+1 : p
            var d = roundedDecimal(digits, keep: count), e = point-1
            if d.count > count { d.removeLast(); e += 1 }
            body = method == "toExponential" || e < -6 || e >= p ? scientific(d, exponent: e) : decimalPoint(d, e+1)
        }
        return .string(Units((sign + body).utf16))
    }

    func preciseSum(_ iterable: Value) throws -> Value {
        let it = try iteration(iterable, keys: false)
        var total = BigInteger.zero, posInf = false, negInf = false, nan = false, allNegativeZero = true
        while let v = try next(it) {
            guard case .number(let n) = v else { _ = try? close(it); throw Problem.js("TypeError") }
            if n.bitPattern != (-0.0).bitPattern { allNegativeZero = false }
            if n.isNaN { nan = true }
            else if n == .infinity { posInf = true }
            else if n == -.infinity { negInf = true }
            else if n != 0 && !nan && !posInf && !negInf {
                let (m, shift) = binaryParts(n)
                total = try total.adding((n < 0 ? m.negated : m).shifted(shift + 1074))
            }
        }
        if nan || posInf && negInf { return .number(.nan) }
        if posInf || negInf { return .number(posInf ? .infinity : -.infinity) }
        if total.isZero { return .number(allNegativeZero ? -0.0 : 0) }
        let magnitude = total.magnitude, shift = max(0, magnitude.bitCount - 53)
        var unit = try magnitude.shifted(-shift)
        if shift > 0 {
            let rest = try magnitude.adding(unit.shifted(shift).negated)
            let half = try BigInteger.one.shifted(shift - 1)
            if rest > half || rest == half && (unit.words.first ?? 0) & 1 == 1 { unit = try unit.adding(.one) }
        }
        let mantissa = Double(unit.words.first ?? 0) + (unit.words.count > 1 ? Double(unit.words[1]) * 4294967296 : 0)
        return .number(Double(sign: total.negative ? .minus : .plus, exponent: shift - 1074, significand: mantissa))
    }
}

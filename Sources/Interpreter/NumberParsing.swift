private func digit(_ c: UInt16) -> UInt32 {
    switch c {
    case 48...57: return UInt32(c - 48)
    case 65...90: return UInt32(c - 65) + 10
    case 97...122: return UInt32(c - 97) + 10
    default: return 36
    }
}

func stringToNumber(_ units: Units) -> Double {
    guard let start = units.firstIndex(where: { !isJSSpace($0) }),
          let end = units.lastIndex(where: { !isJSSpace($0) }) else { return 0 }
    let text = units[start...end]
    if text.count >= 2, text[start] == 48 {
        let radix: UInt32
        switch text[start + 1] {
        case 88, 120: radix = 16
        case 66, 98: radix = 2
        case 79, 111: radix = 8
        default: radix = 0
        }
        if radix != 0 {
            let digits = text.dropFirst(2)
            guard !digits.isEmpty else { return .nan }
            var value = 0.0
            var place = 1.0
            // WebKit accumulates overflowing integer literals from the least
            // significant digit. Continue validating even after overflow.
            for unit in digits.reversed() {
                let n = digit(unit)
                guard n < radix else { return .nan }
                if n != 0 { value += Double(n) * place }
                place *= Double(radix)
            }
            return value
        }
    }
    if text.elementsEqual("Infinity".utf16) || text.elementsEqual("+Infinity".utf16) { return .infinity }
    if text.elementsEqual("-Infinity".utf16) { return -.infinity }
    guard text.allSatisfy({ (48...57).contains($0) || $0 == 43 || $0 == 45 || $0 == 46 || $0 == 69 || $0 == 101 }) else { return .nan }
    return Double(String(decoding: text, as: UTF16.self)) ?? .nan
}

func parseIntegerPrefix(_ text: Units, radix raw: Double) -> Double {
    var i = text.firstIndex(where: { !isJSSpace($0) }) ?? text.count
    let negative = i < text.count && text[i] == 45
    if i < text.count && (text[i] == 43 || text[i] == 45) { i += 1 }
    let r = Int32(bitPattern: uint32(raw))
    guard r == 0 || (2...36).contains(r) else { return .nan }
    var radix = r == 0 ? 10 : UInt32(r)
    if (r == 0 || r == 16), i + 1 < text.count, text[i] == 48, text[i + 1] == 88 || text[i + 1] == 120 {
        i += 2
        radix = 16
    }
    let start = i
    var words: [UInt32] = []
    while i < text.count {
        let d = digit(text[i])
        guard d < radix else { break }
        var carry = UInt64(d)
        for j in words.indices {
            let n = UInt64(words[j]) * UInt64(radix) + carry
            words[j] = UInt32(truncatingIfNeeded: n)
            carry = n >> 32
        }
        if carry != 0 { words.append(UInt32(carry)) }
        if words.count > 32 { return negative ? -.infinity : .infinity }
        i += 1
    }
    guard i > start else { return .nan }
    let n = Double(BigInteger(words).string()) ?? .infinity
    return negative ? -n : n
}

func parseFloatPrefix(_ text: Units) -> Double {
    let start = text.firstIndex(where: { !isJSSpace($0) }) ?? text.count
    var i = start
    if i < text.count && (text[i] == 43 || text[i] == 45) { i += 1 }
    if text[i...].starts(with: "Infinity".utf16) { return text[start] == 45 ? -.infinity : .infinity }
    let integer = i
    while i < text.count && digit(text[i]) < 10 { i += 1 }
    let hasInteger = i > integer
    if i < text.count && text[i] == 46 {
        i += 1
        let fraction = i
        while i < text.count && digit(text[i]) < 10 { i += 1 }
        guard hasInteger || i > fraction else { return .nan }
    } else if !hasInteger { return .nan }
    if i < text.count && (text[i] == 69 || text[i] == 101) {
        let exponent = i
        i += 1
        if i < text.count && (text[i] == 43 || text[i] == 45) { i += 1 }
        let first = i
        while i < text.count && digit(text[i]) < 10 { i += 1 }
        if i == first { i = exponent }
    }
    return Double(String(decoding: text[start..<i], as: UTF16.self)) ?? .nan
}

// Keep literal text as ECMAScript code units, including unpaired surrogates.


// Swift String equality normalizes canonically equivalent identifiers. ECMAScript
// compares the original code units when it resolves names in lexical environments.
extension Dictionary where Key == Units {
    subscript(_ identifier: String) -> Value? {
        get { self[Units(identifier.utf16)] }
        set { self[Units(identifier.utf16)] = newValue }
    }
}

enum Problem: Error {
    case js(String, String? = nil)
    case unsupported(String)
    case limit(String)
}

enum Token: Equatable {
    case invalid(String)
    case end, privateName(String), word(String), escapedKeyword(String), symbol(String), number(Double), bigint(BigInteger), string(Units), template(Units?, resume: Bool, tail: Bool)
}

enum SyntaxRecovery {
    case irrecoverable, recoverable, unterminatedLiteral
}

struct Lexeme {
    let token: Token
    let newlineBefore: Bool
    let start: Int
    let end: Int
    let legacyLiteral: Bool
    let exactUseStrict: Bool
    var templateEscapeError: String? = nil
}

func isLineEnd(_ c: UInt16) -> Bool {
    c == 10 || c == 13 || c == 0x2028 || c == 0x2029
}

func isJSSpace(_ c: UInt16) -> Bool {
    switch c {
    case 9...13, 32, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff: true
    default: false
    }
}

private func letter(_ c: UInt16) -> Bool {
    (65...90).contains(c) || (97...122).contains(c) || c == 95 || c == 36
}

private func decimal(_ c: UInt16) -> Bool { (48...57).contains(c) }

private func hex(_ c: UInt16) -> UInt16? {
    switch c {
    case 48...57: c - 48
    case 65...70: c - 55
    case 97...102: c - 87
    default: nil
    }
}

struct Lexer {
    private static let singleSymbols: [String?] = {
        var symbols = [String?](repeating: nil, count: 128)
        for character in "()[].;,:+-*/%!<>=?&|^~" {
            if let ascii = character.asciiValue { symbols[Int(ascii)] = String(character) }
        }
        return symbols
    }()

    private static let operators: [UInt16: [(String, Units)]] = {
        var grouped: [UInt16: [(String, Units)]] = [:]
        for op in [">>>=", "**=", ">>>", ">>=", "<<=", "&&=", "||=", "??=", "&=", "|=", "^=", "===", "!==", "**", "++", "--", "==", "!=", "=>", "<=", ">=", "&&", "||",
                             "??", "?.", "+=", "-=", "*=", "/=", "%=", "<<", ">>", "..."] {
            let chars = Units(op.utf16)
            grouped[chars[0], default: []].append((op, chars))
        }
        return grouped
    }()
    private let units: Units
    private var i = 0
    private var tokenStart = 0
    private var templateBraces: [Int] = []

    private var legacyLiteral = false
    private let module: Bool
    private let initialHTMLClose: Bool
    private let shellBuiltin: Bool

    init(_ source: Units, module: Bool = false, initialHTMLClose: Bool = true, shellBuiltin: Bool = false) {
        units = source
        self.module = module
        self.initialHTMLClose = initialHTMLClose
        self.shellBuiltin = shellBuiltin
    }

    private func peek(_ ahead: Int = 0) -> UInt16 {
        i + ahead < units.count ? units[i + ahead] : 0
    }

    func source(_ start: Int, _ end: Int) -> Slice<Units> { units[start..<end] }

    private func ascii(_ start: Int) -> String {
        String(decoding: units[start..<i], as: UTF16.self)
    }

    // Web Inspector uses these distinctions to decide whether Return should
    // submit an expression or continue it on the next line.
    private(set) var tokenFailure: (kind: SyntaxRecovery, start: Int, end: Int)?
    private var invalidMessage: String?
    private mutating func invalid(_ message: String) -> Problem {
        invalidMessage = message
        return .js("SyntaxError")
    }

    mutating func next() throws -> Lexeme {
        invalidMessage = nil
        tokenFailure = nil
        do { return try scanToken() }
        catch Problem.js("SyntaxError", nil) {
            let start = tokenStart
            let message: String
            if let invalidMessage { message = invalidMessage }
            else if units[start...].starts(with:[47,42]) { message = "Multiline comment was not closed properly" }
            else if let (scalar, width) = scalarAt(start), i <= start + width {
                message = "Invalid character: '" + String(scalar) + "'"
            } else { message = "Invalid token" }
            if tokenFailure == nil {
                var kind = SyntaxRecovery.irrecoverable
                if i == units.count && i > start {
                    let first = units[start]
                    if units[start...].starts(with: [47, 42]) || first == 96 || first == 125 && templateBraces.last == 0 {
                        kind = .recoverable
                    } else if decimal(first) || first == 46 || first == 92 || first == 34 || first == 39 || letter(first) {
                        kind = .unterminatedLiteral
                    }
                }
                tokenFailure = (kind, start, i)
            }
            i = max(i,min(units.count,start + 1))
            return Lexeme(token:.invalid(message), newlineBefore:false, start:start, end:i, legacyLiteral:false, exactUseStrict:false)
        }
    }

    private mutating func scanToken() throws -> Lexeme {
        let firstLine = i == 0 && initialHTMLClose
        var newline = false
        legacyLiteral = false
        while i < units.count {
            if isJSSpace(peek()) {
                newline = newline || isLineEnd(peek())
                i += 1
            } else if (peek() == 47 && peek(1) == 47) || (i == 0 && peek() == 35 && peek(1) == 33) {
                i += 2
                while i < units.count && !isLineEnd(peek()) { i += 1 }
            } else if !module && ((peek() == 60 && peek(1) == 33 && peek(2) == 45 && peek(3) == 45)
                    || ((firstLine || newline) && peek() == 45 && peek(1) == 45 && peek(2) == 62)) {
                while i < units.count && !isLineEnd(peek()) { i += 1 }
            } else if peek() == 47 && peek(1) == 42 {
                tokenStart = i
                i += 2
                while i < units.count && !(peek() == 42 && peek(1) == 47) {
                    newline = newline || isLineEnd(peek())
                    i += 1
                }
                guard i < units.count else { throw Problem.js("SyntaxError") }
                i += 2
            } else { break }
        }
        let token: Token
        let start = i
        tokenStart = i
        let c = peek()
        if i == units.count {
            token = .end
        } else if letter(c) || c == 92 || (c >= 128 && scalarAt(i)?.0.properties.isIDStart == true) {
            token = try identifier()
        } else if c == 64 && shellBuiltin {
            i += 1; token = .symbol("@")
        } else if c == 35 {
            i += 1
            guard letter(peek()) || peek() == 92 || scalarAt(i)?.0.properties.isIDStart == true else { throw Problem.js("SyntaxError") }
            switch try identifier() {
            case .word(let name), .escapedKeyword(let name): token = .privateName(name)
            default: throw InterpreterFault.invalidProgram
            }
        } else if decimal(c) || (c == 46 && decimal(peek(1))) {
            token = try number()
        } else if c == 96 || c == 125 && templateBraces.last == 0 {
            token = try template(resume: c == 125)
        } else if c == 123 || c == 125 {
            i += 1
            if !templateBraces.isEmpty { templateBraces[templateBraces.count - 1] += c == 123 ? 1 : -1 }
            token = .symbol(c == 123 ? "{" : "}")
        } else if c == 34 || c == 39 {
            token = .string(try string(quote: c))
        } else {
            // Longest match prevents a valid, unsupported operator from splitting into two tokens.
            if let op = Self.operators[c]?.first(where: { units[i...].starts(with: $0.1) && !($0.0 == "?." && decimal(peek(2))) })?.0 {
                i += op.utf16.count
                token = .symbol(op)
            } else if c < 128, let symbol = Self.singleSymbols[Int(c)] {
                i += 1
                token = .symbol(symbol)
            } else {
                throw Problem.js("SyntaxError")
            }
        }
        let exactUseStrict = (c == 34 || c == 39) && i - start == 12
            && units[(start + 1)..<(i - 1)].elementsEqual("use strict".utf16)
        return Lexeme(token: token, newlineBefore: newline, start: start, end: i, legacyLiteral: legacyLiteral, exactUseStrict: exactUseStrict, templateEscapeError:invalidMessage)
    }

    private func scalarAt(_ index: Int) -> (Unicode.Scalar, Int)? {
        guard index < units.count else { return nil }
        let head = units[index]
        if (0xd800...0xdbff).contains(head), index + 1 < units.count {
            let tail = units[index + 1]
            guard (0xdc00...0xdfff).contains(tail) else { return nil }
            let cp = 0x10000 + (UInt32(head - 0xd800) << 10) + UInt32(tail - 0xdc00)
            return Unicode.Scalar(cp).map { ($0, 2) }
        }
        return Unicode.Scalar(head).map { ($0, 1) }
    }

    private mutating func escapedScalar() throws -> Unicode.Scalar {
        guard peek() == 92, peek(1) == 117 else {
            let end = min(i + 1, units.count)
            tokenFailure = (end == units.count ? .unterminatedLiteral : .irrecoverable, tokenStart, end)
            throw Problem.js("SyntaxError")
        }
        i += 2
        var cp: UInt32 = 0
        if peek() == 123 {
            i += 1
            let start = i
            while let n = hex(peek()) {
                cp = cp * 16 + UInt32(n)
                guard cp <= 0x10ffff else { throw Problem.js("SyntaxError") }
                i += 1
            }
            guard start < i, peek() == 125 else { throw Problem.js("SyntaxError") }
            i += 1
        } else {
            for _ in 0..<4 {
                guard let n = hex(peek()) else { throw Problem.js("SyntaxError") }
                cp = cp * 16 + UInt32(n)
                i += 1
            }
        }
        guard let scalar = Unicode.Scalar(cp) else { throw Problem.js("SyntaxError") }
        return scalar
    }

    private mutating func identifier() throws -> Token {
        let start = i
        while letter(peek()) || decimal(peek()) { i += 1 }
        if peek() != 92 && peek() < 128 { return .word(ascii(start)) }
        var name = ascii(start)
        var escaped = false
        while i < units.count {
            let first = i == start, escape = peek() == 92, scalarStart = i
            let scalar: Unicode.Scalar
            var length = 0
            if escape { scalar = try escapedScalar(); escaped = true }
            else if let (s,n) = scalarAt(i) { scalar = s; length = n }
            else { break }
            let valid = scalar == "$" || scalar == "_" || (first ? scalar.properties.isIDStart :
                scalar.properties.isIDContinue || scalar.value == 0x200c || scalar.value == 0x200d)
            if !valid {
                if escape { throw invalid("Invalid unicode escape in identifier: '" + ascii(scalarStart) + "'") }
                break
            }
            name.unicodeScalars.append(scalar)
            i += length
        }
        return escaped && Parser.reserved.contains(name) ? .escapedKeyword(name) : .word(name)
    }

    private mutating func number() throws -> Token {
        let start = i
        var radix: UInt16 = 10
        if peek() == 48 {
            switch peek(1) {
            case 88, 120: radix = 16
            case 66, 98: radix = 2
            case 79, 111: radix = 8
            case 95:
                tokenFailure = (.unterminatedLiteral, tokenStart, i + 1)
                throw Problem.js("SyntaxError")
            case 48...57:
                legacyLiteral = true
                while decimal(peek()) { i += 1 }
                let digits = units[start..<i]
                if digits.allSatisfy({ $0 <= 55 }) {
                    guard !letter(peek()), peek() != 92,
                          let n = try BigInteger.parse(Units([48, 111]) + digits) else { throw Problem.js("SyntaxError") }
                    return .number(Double(n.string()) ?? .infinity)
                }
                if letter(peek()) && peek() != 69 && peek() != 101 { throw Problem.js("SyntaxError") }
            default: break
            }
        }
        var integer = true
        if radix != 10 {
            i += 2
            guard let firstDigit = hex(peek()), firstDigit < radix else {
                tokenFailure = (.unterminatedLiteral, start, start + 1)
                throw Problem.js("SyntaxError")
            }
            try digits(radix, required: true)
        } else {
            if !legacyLiteral { try digits(10, required: false) }
            if peek() == 46 {
                integer = false
                i += 1
                try digits(10, required: false)
            }
            if peek() == 69 || peek() == 101 {
                integer = false
                i += 1
                if peek() == 43 || peek() == 45 { i += 1 }
                try digits(10, required: true)
            }
        }
        let end = i
        let bigint = peek() == 110
        if bigint { i += 1 }
        guard !letter(peek()), !decimal(peek()), integer || !bigint else { throw Problem.js("SyntaxError") }
        // Each decimal integer with at most 15 digits is exactly representable.
        if integer && !bigint && radix == 10 && end - start <= 15 {
            var value: UInt64 = 0
            for index in start..<end {
                let digit = units[index]
                if digit != 95 { value = value * 10 + UInt64(digit - 48) }
            }
            return .number(Double(value))
        }
        let text = units[start..<end].filter { $0 != 95 }
        if bigint || radix != 10 {
            guard let n = try BigInteger.parse(Units(text)) else { throw Problem.js("SyntaxError") }
            return bigint ? .bigint(n) : .number(Double(n.string()) ?? .infinity)
        }
        guard let n = Double(String(decoding: text, as: UTF16.self)) else { throw Problem.js("SyntaxError") }
        return .number(n)
    }

    private mutating func digits(_ radix: UInt16, required: Bool) throws {
        let start = i
        while let digit = hex(peek()), digit < radix {
            i += 1
            if peek() == 95 {
                i += 1
                guard let next = hex(peek()), next < radix else {
                    tokenFailure = (radix == 10 ? .irrecoverable : .unterminatedLiteral, tokenStart, i - 1)
                    throw Problem.js("SyntaxError")
                }
            }
        }
        if required && i == start { throw Problem.js("SyntaxError") }
    }

    private mutating func string(quote: UInt16) throws -> Units {
        i += 1
        let start = i
        var segment = i
        var result: Units = []
        while i < units.count {
            let c = units[i]
            i += 1
            if c == quote {
                if segment == start { return units.sliced(start..<(i-1)) }
                result.append(contentsOf:units[segment..<(i-1)])
                return result
            }
            if c == 10 || c == 13 {
                tokenFailure = (.irrecoverable, tokenStart, i - 1)
                throw Problem.js("SyntaxError")
            }
            if c != 92 { continue }
            result.append(contentsOf:units[segment..<(i-1)])
            try escape(into: &result, template: false)
            segment = i
        }
        throw Problem.js("SyntaxError")
    }
    private mutating func template(resume: Bool) throws -> Token {
        i += 1
        var valid = true
        var text: Units = []
        while i < units.count {
            let c = peek()
            i += 1
            if c == 96 {
                if resume { templateBraces.removeLast() }
                return .template(valid ? text : nil, resume: resume, tail: true)
            }
            if c == 36 && peek() == 123 {
                i += 1
                if !resume { templateBraces.append(0) }
                return .template(valid ? text : nil, resume: resume, tail: false)
            }
            if c == 92 {
                let previousError = invalidMessage
                let escapeCode = peek()
                do { try escape(into: &text, template: true) }
                catch Problem.js("SyntaxError", nil) {
                    tokenFailure = nil
                    valid = false
                    if let previousError { invalidMessage = previousError }
                    else {
                        switch escapeCode {
                        case 117: invalidMessage = #"\u can only be followed by a Unicode character sequence"#
                        case 120: invalidMessage = #"\x can only be followed by a hex character sequence"#
                        default: invalidMessage = #"The only valid numeric escape in strict mode is '\0'"#
                        }
                    }
                }
            }
            else if c == 13 { if peek() == 10 { i += 1 }; text.append(10) }
            else { text.append(c) }
        }
        throw invalid("Unexpected EOF")
    }

    private mutating func escape(into result: inout Units, template: Bool) throws {
        guard i < units.count else { throw Problem.js("SyntaxError") }
        let e = units[i]
        i += 1
        switch e {
        case 10, 0x2028, 0x2029: return
        case 13: if peek() == 10 { i += 1 }
        case 98: result.append(8)
        case 102: result.append(12)
        case 110: result.append(10)
        case 114: result.append(13)
        case 116: result.append(9)
        case 118: result.append(11)
        case 48 where !decimal(peek()): result.append(0)
        case 48...57:
            if template { throw Problem.js("SyntaxError") }
            legacyLiteral = true
            if e >= 56 { result.append(e); break }
            var value = e - 48
            let additional = e <= 51 ? 2 : 1
            for _ in 0..<additional where (48...55).contains(peek()) {
                value = value * 8 + (peek() - 48)
                i += 1
            }
            result.append(value)
        case 117 where peek() == 123:
            i += 1
            let start = i
            var scalar: UInt32 = 0
            while let digit = hex(peek()) {
                scalar = scalar * 16 + UInt32(digit)
                guard scalar <= 0x10ffff else { throw invalid("\\u can only be followed by a Unicode character sequence") }
                i += 1
            }
            guard i > start, peek() == 125 else { throw Problem.js("SyntaxError") }
            i += 1
            if scalar < 0x10000 { result.append(UInt16(scalar)) }
            else {
                let offset = scalar - 0x10000
                result += [UInt16(0xd800 + (offset >> 10)), UInt16(0xdc00 + (offset & 1023))]
            }
        case 117, 120:
            if e == 120 && (hex(peek()) == nil || hex(peek(1)) == nil) {
                let incomplete = i == units.count || (hex(peek()) != nil && i + 1 == units.count)
                tokenFailure = (incomplete ? .unterminatedLiteral : .irrecoverable, tokenStart, i)
                throw Problem.js("SyntaxError")
            }
            var unit: UInt16 = 0
            for _ in 0..<(e == 117 ? 4 : 2) {
                guard let digit = hex(peek()) else { throw Problem.js("SyntaxError") }
                unit = unit * 16 + digit
                i += 1
            }
            result.append(unit)
        default: result.append(e)
        }
    }

}

extension Lexer {
    mutating func regularExpression(_ start: Int) throws -> (pattern:Slice<Units>, flags:Slice<Units>, end:Int) {
        i = start+1
        var inside = false
        while i < units.count {
            let c = units[i]; i += 1
            if isLineEnd(c) {
                tokenFailure = (.unterminatedLiteral, start, i - 1)
                throw Problem.js("SyntaxError")
            }
            if c == 92 {
                guard i < units.count, !isLineEnd(units[i]) else { break }
                i += 1
            } else if c == 91 { inside = true }
            else if c == 93 { inside = false }
            else if c == 47 && !inside {
                let end = i
                while i < units.count {
                    if letter(peek()) || decimal(peek()) || peek() == 0x200c || peek() == 0x200d { i += 1 }
                    else if let (scalar,width) = scalarAt(i), scalar.properties.isIDContinue { i += width }
                    else { break }
                }
                return (units[start+1..<end-1],units[end..<i],i)
            }
        }
        tokenFailure = (.unterminatedLiteral, start, i)
        throw Problem.js("SyntaxError")
    }
}

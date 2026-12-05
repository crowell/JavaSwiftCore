func repeatedUnits(_ pattern: Units, length: Int) -> Units { pattern.repeated(to:length) }

let uriFunctions = ["encodeURI","encodeURIComponent","decodeURI","decodeURIComponent","escape","unescape"]
private let hexAlphabet = Units("0123456789ABCDEF".utf16)
private let unescapedURI = Set("-_.!~*'()".utf16)
private let unescapedLegacy = Set("@*_+-./".utf16)
private let reservedURI = Set(";/:@&=+$,#?".utf16)

func hexDigit(_ c: UInt16) -> UInt16? {
    switch c {
    case 48...57: c - 48
    case 65...70: c - 55
    case 97...102: c - 87
    default: nil
    }
}

private func decodePercentEscapes(_ text: Units, preserveReserved: Bool) throws -> Units {
    let limit = 4_194_304
    guard let first = text.firstIndex(of:37) else {
        guard text.count <= limit else { throw Problem.limit("URI size") }
        return text
    }
    guard first <= limit else { throw Problem.limit("URI size") }
    var output = Units(text[..<first])
    output.reserveCapacity(min(limit,first + (text.count - first) / 3))
    var cursor = first
    func byte(at i: Int) throws -> UInt16 {
        guard i + 2 < text.count, text[i] == 37, let high = hexDigit(text[i+1]), let low = hexDigit(text[i+2]) else {
            throw Problem.js("URIError")
        }
        return high << 4 | low
    }
    while cursor < text.count {
        if text[cursor] == 37 {
            let lead = try byte(at:cursor)
            if lead < 128 {
                if preserveReserved && reservedURI.contains(lead) { output.append(contentsOf:text[cursor..<cursor+3]) }
                else { output.append(lead) }
                cursor += 3
            } else {
                let length: Int
                switch lead {
                case 0xc2...0xdf: length = 2
                case 0xe0...0xef: length = 3
                case 0xf0...0xf4: length = 4
                default: throw Problem.js("URIError")
                }
                var scalar = UInt32(lead) & (0x7f >> length)
                cursor += 3
                for _ in 1..<length {
                    let next = try byte(at:cursor)
                    guard (128...191).contains(next) else { throw Problem.js("URIError") }
                    scalar = (scalar << 6) | UInt32(next & 63)
                    cursor += 3
                }
                guard (length != 3 || scalar >= 0x800), (length != 4 || scalar >= 0x10000),
                      !(0xd800...0xdfff).contains(scalar), scalar <= 0x10ffff else { throw Problem.js("URIError") }
                if scalar <= 0xffff { output.append(UInt16(scalar)) }
                else {
                    let pair = scalar - 0x10000
                    output.append(UInt16(0xd800 + (pair >> 10)))
                    output.append(UInt16(0xdc00 + (pair & 1023)))
                }
            }
        } else {
            output.append(text[cursor])
            cursor += 1
        }
        guard output.count <= limit else { throw Problem.limit("URI size") }
    }
    return output
}

func uriTransform(_ method: String, _ text: Units) throws -> Units {
    if method == "decodeURI" || method == "decodeURIComponent" {
        return try decodePercentEscapes(text,preserveReserved:method == "decodeURI")
    }
    let legacy = method == "escape" || method == "unescape"
    let encoding = method.hasPrefix("encode") || method == "escape"
    let whole = method.hasSuffix("URI")
    let allowed = legacy ? unescapedLegacy : unescapedURI
    var out: Units = [], i = 0
    func percent(_ n: UInt16) { out += [37,hexAlphabet[Int(n >> 4)],hexAlphabet[Int(n & 15)]] }
    func readHex(_ start: Int, _ count: Int) -> UInt16? {
        guard start + count <= text.count else { return nil }
        var n: UInt16 = 0
        for c in text[start..<start+count] { guard let digit = hexDigit(c) else { return nil }; n = n * 16 + digit }
        return n
    }
    while i < text.count {
        let c = text[i]
        if encoding {
            if (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || allowed.contains(c) || whole && reservedURI.contains(c) { out.append(c) }
            else if legacy {
                if c < 256 { percent(c) }
                else { out += [37,117,hexAlphabet[Int(c >> 12)],hexAlphabet[Int(c >> 8 & 15)],hexAlphabet[Int(c >> 4 & 15)],hexAlphabet[Int(c & 15)]] }
            } else {
                let length = (0xd800...0xdbff).contains(c) ? 2 : 1
                guard i + length <= text.count else { throw Problem.js("URIError") }
                let input = text[i..<i+length], s = String(decoding: input, as: UTF16.self)
                guard s.utf16.elementsEqual(input) else { throw Problem.js("URIError") }
                for byte in s.utf8 { percent(UInt16(byte)) }
                i += length - 1
            }
        } else if c != 37 { out.append(c) }
        else if i + 1 < text.count, text[i+1] == 117, let n = readHex(i+2, 4) { out.append(n); i += 5 }
        else if let n = readHex(i+1, 2) { out.append(n); i += 2 }
        else { out.append(c) }
        i += 1
        guard out.count <= 4_194_304 else { throw Problem.limit("URI size") }
    }
    return out
}

private let htmlTags = ["anchor":"a","big":"big","blink":"blink","bold":"b","fixed":"tt","fontcolor":"font","fontsize":"font","italics":"i","link":"a","small":"small","strike":"strike","sub":"sub","sup":"sup"]
private let htmlAttributes = ["anchor":"name","fontcolor":"color","fontsize":"size","link":"href"]
let extraStrings = ["codePointAt","isWellFormed","toWellFormed","lastIndexOf","padStart","padEnd","normalize","toLowerCase","toUpperCase","toLocaleLowerCase","toLocaleUpperCase","localeCompare","substr"] + htmlTags.keys.sorted()
let extraStringBuiltins = Dictionary(uniqueKeysWithValues: extraStrings.map { ("String.prototype." + $0, $0) })

extension JavaScriptRealm {
    func installTextOperations() {
        for name in uriFunctions { heap[global].hidden(name, builtin(name)) }
        guard let p = prototypes["String"], let ctor = objectID(builtin("String")) else { return }
        for name in extraStrings { heap[p].hidden(name, builtin("String.prototype." + name)) }
        heap[p].hidden("trimLeft", builtin("String.prototype.trimStart"))
        heap[p].hidden("trimRight", builtin("String.prototype.trimEnd"))
        heap[ctor].hidden("raw", builtin("String.raw"))
    }

    func rawString(_ args: [Value]) throws -> Value {
        let argument = args.first ?? .undefined
        guard !argument.same(.null), !argument.same(.undefined) else { throw typeError("String.raw requires template not be null or undefined") }
        let site = try requireObject(argument)
        let rawValue = try property(site, Units("raw".utf16))
        guard !rawValue.same(.null), !rawValue.same(.undefined) else {
            throw typeError("String.raw requires template.raw not be null or undefined")
        }
        let raw = try requireObject(rawValue), count = try lengthOf(raw)
        var out: Units = []
        for i in 0..<count {
            if i > 0 && i < args.count { out += try textValue(args[i]) }
            out += try textValue(property(raw, Units(String(i).utf16)))
            guard out.count <= 4_194_304 else { throw Problem.limit("raw string size") }
        }
        return .string(out)
    }

    func extraString(_ name: String, _ text: Units, _ args: [Value]) throws -> Value {
        let a = args.first ?? .undefined, b = args.dropFirst().first ?? .undefined
        let n = text.count
        if let tag = htmlTags[name] {
            var open = Units(("<" + tag).utf16)
            if let attr = htmlAttributes[name] {
                open += (" " + attr + "=\"").utf16
                for c in try textValue(a) {
                    if c == 34 { open += "&quot;".utf16 } else { open.append(c) }
                }
                open.append(34)
            }
            return .string(open + [62] + text + Units(("</" + tag + ">").utf16))
        }
        switch name {
        case "padStart", "padEnd":
            let length = try toLength(a)
            guard length > n else { return .string(text) }
            let pad = try b.same(.undefined) ? [32] : textValue(b)
            if pad.isEmpty { return .string(text) }
            if length > Int(Int32.max) { throw GuestThrow(value:newError("RangeError",message:Units("Out of memory".utf16))) }
            let fill = repeatedUnits(pad, length:length-n)
            return .string(name == "padStart" ? fill + text : text + fill)
        case "lastIndexOf":
            let needle = try textValue(a), position = try numberValue(b)
            let start = Int(min(Double(n), max(0, position.isNaN ? Double(n) : position.rounded(.towardZero))))
            if needle.isEmpty { return .number(Double(start)) }
            guard n >= needle.count else { return .number(-1) }
            for i in (0...min(n - needle.count, start)).reversed() where text[i...].starts(with: needle) { return .number(Double(i)) }
            return .number(-1)
        case "codePointAt", "substr":
            let index = try numberValue(a).rounded(.towardZero)
            let pos = index.isNaN ? 0 : index
            if name == "substr" {
                let i = Int(min(Double(n), max(0, pos < 0 ? Double(n) + pos : pos)))
                let length = try b.same(.undefined) ? Double(n) : numberValue(b).rounded(.towardZero)
                let count = Int(min(Double(n-i), max(0, length.isNaN ? 0 : length)))
                return .string(Units(text[i..<i+count]))
            }
            guard pos >= 0 && pos < Double(n) else { return .undefined }
            let i = Int(pos), c = Int(text[i])
            if (0xd800...0xdbff).contains(c), i+1 < n, (0xdc00...0xdfff).contains(text[i+1]) {
                return .number(Double(65536 + (c - 0xd800) * 1024 + Int(text[i+1]) - 0xdc00))
            }
            return .number(Double(c))
        case "localeCompare":
            let other = try textValue(a)
            let collator = try intlService(.collator, name:"Intl.Collator", receiver:.undefined, args:Array(args.dropFirst()), construct:true)
            guard let id = objectID(collator), let service = heap[id].intlService else { throw InterpreterFault.invalidProgram }
            return .number(Double(HostText.collate(text, other, service)))
        default: break
        }
        var form = "NFC", locale: String?
        if name == "normalize" && !a.same(.undefined) {
            form = String(decoding: try textValue(a), as: UTF16.self)
            guard ["NFC","NFD","NFKC","NFKD"].contains(form) else { throw rangeError("argument does not match any normalization form") }
        }
        if name.hasPrefix("toLocale") {
            locale = try localeList(a).first?.identifier ?? shellPreferredLocale?.identifier
        }
        // Transform valid scalar runs independently, preserving isolated UTF-16 surrogates.
        var out: Units = [], start = 0, i = 0
        func flush(_ end: Int) {
            guard start < end else { return }
            if name == "isWellFormed" { return }
            if name == "toWellFormed" { out += text[start..<end]; return }
            let s = String(decoding: text[start..<end], as: UTF16.self)
            out += HostText.convert(s, method: name, form: form, locale: locale).utf16
        }
        while i < n {
            let c = text[i]
            if (0xd800...0xdbff).contains(c), i+1 < n, (0xdc00...0xdfff).contains(text[i+1]) { i += 2; continue }
            if (0xd800...0xdfff).contains(c) {
                if name == "isWellFormed" { return .bool(false) }
                flush(i); out.append(name == "toWellFormed" ? 0xfffd : c); start = i+1
            }
            i += 1
        }
        if name == "isWellFormed" { return .bool(true) }
        flush(n); return .string(out)
    }
}

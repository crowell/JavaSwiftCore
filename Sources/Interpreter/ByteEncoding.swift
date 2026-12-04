private let hexAlphabet = Units("0123456789abcdef".utf16)

private let base64Alphabet = Units("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf16)
private let base64URLAlphabet = Units("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf16)

private func encodeBase64<Bytes: Sequence>(_ bytes: Bytes, alphabet: Units, omitPadding: Bool) -> Units where Bytes.Element == UInt8 {
    var out: Units = []
    var word = 0, bits = 0
    for b in bytes {
        word = (word<<8) | Int(b); bits += 8
        while bits >= 6 { bits -= 6; out.append(alphabet[(word>>bits)&63]) }
        word &= (1<<bits)-1
    }
    if bits != 0 { out.append(alphabet[(word<<(6-bits))&63]) }
    if !omitPadding { while out.count%4 != 0 { out.append(61) } }
    return out
}

private func decodeBase64(_ input: Units, alphabet: Units, mode: String, limit: Int, append: (UInt8) throws -> Void) throws -> Int {
    var written = 0, read = 0
    let values = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($0.element,$0.offset) })
    var i = 0
    func space(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 10 || c == 12 || c == 13 }
    while true {
        var word = 0, digits = 0, pad = 0
        while i < input.count && digits+pad < 4 {
            let c = input[i]; i += 1
            if space(c) { continue }
            if c == 61 && digits >= 2 { pad += 1 }
            else if pad == 0, let d = values[c] { digits += 1; word = word<<6 | d }
            else { throw Problem.js("SyntaxError") }
        }
        if pad != 0 {
            while i < input.count && space(input[i]) { i += 1 }
            guard i == input.count else { throw Problem.js("SyntaxError") }
        }
        if digits == 0 { read = i; break }
        if digits+pad != 4 {
            if mode == "stop-before-partial" { break }
            if mode == "strict" || digits == 1 || pad != 0 { throw Problem.js("SyntaxError") }
        }
        let count = digits-1, unused = digits*6 - count*8
        if mode == "strict" && word & ((1<<unused)-1) != 0 { throw Problem.js("SyntaxError") }
        if written+count > limit { break }
        for j in 0..<count { try append(UInt8(truncatingIfNeeded:word>>(unused+8*(count-1-j)))) }
        written += count
        read = i
        if i == input.count { break }
    }
    return read
}

extension JavaScriptRealm {
    func shellBase64(_ name: String, _ args: [Value]) throws -> Value {
        func error(_ reason: String) -> GuestThrow {
            GuestThrow(value:newError("Error", message:Units("\(reason) for \(name).".utf16)))
        }
        guard let value = args.first else { throw error("Missing input") }
        let input = try textValue(value)
        if name == "btoa" {
            guard input.allSatisfy({ $0 <= 255 }) else { throw error("Invalid character in argument") }
            let encoded = encodeBase64(input.lazy.map { UInt8(truncatingIfNeeded:$0) }, alphabet:base64Alphabet, omitPadding:false)
            return .string(encoded)
        }
        var out: Units = []
        do {
            _ = try decodeBase64(input, alphabet:base64Alphabet, mode:"loose", limit:input.count) { out.append(UInt16($0)) }
        } catch Problem.js("SyntaxError", nil) { throw error("Invalid character in argument") }
        return .string(out)
    }

    private func encodeView(_ view: BinaryView, base64: Bool, alphabet: Units, omitPadding: Bool) throws -> Units {
        let length = view.length
        let leftover = length % 3
        let trailing = leftover == 0 ? 0 : omitPadding ? leftover+1 : 4
        let encodedLength = base64 ? (length/3)*4+trailing : length*2
        guard encodedLength <= Int(Int32.max) else { throw rangeError("Out of memory") }
        let range = view.offset..<view.offset+length
        let chunks: [PagedBytes.Chunk]
        if let resident = view.store.residentChunks(in:range) { chunks = resident.sorted { $0.0 < $1.0 } }
        else { chunks = try [(0,view.store.bytes(in:range)[...])] }
        var result = Units()
        var pending: [UInt8] = []
        func add(_ bytes: ArraySlice<UInt8>) {
            if !base64 {
                var digits = Units()
                for byte in bytes {
                    digits.append(hexAlphabet[Int(byte >> 4)])
                    digits.append(hexAlphabet[Int(byte & 15)])
                }
                result += digits
                return
            }
            var remaining = bytes
            if !pending.isEmpty {
                let count = min(3-pending.count,remaining.count)
                pending.append(contentsOf:remaining.prefix(count))
                remaining = remaining.dropFirst(count)
                if pending.count == 3 {
                    result += encodeBase64(pending,alphabet:alphabet,omitPadding:true)
                    pending.removeAll(keepingCapacity:true)
                }
            }
            let count = remaining.count - remaining.count%3
            result += encodeBase64(remaining.prefix(count),alphabet:alphabet,omitPadding:true)
            pending.append(contentsOf:remaining.dropFirst(count))
        }
        func addZeros(_ count: Int) {
            if !base64 { result += Units(repeating:48,count:count*2); return }
            var remaining = count
            if !pending.isEmpty {
                let padding = min(3-pending.count,remaining)
                add(Array(repeating:0,count:padding)[...])
                remaining -= padding
            }
            result += Units(repeating:alphabet[0],count:(remaining/3)*4)
            pending.append(contentsOf:repeatElement(0,count:remaining%3))
        }
        var next = 0
        for (offset,bytes) in chunks {
            addZeros(offset-next)
            var i = bytes.startIndex
            while i < bytes.endIndex {
                try pollNativeTraversal()
                let end = min(bytes.endIndex,i+16_384)
                add(bytes[i..<end])
                i = end
            }
            next = offset+bytes.count
        }
        addZeros(length-next)
        if !pending.isEmpty { result += encodeBase64(pending,alphabet:alphabet,omitPadding:omitPadding) }
        return result
    }

    func byteEncoding(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let a = args.first ?? .undefined
        let creating = name.hasPrefix("Uint8Array.from")
        let encoding = name.contains(".to")
        let base64 = name.hasSuffix("Base64")
        let view = creating ? nil : objectID(receiver).flatMap { heap[$0].view }
        if !creating && view?.kind != .uint8 { throw Problem.js("TypeError") }
        let input: Units
        if encoding { input = [] }
        else if case .string(let s) = a { input = s }
        else { throw Problem.js("TypeError") }
        let options = encoding ? a : args.count > 1 ? args[1] : .undefined
        var url = false, omit = false, mode = "loose"
        if base64 && !options.same(.undefined) {
            guard objectID(options) != nil else { throw Problem.js("TypeError") }
            let alphabet = try property(options,Units("alphabet".utf16))
            if !alphabet.same(.undefined) {
                guard alphabet.same(.string(Units("base64".utf16))) || alphabet.same(.string(Units("base64url".utf16))) else { throw Problem.js("TypeError") }
                url = alphabet.same(.string(Units("base64url".utf16)))
            }
            if encoding { omit = try property(options,Units("omitPadding".utf16)).booleanValue(in:self) }
            else {
                let v = try property(options,Units("lastChunkHandling".utf16))
                if !v.same(.undefined) {
                    guard case .string(let text) = v, ["loose","strict","stop-before-partial"].contains(String(decoding:text,as:UTF16.self)) else { throw Problem.js("TypeError") }
                    mode = String(decoding:text,as:UTF16.self)
                }
            }
        }
        if let view, view.byteCount == nil { throw Problem.js("TypeError") }
        let chars = url ? base64URLAlphabet : base64Alphabet
        if encoding, let view {
            return try .string(encodeView(view,base64:base64,alphabet:chars,omitPadding:omit))
        }
        let limit = view?.length ?? 1_048_576
        var output: [UInt8] = [], written = 0, read = 0
        func put(_ byte: UInt8) throws {
            if let view { try view.store.write(UInt64(byte), at:view.offset+written, width:1, little:true) } else { output.append(byte) }
            written += 1
        }
        if !base64 {
            guard input.count % 2 == 0 else { throw Problem.js("SyntaxError") }
            func hex(_ x: UInt16) throws -> UInt8 {
                if (48...57).contains(x) { return UInt8(x-48) }
                if (65...70).contains(x) { return UInt8(x-55) }
                if (97...102).contains(x) { return UInt8(x-87) }
                throw Problem.js("SyntaxError")
            }
            while written < limit && read < input.count { try put(hex(input[read])<<4 | hex(input[read+1])); read += 2 }
        } else {
            read = try decodeBase64(input, alphabet:chars, mode:mode, limit:limit, append:put)
        }
        if creating {
            if read < input.count && written == limit { throw Problem.limit("decoded byte length") }
            let obj = try newTyped(.uint8,count:written)
            let view = try validView(obj)
            try view.store.replace(0..<output.count, with:output)
            return obj
        }
        var result = HeapObject(prototype:prototypes["Object"])
        result.set(Units("read".utf16),.number(Double(read)))
        result.set(Units("written".utf16),.number(Double(written)))
        return allocate(result)
    }
}

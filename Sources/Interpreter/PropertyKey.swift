enum JSSymbol: Hashable {
    case local(Int, Units?)
    case registered(Units)
    case wellKnown(String)

    var description: Units? {
        switch self {
        case .local(_, let d): d
        case .registered(let key): key
        case .wellKnown(let name): Units(("Symbol." + name).utf16)
        }
    }

    var descriptiveString: Units { Units("Symbol(".utf16) + (description ?? []) + [41] }
}

enum PropertyKey: Hashable {
    case string(Units), symbol(JSSymbol)

    var value: Value {
        switch self { case .string(let s): .string(s); case .symbol(let s): .symbol(s) }
    }

    var diagnosticName: String {
        switch self {
        case .string(let name): String(decoding:name,as:UTF16.self)
        case .symbol(let s): String(decoding:s.description ?? [],as:UTF16.self)
        }
    }

    var functionName: Units {
        switch self {
        case .string(let text): text
        case .symbol(let s): s.description.map { [91] + $0 + [93] } ?? []
        }
    }
}

extension Dictionary where Key == PropertyKey {
    subscript(_ name: Units) -> Value? {
        get { self[.string(name)] }
        set { self[.string(name)] = newValue }
    }
    subscript(_ name: String) -> Value? {
        get { self[.string(Units(name.utf16))] }
        set { self[.string(Units(name.utf16))] = newValue }
    }
}

extension Set where Element == PropertyKey {
    func contains(_ name: Units) -> Bool { contains(.string(name)) }
    mutating func insert(_ name: Units) { insert(.string(name)) }
}

func arrayIndex(_ key: PropertyKey) -> UInt32? {
    guard case .string(let s) = key else { return nil }
    return arrayIndex(s)
}

extension JavaScriptRealm {
    func propertyKey(_ value: Value) throws -> PropertyKey {
        switch value {
        case .string(let name): return .string(name)
        case .symbol(let symbol): return .symbol(symbol)
        case .number(let n):
            if let index = UInt32(exactly:n) { return indexedKey(Int(index)) }
        default: break
        }
        let key = try primitive(value, preferString: true)
        if case .symbol(let s) = key { return .symbol(s) }
        return try .string(key.text())
    }
}

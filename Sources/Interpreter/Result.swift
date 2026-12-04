public struct ScriptResult: Encodable {
    public static var sourceTooLarge: Self { Self(kind: "limit", detail: "source exceeds 512 KiB") }

    public let kind: String
    public let name: String?
    public let detail: String?
    let value: WireValue?
    let objects: [WireObject]?

    init(kind: String, name: String? = nil, detail: String? = nil,
         value: WireValue? = nil, objects: [WireObject]? = nil) {
        self.kind = kind
        self.name = name
        self.detail = detail
        self.value = value
        self.objects = objects
    }
}

enum WireValue: Encodable {
    case atom(String), bool(Bool), number(String), bigint(String), string(Units), ref(Int), builtin(String)

    case symbol(String, Int?, Units?)

    func encode(to encoder: any Encoder) throws {
        var array = encoder.unkeyedContainer()
        switch self {
        case .atom(let tag): try array.encode(tag)
        case .bool(let b): try array.encode("boolean"); try array.encode(b)
        case .number(let n): try array.encode("number"); try array.encode(n)
        case .bigint(let n): try array.encode("bigint"); try array.encode(n)
        case .string(let s): try array.encode("string"); try array.encode(s)
        case .symbol(let kind, let id, let desc):
            try array.encode("symbol"); try array.encode(kind); try array.encode(id); try array.encode(desc)
        case .ref(let id): try array.encode("ref"); try array.encode(id)
        case .builtin(let name): try array.encode("builtin"); try array.encode(name)
        }
    }
}

struct WireProperty: Encodable {
    var key: Units?
    var symbolKey: WireValue?
    let value: WireValue
}

struct WireObject: Encodable {
    let tag: String
    let properties: [WireProperty]
    var dateValue: WireValue?
    var entries: [[WireValue]]?
    var source: Units?
    var flags: Units?
    var buffer: WireValue?
    var byteOffset: Int?
    var byteLength: Int?
    var bytes: [UInt8]?
    var maximum: Int?
    var detached: Bool?
}

// Assign wire IDs in breadth-first order. Shared children and cycles stay visible,
// and serializing a deep object graph does not consume the native call stack.
func snapshot(_ kind: String, _ root: Value, _ heap: HeapStorage, errorName: String? = nil) throws -> ScriptResult {
    var ids: [Int: Int] = [:]
    var queue: [Int] = []
    var symbolIDs: [Int: Int] = [:]
    func encode(_ value: Value) -> WireValue {
        switch value {
        case .undefined: return .atom("undefined")
        case .null: return .atom("null")
        case .bool(let b): return .bool(b)
        case .string(let s): return .string(s)
        case .bigint(let n): return .bigint(n.string())
        case .number(let n):
            if n.isNaN { return .number("NaN") }
            let digits = String(n.bitPattern, radix: 16)
            return .number(String(repeating: "0", count: 16 - digits.count) + digits)
        case .constructor(let name,_): return .builtin(name)
        case .symbol(let symbol):
            switch symbol {
            case .local(let id, let desc):
                let wire = symbolIDs[id] ?? symbolIDs.count
                symbolIDs[id] = wire
                return .symbol("local", wire, desc)
            case .registered(let key): return .symbol("registered", nil, key)
            case .wellKnown(let name): return .symbol("wellKnown", nil, Units(name.utf16))
            }
        case .object(let id):
            if let existing = ids[id] { return .ref(existing) }
            let next = queue.count
            ids[id] = next
            queue.append(id)
            return .ref(next)
        }
    }
    let value = encode(root)
    var objects: [WireObject] = []
    while objects.count < queue.count {
        let object = heap[queue[objects.count]]
        var properties: [WireProperty] = []
        for key in try object.ownKeys {
            if object.errorClass != nil, case .string(let units) = key,
               ["stack", "line", "column", "sourceURL"].contains(String(decoding:units, as:UTF16.self)) { continue }
            guard let v = object.ownValue(key) else { throw InterpreterFault.invalidProgram }
            switch key {
            case .string(let s): properties.append(WireProperty(key: s, value: encode(v)))
            case .symbol(let s): properties.append(WireProperty(symbolKey: encode(.symbol(s)), value: encode(v)))
            }
        }
        let tag = object.errorClass ?? (object.arrayLength != nil ? "Array" : object.prototype == nil ? "NullPrototype" : "Object")
        var record = WireObject(tag: tag, properties: properties)
        if let time = object.dateValue {
            record = WireObject(tag: "Date", properties: properties, dateValue: encode(.number(time)))
        } else if let store = object.collection, !store.kind.weakKeys {
            var index = 0, entries: [[WireValue]] = []
            while let entry = store.next(&index) {
                let key = encode(entry.key)
                entries.append(store.kind.keyed ? [key, encode(entry.value)] : [key])
            }
            record = WireObject(tag: store.kind.rawValue, properties: properties, entries: entries)
        } else if let re = object.regexp {
            record = WireObject(tag: "RegExp", properties: properties, source: rxEscapedSource(re.pattern), flags: re.flags.units)
        } else if let store = object.byteStore {
            record = WireObject(tag: store.shared ? "SharedArrayBuffer" : "ArrayBuffer", properties: properties)
            record.bytes = try store.bytes(in: 0..<store.count)
            record.maximum = store.maximum.map { store.detached ? 0 : $0 }
            record.detached = store.detached
        } else if let view = object.view {
            record = WireObject(tag: view.kind?.constructor ?? "DataView", properties: properties)
            record.buffer = encode(.object(view.buffer))
            if view.byteCount != nil || view.kind != nil {
                record.byteOffset = view.byteCount == nil ? 0 : view.offset
                record.byteLength = view.byteCount ?? 0
            }
        }
        objects.append(record)
    }
    return ScriptResult(kind: kind, name: errorName, value: value, objects: objects)
}

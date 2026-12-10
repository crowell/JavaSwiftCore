enum Value {
    // Common payloads fit in one machine word. Larger immutable payloads
    // share Swift-owned storage when copied between the heap and frames.
    case undefined, null, bool(Bool), number(Double), object(Int)
    indirect case bigint(BigInteger), string(Units), symbol(JSSymbol), constructor(String, Int)

    func masqueradesAsUndefined(in realm: JavaScriptRealm) -> Bool {
        guard case .object(let id) = self else { return false }
        return realm.heap.read(id) { $0.masqueradesAsUndefined && $0.realmID == realm.activeRealm }
    }

    func booleanValue(in realm: JavaScriptRealm) -> Bool {
        truthy && !masqueradesAsUndefined(in:realm)
    }

    var truthy: Bool {
        switch self {
        case .undefined, .null: false
        case .bool(let value): value
        case .number(let value): value != 0 && !value.isNaN
        case .bigint(let n): !n.isZero
        case .string(let units): !units.isEmpty
        case .object, .constructor, .symbol: true
        }
    }

    var typeName: String {
        switch self {
        case .undefined: "undefined"
        case .null, .object: "object"
        case .bool: "boolean"
        case .number: "number"
        case .bigint: "bigint"
        case .string: "string"
        case .symbol: "symbol"
        case .constructor: "function"
        }
    }

    func same(_ other: Value) -> Bool {
        switch (self, other) {
        case (.undefined, .undefined), (.null, .null): true
        case (.bool(let a), .bool(let b)): a == b
        case (.number(let a), .number(let b)): a == b
        case (.bigint(let a), .bigint(let b)): a == b
        case (.string(let a), .string(let b)): a == b
        case (.symbol(let a), .symbol(let b)): a == b
        case (.object(let a), .object(let b)): a == b
        case (.constructor(let a,let ar), .constructor(let b,let br)): a == b && ar == br
        default: false
        }
    }

    func text() throws -> Units {
        switch self {
        case .undefined: Units("undefined".utf16)
        case .null: Units("null".utf16)
        case .bool(let b): Units((b ? "true" : "false").utf16)
        case .number(let n): Units(numberText(n).utf16)
        case .bigint(let n): Units(n.string().utf16)
        case .symbol: throw Problem.js("TypeError")
        case .string(let units): units
        case .object, .constructor: throw Problem.unsupported("object-to-primitive conversion")
        }
    }

    func numeric() throws -> Double {
        switch self {
        case .undefined: return .nan
        case .null: return 0
        case .bool(let b): return b ? 1 : 0
        case .number(let n): return n
        case .bigint, .symbol: throw Problem.js("TypeError")
        case .object, .constructor: throw Problem.unsupported("object-to-primitive conversion")
        case .string(let s): return stringToNumber(s)
        }
    }
}

// Swift supplies the shortest round-tripping digits. ECMAScript chooses decimal
// or scientific notation at different exponents and spells negative zero as "0".
func numberText(_ n: Double) -> String {
    if n.isNaN { return "NaN" }
    if n == .infinity { return "Infinity" }
    if n == -.infinity { return "-Infinity" }
    if n == 0 { return "0" }
    if abs(n) <= 9_007_199_254_740_991, let integer = Int(exactly:n) { return String(integer) }
    let parts = String(abs(n)).split(separator: "e")
    let fraction = parts[0].split(separator: ".")
    var digits = Array(fraction.joined())
    var point = fraction[0].count + (parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
    while digits.first == "0" { digits.removeFirst(); point -= 1 }
    while digits.last == "0" { digits.removeLast() }
    let sign = n < 0 ? "-" : ""
    let body: String
    if point > 0 && point <= 21 {
        if point >= digits.count {
            body = String(digits) + String(repeating: "0", count: point - digits.count)
        } else {
            body = String(digits[..<point]) + "." + String(digits[point...])
        }
    } else if point <= 0 && point > -6 {
        body = "0." + String(repeating: "0", count: -point) + String(digits)
    } else {
        let mantissa = String(digits.prefix(1)) + (digits.count > 1 ? "." + String(digits.dropFirst()) : "")
        body = mantissa + "e" + (point - 1 >= 0 ? "+" : "") + String(point - 1)
    }
    return sign + body
}

func binary(_ op: String, _ lhs: Value, _ rhs: Value, stringLimit: Int = 4_194_304) throws -> Value {
    if op == "===" || op == "!==" { return .bool(lhs.same(rhs) == (op == "===")) }
    if case .bigint(let a) = lhs {
        if let result = try compareBigInt(a, rhs, op: op, reversed: false) { return result }
        if case .bigint(let b) = rhs { return try a.operate(op, b) }
    } else if case .bigint(let b) = rhs, let result = try compareBigInt(b, lhs, op: op, reversed: true) {
        return result
    }
    switch op {
    case "==", "!=":
        let equal: Bool
        switch (lhs, rhs) {
        case (.undefined, .null), (.null, .undefined): equal = true
        case (.number, .string), (.string, .number): equal = try lhs.numeric() == rhs.numeric()
        case (.bool, _): return try binary(op, .number(lhs.numeric()), rhs)
        case (_, .bool): return try binary(op, lhs, .number(rhs.numeric()))
        case (.object, .string), (.object, .number), (.string, .object), (.number, .object):
            throw Problem.unsupported("object-to-primitive conversion")
        default: equal = lhs.same(rhs)
        }
        return .bool(op == "==" ? equal : !equal)
    case "&", "|", "^", "<<", ">>", ">>>":
        let a = try uint32(lhs.numeric()), b = try uint32(rhs.numeric())
        let bits: UInt32
        switch op {
        case "&": bits = a & b
        case "|": bits = a | b
        case "^": bits = a ^ b
        case "<<": bits = a << (b & 31)
        case ">>": bits = UInt32(bitPattern: Int32(bitPattern: a) >> (b & 31))
        default: return .number(Double(a >> (b & 31)))
        }
        return .number(Double(Int32(bitPattern: bits)))
    case "+":
        if case .string = lhs { return try concatenate(lhs, rhs, limit:stringLimit) }
        if case .string = rhs { return try concatenate(lhs, rhs, limit:stringLimit) }
        return try .number(lhs.numeric() + rhs.numeric())
    case "-": return try .number(lhs.numeric() - rhs.numeric())
    case "*": return try .number(lhs.numeric() * rhs.numeric())
    case "/": return try .number(lhs.numeric() / rhs.numeric())
    case "**": return try .number(numberPower(lhs.numeric(), rhs.numeric()))
    case "%": return try .number(lhs.numeric().truncatingRemainder(dividingBy: rhs.numeric()))
    case "<", "<=", ">", ">=":
        if case .string(let a) = lhs, case .string(let b) = rhs {
            switch op {
            case "<": return .bool(a.lexicographicallyPrecedes(b))
            case ">": return .bool(b.lexicographicallyPrecedes(a))
            case "<=": return .bool(!b.lexicographicallyPrecedes(a))
            default: return .bool(!a.lexicographicallyPrecedes(b))
            }
        }
        let a = try lhs.numeric(), b = try rhs.numeric()
        switch op {
        case "<": return .bool(a < b)
        case ">": return .bool(a > b)
        case "<=": return .bool(a <= b)
        default: return .bool(a >= b)
        }
    default: throw InterpreterFault.invalidProgram
    }
}

private func concatenate(_ lhs: Value, _ rhs: Value, limit: Int) throws -> Value {
    let a = try lhs.text(), b = try rhs.text()
    guard a.count <= Int(Int32.max) - b.count else { throw Problem.js("RangeError") }
    return .string(a + b)
}

// Ordinary own keys enumerate array indices numerically, then other strings in creation order.
func arrayIndex(_ units: Units) -> UInt32? {
    guard !units.isEmpty, units.count <= 10, units.count == 1 || units[0] != 48 else { return nil }
    var index: UInt64 = 0
    for c in units {
        guard (48...57).contains(c) else { return nil }
        index = index * 10 + UInt64(c - 48)
    }
    return index < UInt64(UInt32.max) ? UInt32(index) : nil
}

final class Closure {
    var linkedNumeric: NumericFunction.Linked?
    var numericLinkDelay = 1
    var dateGuards: LocalDateFunction.Guards?
    var lastScalarInput: ScalarArguments?
    var scalarResult: (input: ScalarArguments, value: Value, cost: Int, reads: ScalarReads)?
    let function: FunctionCode
    let environment: ScopeHandle
    let variableEnvironment: ScopeHandle
    let lexicalThis: CallBinding
    init(function: FunctionCode, environment: ScopeHandle, variableEnvironment: ScopeHandle, lexicalThis: CallBinding) {
        self.function = function
        self.environment = environment
        self.variableEnvironment = variableEnvironment
        self.lexicalThis = lexicalThis
    }
}

struct Accessor {
    var getter = Value.undefined
    var setter = Value.undefined
    // WebKit custom values expose a data descriptor. Their host hooks run on
    // the property holder, whereas ordinary accessors run on the receiver.
    var isHostValue = false
}

struct BoundFunction {
    let target: Value
    let receiver: Value
    let arguments: [Value]
}

final class NativeClosure {
    let body: (JavaScriptRealm, Value, [Value]) throws -> Value
    let capturedValues: [Value]?
    let capturedRoots: ((HeapTrace) -> Void)?

    init(_ body: @escaping (JavaScriptRealm, Value, [Value]) throws -> Value, capturedValues: [Value]?,
         capturedRoots: ((HeapTrace) -> Void)?) {
        self.body = body
        self.capturedValues = capturedValues
        self.capturedRoots = capturedRoots
    }
}

// Browser collection indices are enumerable own properties supplied by WebCore.
// The callbacks retain native state. Guest object references are traced in the heap.
final class HostIndexedProperties {
    let length: () -> UInt32
    let item: (UInt32) -> Value?
    init(length: @escaping () -> UInt32, item: @escaping (UInt32) -> Value?) {
        self.length = length
        self.item = item
    }

    func contains(_ key: PropertyKey) -> Bool {
        arrayIndex(key).map { $0 < length() } ?? false
    }
}

typealias RegExpPropertyWatch = (keys: Set<PropertyKey>, changes: MutationWatch, watchesParent: Bool)

// These internal slots belong to particular host objects and built-ins.
// Ordinary objects need only an optional pointer to them.
struct SpecializedObjectSlots {
    var indexedHost: HostIndexedProperties?
    var virtualGetter: (key: PropertyKey, getter: Value)?
    var childNodeList: Value?
    var shadowRealmID: Int?
    var remoteFunctionName: Units?
    var segments: TextSegments?
    var segmentCursor: Int?
    var intlService: IntlService?
    var locale: LocaleIdentifier?
    var moduleBindings: [Units: ModuleBinding]?
    var deferredModule: ModuleID?
    var rawJSON: Units?
    var iteratorHelper: IteratorHelper?
    var wrappedIterator: Iteration?
    var finalizationRegistry: FinalizationRegistryRecord?
    var weakTarget: Value?
    var disposable: DisposalStack?
    var temporal: TemporalRecord?
    var collectionIterator: CollectionIterator?
    var regExpPropertyWatches: [RegExpPropertyWatch]?
    var regexIterator: RXIterator?
    var wasmTagIdentity: Int?
    var wasmTagModule: WasmModuleData?
    var wasmTag: [WasmType]?
    var wasmException: WasmException?
    var wasmModule: WasmModuleData?
    var wasmAggregate: WasmAggregate?
    var wasmInstance: WasmInstance?
    var wasmFunction: WasmFunctionAddress?
    var wasmMemory: WasmMemory?
    var wasmTable: WasmTable?
    var wasmGlobal: WasmGlobal?
    var builtinPrivateFields: [Units:Value]?
    var shellHiddenValue: Value?
    var bound: BoundFunction?
}

final class ObjectSlotStorage<Slots> {
    fileprivate var slots: Slots
    fileprivate init(_ slots: Slots) { self.slots = slots }

    fileprivate static func write<T>(_ value: T?, to storage: inout ObjectSlotStorage?,
                                     slot: WritableKeyPath<Slots,T?>, empty: @autoclosure () -> Slots) {
        if storage == nil {
            guard value != nil else { return }
            storage = ObjectSlotStorage(empty())
        } else if !isKnownUniquelyReferenced(&storage) {
            storage = ObjectSlotStorage(storage!.slots)
        }
        storage!.slots[keyPath:slot] = value
    }
}

// Built-in payloads are independent of the exotic property hooks above.
// Keep them out of common object copies and preserve value semantics when
// a descriptor operation works on a temporary copy of the object.
struct BuiltinSlots {
    var dateValue: Double?
    var collection: KeyedCollection?
    var regexp: JSRegExp?
    var byteStore: ByteStore?
    var promise: PromiseRecord?
    var syncIterator: Iteration?
    var iteratorCursor: IteratorCursor?
    var boxed: Value?
    var errorClass: String?
}

@dynamicMemberLookup
struct HeapObject {
    var specializedStorage: ObjectSlotStorage<SpecializedObjectSlots>?
    var builtins: ObjectSlotStorage<BuiltinSlots>?

    subscript<T>(dynamicMember slot: WritableKeyPath<BuiltinSlots, T?>) -> T? {
        get { builtins?.slots[keyPath:slot] }
        set { ObjectSlotStorage.write(newValue,to:&builtins,slot:slot,empty:BuiltinSlots()) }
    }

    subscript<T>(dynamicMember slot: WritableKeyPath<SpecializedObjectSlots, T?>) -> T? {
        get { specializedStorage?.slots[keyPath:slot] }
        set { ObjectSlotStorage.write(newValue,to:&specializedStorage,slot:slot,empty:SpecializedObjectSlots()) }
    }

    var realmID = 0
    var deferredThenExport = false
    var proxy: JSProxy?
    var regexpLegacy = true
    var customizedRegExp = false
    var view: BinaryView?
    var masqueradesAsUndefined = false
    var nativeClosure: NativeClosure?
    var classDefinition: ClassDefinition?
    var homeObject: Int?
    var privateElements: [PrivateName: PrivateElement] = [:]
    var extensible = true
    var accessors: [PropertyKey: Accessor] = [:] { didSet { values.invalidateGlobalLayout() } }
    var prototype: Int?
    var closure: Closure?
    var arrayLength: UInt32?
    var argumentMap: [PropertyKey: ArgumentCell]?
    func boxedStringIndex(_ key: PropertyKey) -> Bool {
        guard case .string(let text) = self.boxed, let index = arrayIndex(key) else { return false }
        return Int(index) < text.count
    }
    var values = PropertyStorage()
    var keys: [PropertyKey] { values.keys }
    var nonEnumerable: Set<PropertyKey> = []
    var readOnly: Set<PropertyKey> = [] { didSet { values.invalidateGlobalLayout() } }
    var permanent: Set<PropertyKey> = []

    mutating func hidden(_ name: String, _ value: Value) {
        let key = Units(name.utf16)
        set(key, value)
        nonEnumerable.insert(key)
    }

    mutating func set(_ key: Units, _ value: Value) { set(.string(key), value) }

    mutating func set(_ key: PropertyKey, _ value: Value) {
        self.regExpPropertyWatches?.forEach { if $0.keys.contains(key) { $0.changes.invalidate() } }
        if self.regexp != nil && key != .string(Units("lastIndex".utf16)) { customizedRegExp = true }
        argumentMap?[key]?.value = value
        accessors.removeValue(forKey: key)
        values[key] = value
    }

    mutating func remove(_ key: Units) { remove(.string(key)) }

    mutating func remove(_ key: PropertyKey) {
        if values[key] != nil {
            self.regExpPropertyWatches?.forEach { if $0.keys.contains(key) { $0.changes.invalidate() } }
            values[key] = nil
            argumentMap?.removeValue(forKey: key)
            accessors.removeValue(forKey: key)
            nonEnumerable.remove(key); readOnly.remove(key); permanent.remove(key)
        }
    }

    // ArraySetLength deletes descending indices until a non-configurable
    // property blocks it. No guest code runs between these deletions.
    mutating func truncateIndices(to requested: UInt32) -> UInt32 {
        let blocked = permanent.compactMap(arrayIndex).filter { $0 >= requested }.max()
        let length = blocked.map { $0 + 1 } ?? requested
        values.truncate(to:length)
        func keep(_ key: PropertyKey) -> Bool { arrayIndex(key).map { $0 < length } ?? true }
        accessors = accessors.filter { keep($0.key) }
        nonEnumerable = nonEnumerable.filter(keep)
        readOnly = readOnly.filter(keep)
        return length
    }

    var ownKeys: [PropertyKey] {
        get throws {
            if let view, view.kind != nil, view.store.isPaged && view.length > 1_048_576 {
                throw Problem.limit("materialized typed array keys")
            }
            return orderedKeys.map(PropertyKey.string) + keys.filter { if case .symbol = $0 { return true }; return false }
        }
    }

    var orderedKeys: [Units] {
        if self.moduleBindings != nil {
            let names: [Units] = keys.compactMap { if case .string(let k) = $0 { k } else { nil } }
            // A deferred namespace reports an exported "then" only through [[OwnPropertyKeys]].
            if deferredThenExport { return (names + [Units("then".utf16)]).sorted { $0.lexicographicallyPrecedes($1) } }
            return names
        }
        var indices: [(UInt32, Units)] = []
        var strings: [Units] = []
        for case .string(let key) in keys {
            if let index = arrayIndex(key) { indices.append((index, key)) }
            else { strings.append(key) }
        }
        let elements = view?.kind == nil ? [] : (0..<(view?.length ?? 0)).map { Units(String($0).utf16) }
        return elements + indices.sorted { $0.0 < $1.0 }.map(\.1) + strings
    }
}

func uint32(_ n: Double) -> UInt32 {
    if let integer = Int64(exactly:n) { return UInt32(truncatingIfNeeded:integer) }
    guard n.isFinite else { return 0 }
    let residue = n.rounded(.towardZero).truncatingRemainder(dividingBy: 4294967296)
    return UInt32(residue < 0 ? residue + 4294967296 : residue)
}

extension HeapObject {
    init(dateValue: Double, prototype: Int?) {
        self.init(builtins:ObjectSlotStorage(BuiltinSlots(dateValue:dateValue)), prototype:prototype)
    }
    init(collection: KeyedCollection, prototype: Int?) {
        self.init(builtins:ObjectSlotStorage(BuiltinSlots(collection:collection)), prototype:prototype)
    }
    init(syncIterator: Iteration, prototype: Int?) {
        self.init(builtins:ObjectSlotStorage(BuiltinSlots(syncIterator:syncIterator)), prototype:prototype)
    }
    init(iteratorCursor: IteratorCursor, prototype: Int?) {
        self.init(builtins:ObjectSlotStorage(BuiltinSlots(iteratorCursor:iteratorCursor)), prototype:prototype)
    }
    init(prototype: Int?, boxed: Value) {
        self.init(builtins:ObjectSlotStorage(BuiltinSlots(boxed:boxed)), prototype:prototype)
    }
    init(prototype: Int?, errorClass: String) {
        self.init(builtins:ObjectSlotStorage(BuiltinSlots(errorClass:errorClass)), prototype:prototype)
    }
    init(slots: SpecializedObjectSlots, extensible: Bool = true, prototype: Int? = nil) {
        self.init(specializedStorage:ObjectSlotStorage(slots), extensible:extensible, prototype:prototype)
    }
}

let maximumBufferReservation = Int(UInt32.max) + 1

protocol SharedByteStorage: AnyObject, Sendable {
    var maximum: Int? { get }
    var count: Int { get }
    func chunks(in range: Range<Int>) -> [PagedBytes.Chunk]
    func overwrite(_ range: Range<Int>, chunks: [PagedBytes.Chunk]) throws
    func read(at offset: Int, width: Int, little: Bool) -> UInt64
    func grow(to size: Int) -> Bool
    func grow(by increment: Int) -> Int?
    func update(at offset: Int, width: Int, little: Bool, _ transform: (UInt64) -> UInt64?) throws -> UInt64
    func beginWait(at offset: Int, width: Int, expected: UInt64, timeout: Double) throws -> WaitRegistration
    func notify(at offset: Int, count: Double) -> Int
    func waiterCount(at offset: Int) -> Int
}

enum WaitRegistration {
    case immediate(String), pending(any SharedWait)
}

protocol SharedWait: AnyObject, Sendable {
    func poll() -> String?
    func block(until deadline: UInt64) throws -> String
    func cancel()
}

// Only the shared backing storage crosses agents. Every wrapper, view and guest
// object is confined to its owning realm.
final class ByteStore {
    private var local: [UInt8]
    let backing: (any SharedByteStorage)?
    let maximum: Int?
    let shared: Bool
    var detached = false
    private var paged: PagedBytes?
    var wasmOwned = false
    private var wasmFixedLength: Int?
    var count: Int { wasmFixedLength ?? backing?.count ?? paged?.length ?? local.count }
    var residentBytes: Int { backing == nil ? paged?.residentBytes ?? count : 0 }
    var isPaged: Bool { paged != nil }
    var denseNumericBytes: [UInt8]? { !shared && !detached && paged == nil ? local : nil }

    // A synchronous numeric traversal reads a private buffer without guest
    // callbacks. Cache just the current sparse page. Untouched pages share
    // zero-filled storage and never charge an allocation to the guest.
    struct NumericReader {
        private let paged: PagedBytes?
        private var bytes: [UInt8]
        private var base: Int

        fileprivate init?(_ store: ByteStore, offset: Int) {
            guard !store.shared, !store.detached, offset >= 0, offset < store.count else { return nil }
            paged = store.paged
            if let paged {
                base = offset - offset % PagedBytes.width
                bytes = paged.page(containing:offset)
            } else {
                base = 0
                bytes = store.local
            }
        }

        mutating func bits(at offset: Int, width: Int) -> UInt64 {
            let relative = offset-base
            if relative >= 0, relative <= bytes.count-width {
                return ByteStore.read(bytes,relative,width,true)
            }
            // The caller has proved the complete progression is in bounds.
            // A typed view is aligned, but handle a cross-page word as well.
            guard let paged else { preconditionFailure("invalid numeric traversal") }
            base = offset - offset % PagedBytes.width
            bytes = paged.page(containing:offset)
            let inside = offset-base
            if inside <= bytes.count-width { return ByteStore.read(bytes,inside,width,true) }
            return paged.read(at:offset,width:width,little:true)
        }
    }

    func isUntouched(_ range: Range<Int>) -> Bool { paged?.isUntouched(range) == true }

    func isZero(_ range: Range<Int>) -> Bool {
        if let paged { return paged.isUntouched(range) }
        return !shared && !detached && local[range].allSatisfy { $0 == 0 }
    }

    func numericReader(at offset: Int) -> NumericReader? { NumericReader(self,offset:offset) }

    init(size: Int, maximum: Int?, shared: Bool, owner: JavaScriptRealm, sparse: Bool = false) throws {
        self.maximum = maximum
        self.shared = shared
        if shared, let storage = makeSharedStorage(size:size,maximum:maximum) {
            backing = storage; local = []
        } else if sparse || (maximum ?? size) > owner.maximumBufferBytes || size > 32 * 1_048_576 - owner.allocatedBufferBytes {
            paged = PagedBytes(length: size, owner: owner)
            backing = nil
            local = []
        } else {
            try owner.reserveBytes(size)
            backing = nil
            local = Array(repeating:0,count:size)
        }
    }
    init(wasmShared storage: any SharedByteStorage, fixed: Int?) {
        backing = storage; maximum = fixed == nil ? storage.maximum : nil
        shared = true; local = []; wasmFixedLength = fixed; wasmOwned = true
    }
    init(shared storage: any SharedByteStorage) {
        backing = storage; maximum = storage.maximum; shared = true; local = []
    }
    private init(maximum: Int?) {
        self.maximum = maximum
        shared = false; backing = nil; local = []
    }

    func resize(_ size: Int, in realm: JavaScriptRealm) throws {
        if let paged { paged.resize(size); return }
        let old = count
        if !shared && size > realm.maximumBufferBytes {
            let pages = PagedBytes(length: size, owner: realm)
            if !local.isEmpty { try pages.replace(0..<old, chunks: [(0,local[...])], credit: old) }
            paged = pages; local = []
            return
        }
        if let backing {
            guard backing.grow(to:size) else { throw Problem.js("RangeError") }
            return
        }
        if size > old { try realm.reserveBytes(size-old) }
        if size < old {
            local = Array(local.prefix(size))
            realm.releaseBytes(old - size)
        } else if size > old { local.append(contentsOf: repeatElement(0, count:size-old)) }
    }

    func transferLocal(to size: Int, maximum: Int?, in realm: JavaScriptRealm) throws -> ByteStore {
        try resize(size, in: realm)
        let target = ByteStore(maximum: maximum)
        swap(&target.local, &local)
        swap(&target.paged, &paged)
        detached = true
        return target
    }

    func detach() { detached = true; local.removeAll(); paged = nil }

    func bytes(in range: Range<Int>) throws -> [UInt8] {
        if let chunks = residentChunks(in:range) {
            guard range.count <= 32 * 1_048_576 else { throw Problem.limit("materialized buffer length") }
            var bytes = [UInt8](repeating: 0, count: range.count)
            for (offset, chunk) in chunks {
                bytes.replaceSubrange(offset..<offset + chunk.count, with: chunk)
            }
            return bytes
        }
        let source = local
        if range == source.indices { return source }
        return Array(source[range])
    }

    func residentChunks(in range: Range<Int>) -> [PagedBytes.Chunk]? { paged?.chunks(in:range) ?? backing?.chunks(in:range) }

    func sharesStorage(with other: ByteStore) -> Bool {
        self === other || backing != nil && backing === other.backing
    }

    func copy(from source: ByteStore, range: Range<Int>, to offset: Int) throws {
        let destination = offset..<offset + range.count
        if let chunks = source.residentChunks(in: range) { try overwrite(destination, chunks: chunks) }
        else { try replace(destination, with: source.bytes(in: range)) }
    }

    func overwrite(_ range: Range<Int>, chunks: [PagedBytes.Chunk]) throws {
        if let backing { try backing.overwrite(range,chunks:chunks); return }
        if let paged { try paged.replace(range, chunks: chunks); return }
        var bytes = [UInt8](repeating: 0, count: range.count)
        for (offset, chunk) in chunks {
            bytes.replaceSubrange(offset..<offset + chunk.count, with: chunk)
        }
        try replace(range, with: bytes)
    }

    func replace(_ range: Range<Int>, with bytes: [UInt8]) throws {
        if let paged { try paged.replace(range, chunks: [(0,bytes[...])]) }
        else if let backing { try backing.overwrite(range,chunks:[(0,bytes[...])]) }
        else { local.replaceSubrange(range,with:bytes) }
    }

    func clear(_ range: Range<Int>) throws {
        if let backing { try backing.overwrite(range,chunks:[]) }
        else if let paged { try paged.replace(range, chunks: []) }
        else { try replace(range, with: Array(repeating: 0, count: range.count)) }
    }

    static func read(_ bytes: [UInt8], _ offset: Int, _ width: Int, _ little: Bool) -> UInt64 {
        if little {
            switch width {
            case 1: return UInt64(bytes[offset])
            case 2: return UInt64(bytes[offset]) | UInt64(bytes[offset+1]) << 8
            case 4,8:
                let low = UInt64(bytes[offset]) | UInt64(bytes[offset+1]) << 8
                let high = UInt64(bytes[offset+2]) << 16 | UInt64(bytes[offset+3]) << 24
                if width == 4 { return low | high }
                let next = UInt64(bytes[offset+4]) << 32 | UInt64(bytes[offset+5]) << 40
                let upper = UInt64(bytes[offset+6]) << 48 | UInt64(bytes[offset+7]) << 56
                return low | high | next | upper
            default: break
            }
        }
        var result: UInt64 = 0
        for i in 0..<width {
            let shift = 8 * (little ? i : width - i - 1)
            result |= UInt64(bytes[offset + i]) << shift
        }
        return result
    }
    static func write(_ bytes: inout [UInt8], _ bits: UInt64, _ offset: Int, _ width: Int, _ little: Bool) {
        for i in 0..<width {
            let shift = 8 * (little ? i : width - i - 1)
            bytes[offset + i] = UInt8(truncatingIfNeeded: bits >> shift)
        }
    }
    // All destinations of a batch must be writable before its first commit.
    // For sparse buffers, ordinary execution handles the first allocation of
    // each page, including a charge that may fail after earlier guest stores.
    func canCommit(_ range: ClosedRange<Int>?, offset: Int, kind: ElementKind) -> Bool {
        guard let paged, let range else { return true }
        let width = kind.width
        return paged.containsPages(in:(offset+range.lowerBound*width)...(offset+range.upperBound*width+width-1))
    }

    func commitNumericWrites(_ writes: DenseArrayWrites, offset: Int, kind: ElementKind) {
        let width = kind.width
        if let paged {
            writes.forEach { i,n in paged.writeResident(kind.bits(ofNumber:n),at:offset+i*width,width:width) }
            return
        }
        if width == 4 {
            writes.applyWords(to:&local,offset:offset,kind:kind)
            return
        }
        writes.forEach { i,n in Self.write(&local,kind.bits(ofNumber:n),offset + i*width,width,true) }
    }

    // The caller bounds-checks the whole strided range in a live, private view.
    func commitNumericValues(_ numbers: [Double], first: Int, stride: Int, offset: Int, kind: ElementKind) {
        let width = kind.width
        var position = offset + first*width
        if let paged {
            for n in numbers {
                paged.writeResident(kind.bits(ofNumber:n),at:position,width:width)
                position += stride*width
            }
            return
        }
        if width == 1 {
            for n in numbers {
                local[position] = UInt8(truncatingIfNeeded:kind.bits(ofNumber:n))
                position += stride
            }
        } else {
            for n in numbers {
                Self.write(&local,kind.bits(ofNumber:n),position,width,true)
                position += stride*width
            }
        }
    }

    func read(at offset: Int, width: Int, little: Bool) -> UInt64 {
        if let backing { return backing.read(at:offset,width:width,little:little) }
        if let paged { return paged.read(at:offset,width:width,little:little) }
        return Self.read(local,offset,width,little)
    }
    func write(_ bits: UInt64, at offset: Int, width: Int, little: Bool) throws {
        if let paged { try paged.write(bits, at: offset, width: width, little: little); return }
        if let backing { _ = try backing.update(at:offset,width:width,little:little) { _ in bits } }
        else { Self.write(&local,bits,offset,width,little) }
    }

    func update(at offset: Int, width: Int, _ transform: (UInt64) -> UInt64?) throws -> UInt64 {
        if let backing { return try backing.update(at:offset,width:width,little:true,transform) }
        let old = read(at:offset,width:width,little:true)
        if let next = transform(old) { try write(next,at:offset,width:width,little:true) }
        return old
    }
}

enum ElementKind: String, CaseIterable {
    case int8 = "Int8", uint8 = "Uint8", clamped = "Uint8Clamped"
    case int16 = "Int16", uint16 = "Uint16", int32 = "Int32", uint32 = "Uint32"
    case float16 = "Float16", float32 = "Float32", float64 = "Float64"
    case bigInt = "BigInt64", bigUint = "BigUint64"

    var constructor: String { rawValue + "Array" }

    func copiesBytes(to target: ElementKind) -> Bool {
        if self == target { return true }
        if target == .clamped { return self == .uint8 }
        switch (self, target) {
        case (.int8, .uint8), (.uint8, .int8), (.clamped, .int8), (.clamped, .uint8),
             (.int16, .uint16), (.uint16, .int16), (.int32, .uint32), (.uint32, .int32): return true
        default: return false
        }
    }
    var isBig: Bool { self == .bigInt || self == .bigUint }
    var width: Int {
        switch self {
        case .int8, .uint8, .clamped: 1
        case .int16, .uint16, .float16: 2
        case .int32, .uint32, .float32: 4
        case .float64, .bigInt, .bigUint: 8
        }
    }

    func bits(ofNumber n: Double) -> UInt64 {
        switch self {
        case .float64: return n.bitPattern
        case .float32: return UInt64(Float(n).bitPattern)
        case .float16: return UInt64(Float16(n).bitPattern)
        case .clamped: return n.isNaN ? 0 : UInt64(max(0,min(255,n.rounded(.toNearestOrEven))))
        case .uint8, .int8: return UInt64(Interpreter.uint32(n) & 255)
        case .uint16, .int16: return UInt64(Interpreter.uint32(n) & 65535)
        default: return UInt64(Interpreter.uint32(n))
        }
    }

    func numericValue(_ bits: UInt64) -> Double {
        switch self {
        case .int8: Double(Int8(truncatingIfNeeded: bits))
        case .int16: Double(Int16(truncatingIfNeeded: bits))
        case .int32: Double(Int32(truncatingIfNeeded: bits))
        case .uint8, .clamped, .uint16, .uint32: Double(bits)
        case .float16: Double(Float16(bitPattern: UInt16(truncatingIfNeeded: bits)))
        case .float32: Double(Float(bitPattern: UInt32(truncatingIfNeeded: bits)))
        case .float64: Double(bitPattern: bits)
        case .bigInt, .bigUint: preconditionFailure()
        }
    }
    func decode(_ bits: UInt64) -> Value {
        if !isBig { return .number(numericValue(bits)) }
        let negative = self == .bigInt && Int64(bitPattern: bits) < 0
        let magnitude = negative ? 0 &- bits : bits
        return .bigint(BigInteger([UInt32(truncatingIfNeeded: magnitude), UInt32(magnitude >> 32)], negative: negative))
    }
}

// Only DataView and typed arrays need these fields. Heap records and hot
// loop plans share their immutable description; the backing store supplies
// the current length and detachment state on each access.
final class BinaryView {
    let buffer: Int
    let store: ByteStore
    let offset: Int
    let fixedBytes: Int?
    let kind: ElementKind? // DataView has no element type.

    init(buffer: Int, store: ByteStore, offset: Int, fixedBytes: Int?, kind: ElementKind?) {
        self.buffer = buffer
        self.store = store
        self.offset = offset
        self.fixedBytes = fixedBytes
        self.kind = kind
    }

    var byteCount: Int? {
        guard !store.detached, offset <= store.count else { return nil }
        let available = store.count - offset
        if let fixedBytes { return fixedBytes <= available ? fixedBytes : nil }
        let width = kind?.width ?? 1
        return available - available % width
    }
    var variableElements: Bool { kind != nil && store.maximum != nil && (!store.shared || fixedBytes == nil) }
    var length: Int { (byteCount ?? 0) / (kind?.width ?? 1) }
    func get(_ i: Int) -> Value {
        guard let kind, i >= 0, i < length else { return .undefined }
        return kind.decode(store.read(at: offset + i * kind.width, width: kind.width, little: true))
    }
}

// Distinguish ordinary names ("01") from numeric keys with no element ("-0").
func numericIndex(_ key: PropertyKey) -> Int? {
    guard case .string(let units) = key, let head = units.first else { return nil }
    if let i = arrayIndex(units) { return Int(i) }
    guard head == 45 || head == 73 || head == 78 || (48...57).contains(head) else { return nil }
    let s = String(decoding: units, as: UTF16.self)
    if ["-0", "NaN", "Infinity", "-Infinity"].contains(s) { return -1 }
    guard let n = Double(s), n.isFinite, numberText(n) == s else { return nil }
    // No allocated view can contain an index beyond the array-index range.
    return -1
}

extension HeapObject {
    func ownValue(_ key: PropertyKey) -> Value? {
        if let indexedHost = self.indexedHost, let index = arrayIndex(key), let value = indexedHost.item(index) { return value }
        if let view, view.kind != nil, let i = numericIndex(key) { return i >= 0 && i < view.length ? view.get(i) : nil }
        return argumentMap?[key]?.value ?? values[key]
    }
    func ownValue(_ key: Units) -> Value? { ownValue(.string(key)) }
    func elementExists(_ key: PropertyKey) -> Bool {
        if self.indexedHost?.contains(key) == true { return true }
        guard let view, view.kind != nil, let i = numericIndex(key) else { return false }
        return i >= 0 && i < view.length
    }
}

extension JavaScriptRealm {
    func binaryIndex(_ v: Value, parameter: String? = nil) throws -> Int {
        let n = try numberValue(v).rounded(.towardZero)
        if n.isNaN { return 0 }
        guard n >= 0 && n <= 9007199254740991 else {
            if let parameter { throw rangeError(parameter + (n < 0 ? " cannot be negative" : " larger than (2 ** 53) - 1")) }
            throw Problem.js("RangeError")
        }
        return Int(n)
    }

    func coerceBigInt(_ value: Value) throws -> BigInteger {
        switch try primitive(value) {
        case .bigint(let b): return b
        case .bool(let b): return b ? .one : .zero
        case .string(let s):
            guard let b = try BigInteger.parse(s) else {
                throw GuestThrow(value:newError("SyntaxError", message:Units("Failed to parse String to BigInt".utf16)))
            }
            return b
        default: throw typeError("Invalid argument type in ToBigInt operation")
        }
    }

    func encodeElement(_ kind: ElementKind, _ value: Value) throws -> UInt64 {
        if kind.isBig {
            let n = try coerceBigInt(value)
            var low = UInt64(n.words.first ?? 0)
            if n.words.count > 1 { low |= UInt64(n.words[1]) << 32 }
            return n.negative ? 0 &- low : low
        }
        return try kind.bits(ofNumber:numberValue(value))
    }

    func writeElement(_ v: BinaryView, _ i: Int, _ value: Value) throws {
        guard let kind = v.kind else { throw InterpreterFault.invalidProgram }
        let bits = try encodeElement(kind, value)
        if i >= 0 && i < v.length { try v.store.write(bits, at: v.offset + i * kind.width, width: kind.width, little: true) }
    }

    func convertElements(from source: BinaryView, start: Int = 0, count: Int,
                         into target: BinaryView, at offset: Int = 0) throws {
        guard let input = source.kind, let output = target.kind else { throw InterpreterFault.invalidProgram }
        let first = source.offset + start * input.width
        let range = first..<first + count * input.width
        if !target.store.shared, let chunks = source.store.residentChunks(in: range) {
            // Missing pages contain positive zero for every element kind. Capture
            // source pages before clearing the target in case the views overlap.
            let destination = target.offset + offset * output.width
            try target.store.clear(destination..<destination + count * output.width)
            for (relative, bytes) in chunks {
                let base = offset + relative / input.width
                for i in 0..<(bytes.count / input.width) {
                    if i & 16_383 == 0 { try pollNativeTraversal() }
                    var bits: UInt64 = 0
                    for j in 0..<input.width {
                        bits |= UInt64(bytes[bytes.startIndex + i * input.width + j]) << (8 * j)
                    }
                    if bits != 0 { try writeElement(target, base + i, input.decode(bits)) }
                }
            }
        } else if source.store.sharesStorage(with: target.store) {
            let bytes = try source.store.bytes(in: range)
            for i in 0..<count {
                if i & 16_383 == 0 { try pollNativeTraversal() }
                let bits = ByteStore.read(bytes, i * input.width, input.width, true)
                try writeElement(target, offset+i, input.decode(bits))
            }
        } else {
            for i in 0..<count {
                if i & 16_383 == 0 { try pollNativeTraversal() }
                try writeElement(target, offset+i, source.get(start+i))
            }
        }
    }

    func newBuffer(_ size: Int, maxLength: Int? = nil, shared: Bool = false) throws -> Int {
        guard size <= (maxLength ?? size), (maxLength ?? size) <= maximumBufferReservation else { throw Problem.js("RangeError") }
        return try wrapBuffer(ByteStore(size:size, maximum:maxLength, shared:shared, owner:self))
    }

    func wrapBuffer(_ store: ByteStore) -> Int {
        var object = HeapObject(prototype: prototypes[store.shared ? "SharedArrayBuffer" : "ArrayBuffer"])
        object.byteStore = store
        let id = heap.count
        _ = allocate(object)
        return id
    }

    var maximumBufferBytes: Int { shellOutput == nil ? 1_048_576 : 32 * 1_048_576 }

    func releaseBytes(_ size: Int) {
        allocatedBufferBytes = max(0, allocatedBufferBytes - size)
    }

    func detachBuffer(_ store: ByteStore) {
        releaseBytes(store.residentBytes)
        store.detach()
    }

    func reserveBytes(_ size: Int) throws {
        guard size >= 0, size <= maximumBufferBytes, allocatedBufferBytes <= 32 * 1_048_576 - size else { throw Problem.limit("binary buffer allocation") }
        allocatedBufferBytes += size
        // Collect unreachable buffers at a VM safepoint, including workloads
        // that turn over backing stores before the heap object threshold.
        if allocatedBufferBytes >= nextBufferCollection { heap.collectionRequested = true }
    }

    func makeView(_ buffer: Int, offset: Int, bytes: Int?, kind: ElementKind?) throws -> Value {
        guard let store = heap[buffer].byteStore else { throw InterpreterFault.invalidProgram }
        var object = HeapObject(prototype: prototypes[kind?.constructor ?? "DataView"])
        object.view = BinaryView(buffer: buffer, store: store, offset: offset, fixedBytes: bytes, kind: kind)
        return allocate(object)
    }

    func relativePosition(_ value: Value, length: Int) throws -> Int {
        let n = try numberValue(value).rounded(.towardZero)
        if n.isNaN { return 0 }
        if n < 0 { return n <= -Double(length) ? 0 : length + Int(n) }
        return n >= Double(length) ? length : Int(n)
    }

    func species(_ object: Value, defaultName: String) throws -> Value {
        let constructor = try property(object, Units("constructor".utf16))
        if defaultName == "Array", case .constructor("Array", let owner) = constructor, owner != activeRealm {
            return builtin("Array")
        }
        let buffer = defaultName == "ArrayBuffer" || defaultName == "SharedArrayBuffer"
        // JSC's buffer slice recognizes the intrinsic constructor from any realm.
        // A foreign intrinsic explicitly returned by a species getter remains observable.
        if buffer, case .constructor(let name, _) = constructor, name == defaultName { return builtin(defaultName) }
        if constructor.same(.undefined) { return builtin(defaultName) }
        guard objectID(constructor) != nil else {
            if buffer { throw typeError("constructor property should not be null") }
            throw typeError(defaultName == "RegExp" || defaultName == "Promise" ? "|this|.constructor is not an Object or undefined" : "Species construction did not get a valid constructor")
        }
        let result = try property(constructor, .symbol(.wellKnown("species")))
        if result.same(.undefined) || result.same(.null) { return builtin(defaultName) }
        guard isConstructor(result) else {
            throw typeError(defaultName == "RegExp" || defaultName == "Promise" ? "|this|.constructor[Symbol.species] is not a constructor" : "Species construction did not get a valid constructor")
        }
        return result
    }
}

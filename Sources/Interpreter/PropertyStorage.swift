// A compiled global name owns an inline cache for an ordinary own property.
// Deletion, descriptor changes and new lexical bindings invalidate the slot.
final class GlobalName {
    struct Resolution {
        weak var realm: RealmRecord?
        weak var origin: ScopeSlot?
        let slot: Int
        let writable: Bool
        let bindings: ReadWitness
        let properties: ReadWitness
    }
    let key: Units
    let writableLocalSlot: Int?
    var cached: Resolution?
    lazy var outer = ScopeStorage.ReadSite(key)
    init(_ key: Units, writableLocalSlot: Int? = nil) {
        self.key = key
        self.writableLocalSlot = writableLocalSlot
    }
}

final class FieldLayout {
    // The transition to this layout adds one specific property. Creating
    // that property is safe only while the complete prototype path is clear.
    var creationPath: (prototype: Int, guards: [ReadWitness])?
    // A burst of one-off property names must not consume every shape
    // before frequently allocated records arrive. Keep half the existing
    // bound for repeated transitions. Collisions only affect admission.
    private final class Budget {
        var available = 2048
        private var counts: [UInt8] = []

        func admit(_ key: Units, from shape: FieldLayout) -> Bool {
            guard available <= 1024 else { return true }
            if counts.isEmpty { counts = Array(repeating:0,count:16384) }
            let index = (key.hashValue ^ ObjectIdentifier(shape).hashValue) & 16383
            if counts[index] < 4 {
                counts[index] += 1
                return false
            }
            counts[index] = 0
            return true
        }
    }
    private let budget: Budget
    let keys: [PropertyKey]
    let offsets: [PropertyKey:Int]
    private var transitions: [PropertyKey:FieldLayout] = [:]

    init() {
        budget = Budget()
        keys = []
        offsets = [:]
    }

    private init(parent: FieldLayout, key: PropertyKey) {
        budget = parent.budget
        keys = parent.keys + [key]
        var next = parent.offsets
        next[key] = parent.keys.count
        offsets = next
    }

    func adding(_ key: PropertyKey) -> FieldLayout? {
        if let next = transitions[key] { return next }
        guard budget.available > 0, keys.count < 32, case .string(let name) = key,
              name.count <= 64, arrayIndex(name) == nil, budget.admit(name,from:self) else { return nil }
        let owned = PropertyKey.string(Units(Array(name)))
        let next = FieldLayout(parent:self,key:owned)
        transitions[owned] = next
        budget.available -= 1
        return next
    }
}

// Packed array elements use implicit integer keys. Named properties and sparse
// indices retain their explicit keys and insertion order.
struct PropertyStorage {
    private let packsIndices: Bool
    private var packed: PackedElements
    var packedCount: Int { packed.count }
    private var holes: Set<Int> = []
    private(set) var layout: FieldLayout?
    private var fields: [Value] = []
    private var named: [PropertyKey:Value] = [:]
    private var order: [PropertyKey] = []
    private var namedIndexCount = 0
    var hasSparseIndices: Bool { namedIndexCount != 0 }
    var hasIndexedProperties: Bool { packed.count > holes.count || namedIndexCount != 0 }
    private struct Globals {
        let shape = MutationWatch()
        var indices: [PropertyKey: Int] = [:]
        var values: [Value?] = []
        var free: [Int] = []
    }
    private var globals: Globals?

    mutating func startLayout(_ empty: FieldLayout) {
        if !packsIndices, globals == nil, layout == nil, order.isEmpty { layout = empty }
    }

    func field(at offset: Int) -> Value { fields[offset] }

    mutating func replaceField(at offset: Int, with value: Value) { fields[offset] = value }

    mutating func appendField(_ value: Value, transitioningTo next: FieldLayout) {
        fields.append(value)
        layout = next
    }

    private mutating func materialize(_ current: FieldLayout) {
        order = current.keys
        named = Dictionary(uniqueKeysWithValues:zip(order,fields))
        fields = []
        layout = nil
    }

    // A repeatedly traversed record can reuse the indexed storage used by
    // global bindings. Iteration still follows the original property order.
    mutating func numericOffset(_ key: Units) -> Int? {
        if let current = layout {
            guard let offset = current.offsets[.string(key)] else { return nil }
            var slots = Globals()
            slots.indices = current.offsets
            slots.values = fields.map(Optional.some)
            order = current.keys
            globals = slots
            layout = nil
            fields = []
            return offset
        }
        if globals == nil {
            guard !packsIndices, named[.string(key)] != nil, order.count == named.count else { return nil }
            var slots = Globals()
            slots.values.reserveCapacity(order.count)
            slots.indices.reserveCapacity(order.count)
            for name in order {
                guard let value = named[name] else { return nil }
                slots.indices[name] = slots.values.count
                slots.values.append(value)
            }
            globals = slots
            named = [:]
        }
        return globals?.indices[.string(key)]
    }

    func globalSlot(_ key: Units) -> (index: Int, layout: ReadWitness)? {
        guard let slot = globals?.indices[.string(key)], let layout = globals?.shape.observe() else { return nil }
        return (slot, layout)
    }

    func invalidateGlobalLayout() { globals?.shape.invalidate() }

    func loadNumericSlots<R: LoopRegisters & ~Copyable & ~Escapable>(_ slots: [NumericFieldSlot],
                                                                       into registers: inout R) -> Bool {
        guard let values = globals?.values else { return false }
        for slot in slots {
            guard case .number(let n) = values[slot.offset] else { return false }
            registers[register:slot.register] = n
        }
        return true
    }

    mutating func storeNumericSlots<R: LoopRegisters & ~Copyable & ~Escapable>(_ slots: [NumericFieldSlot],
                                                                               from registers: borrowing R) {
        // Take one mutable borrow for the group after the record guards pass.
        func store(_ values: inout [Value?]) {
            for slot in slots { values[slot.offset] = .number(registers[register:slot.register]) }
        }
        store(&globals!.values)
    }

    subscript(globalSlot index: Int) -> Value? {
        get { globals?.values[index] }
        set { globals?.values[index] = newValue }
    }

    init(layout: FieldLayout, fields: [Value]) {
        self.init()
        precondition(fields.count == layout.keys.count)
        self.layout = layout
        self.fields = fields
    }

    init(packed: [Value]? = nil, globalObject: Bool = false) {
        globals = globalObject ? Globals() : nil
        self.packed = PackedElements(packed ?? [])
        packsIndices = packed != nil
    }

    var count: Int { packed.count - holes.count + (layout?.keys.count ?? globals?.indices.count ?? named.count) }

    func denseValues(length: Int) -> [Value]? {
        denseElements(length:length)?.boxed
    }

    func denseElements(length: Int) -> PackedElements? {
        guard packsIndices, packed.count == length, holes.isEmpty else { return nil }
        return packed
    }

    func hasDensePrefix(_ count: Int) -> Bool {
        packsIndices && packed.count == count && holes.isEmpty && !hasSparseIndices
    }

    mutating func updatePackedPrefix(_ body: (inout PackedElements) -> Void) {
        body(&packed)
    }

    mutating func withDenseElements<T>(length: Int, _ body: (inout PackedElements) -> T) -> T? {
        guard packsIndices, packed.count == length, holes.isEmpty, !hasSparseIndices else { return nil }
        return body(&packed)
    }

    mutating func removePacked(at length: Int, first: Bool) -> Value? {
        guard length > 0, packsIndices, packed.count == length, holes.isEmpty, !hasSparseIndices else { return nil }
        return first ? packed.removeFirst() : packed.popLast()
    }

    func packedElement(at index: Int) -> Value? {
        guard packed.indices.contains(index), !holes.contains(index) else { return nil }
        return packed[index]
    }

    mutating func replacePackedElement(at index: Int, with value: Value) -> Bool {
        guard packed.indices.contains(index), !holes.contains(index) else { return false }
        packed[index] = value
        return true
    }

    // Short out-of-order writes can stay indexed. Keep absent indices
    // distinct from own properties whose value happens to be undefined.
    mutating func insertPackedElement(_ value: Value, at index: Int) -> Bool {
        guard packsIndices, !hasSparseIndices, index >= 0 else { return false }
        if index < packed.count {
            guard holes.remove(index) != nil else { return false }
            packed[index] = value
        } else {
            guard index - packed.count <= 32 else { return false }
            while packed.count < index {
                holes.insert(packed.count)
                packed.append(.undefined)
            }
            packed.append(value)
        }
        return true
    }

    mutating func appendLiteralElements(_ elements: [Value], at length: UInt32) -> Bool {
        guard packsIndices, packed.count == Int(length) else { return false }
        packed.append(contentsOf:elements)
        return true
    }

    mutating func appendCounterValues(start: Int, count: Int, at length: UInt32) -> Bool {
        guard packsIndices, packed.count == Int(length) else { return false }
        packed.append(contentsOf:(start..<start+count).lazy.map { Value.number(Double($0)) })
        return true
    }

    mutating func fillDense(_ range: Range<Int>, with value: Value) -> Bool {
        guard packsIndices, range.lowerBound <= packed.count else { return false }
        if range.upperBound > packed.count && named.keys.contains(where: { key in
            arrayIndex(key).map { range.contains(Int($0)) } ?? false
        }) { return false }
        let existingEnd = min(range.upperBound, packed.count)
        for i in range.lowerBound..<existingEnd { packed[i] = value }
        if !holes.isEmpty { holes = holes.filter { !range.contains($0) } }
        if existingEnd < range.upperBound {
            packed.append(contentsOf: repeatElement(value, count: range.upperBound - existingEnd))
        }
        return true
    }
    var keys: [PropertyKey] {
        if let layout { return layout.keys }
        if packed.isEmpty { return order }
        return packed.indices.compactMap { holes.contains($0) ? nil : indexedKey($0) } + order
    }

    // Once an out-of-order fill closes a gap, the subsequent own indices
    // can share the packed backing too. Non-index keys keep insertion order.
    private mutating func packContiguousSuffix() {
        guard namedIndexCount != 0 else { return }
        let first = packed.count
        while namedIndexCount != 0, let element = named.removeValue(forKey:indexedKey(packed.count)) {
            packed.append(element)
            namedIndexCount -= 1
        }
        let moved = first..<packed.count
        if !moved.isEmpty {
            order.removeAll { key in arrayIndex(key).map { moved.contains(Int($0)) } == true }
        }
    }

    private func slot(_ key: PropertyKey) -> Int? {
        guard !packed.isEmpty, let index = arrayIndex(key), Int(index) < packed.count else { return nil }
        return Int(index)
    }

    subscript(_ key: PropertyKey) -> Value? {
        get {
            if let layout {
                guard let offset = layout.offsets[key] else { return nil }
                return fields[offset]
            }
            if let i = slot(key) { return holes.contains(i) ? nil : packed[i] }
            if let slot = globals?.indices[key] { return globals?.values[slot] }
            return named[key]
        }
        set {
            if let current = layout {
                if let offset = current.offsets[key] {
                    if let value = newValue { fields[offset] = value; return }
                } else {
                    guard let value = newValue else { return }
                    if let next = current.adding(key) {
                        layout = next
                        fields.append(value)
                        return
                    }
                }
                materialize(current)
            }
            if globals != nil {
                if let slot = globals?.indices[key] {
                    globals?.values[slot] = newValue
                    if newValue == nil {
                        invalidateGlobalLayout()
                        globals?.indices.removeValue(forKey: key)
                        globals?.free.append(slot)
                        if arrayIndex(key) != nil { namedIndexCount -= 1 }
                        order.removeAll { $0 == key }
                    }
                } else if let value = newValue {
                    if let slot = globals?.free.popLast() {
                        globals?.indices[key] = slot
                        globals?.values[slot] = value
                    } else if let slot = globals?.values.count {
                        globals?.indices[key] = slot
                        globals?.values.append(value)
                    }
                    if arrayIndex(key) != nil { namedIndexCount += 1 }
                    order.append(key)
                }
                return
            }
            if let i = slot(key) {
                packed[i] = newValue ?? .undefined
                if newValue == nil { holes.insert(i) } else { holes.remove(i) }
            } else if packsIndices, let value = newValue, let i = arrayIndex(key), Int(i) == packed.count {
                if named.removeValue(forKey:key) != nil {
                    namedIndexCount -= 1
                    order.removeAll { $0 == key }
                }
                packed.append(value)
                packContiguousSuffix()
            } else if let value = newValue {
                if named.updateValue(value,forKey:key) == nil {
                    if arrayIndex(key) != nil { namedIndexCount += 1 }
                    order.append(key)
                }
            } else if named.removeValue(forKey:key) != nil {
                if arrayIndex(key) != nil { namedIndexCount -= 1 }
                order.removeAll { $0 == key }
            }
        }
    }

    subscript(_ key: Units) -> Value? {
        get { self[.string(key)] }
        set { self[.string(key)] = newValue }
    }
    subscript(_ key: String) -> Value? {
        get { self[.string(Units(key.utf16))] }
        set { self[.string(Units(key.utf16))] = newValue }
    }

    mutating func truncate(to length: UInt32) {
        if packed.count > Int(length) {
            packed.removeLast(packed.count - Int(length))
            holes = holes.filter { $0 < Int(length) }
        }
        order.removeAll { key in
            guard let index = arrayIndex(key), index >= length else { return false }
            named.removeValue(forKey:key)
            namedIndexCount -= 1
            return true
        }
    }

    mutating func changeIndexStorage(packed: Bool) {
        guard packsIndices != packed else { return }
        invalidateGlobalLayout()
        var replacement = PropertyStorage(packed:packed ? [] : nil)
        for key in keys { replacement[key] = self[key] }
        self = replacement
    }

    func visitSymbols(_ visit: (JSSymbol) -> Void) {
        for case .symbol(let s) in order { visit(s) }
    }

    func visitValues(_ visit: (Value) -> Void) {
        fields.forEach(visit)
        if let globals { for case let value? in globals.values { visit(value) } }
        packed.visitValues(visit)
        named.values.forEach(visit)
    }
}

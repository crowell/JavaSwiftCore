// A simultaneous read of ordinary data stays valid until that object is mutated.
final class ReadWitness {
    fileprivate(set) var valid = true
}
final class MutationWatch {
    private var current: ReadWitness?
    func observe() -> ReadWitness {
        if let current { return current }
        let witness = ReadWitness()
        current = witness
        return witness
    }
    func invalidate() { current?.valid = false; current = nil }
}

package struct ShellCollectionOptions: Sendable {
    package var allocationsBetweenCollections: UInt32 = 0
    package var continuous = false
    package var periodMilliseconds: Double = 1
    package var clearFreedCells = false
    package var verifyHeap = false
    package init() {}
}

// Object identity is monotonic. Sweeping a page releases its storage while live
// references keep their original IDs, including references in suspended frames.
final class HeapStorage {
    final class MemberSite {
        enum Source {
            case own(Int)
            case inherited(Int, ReadWitness, Value)
            case getter(Int, ReadWitness, Value)
        }
        let key: Units
        fileprivate var layout: FieldLayout?
        // Receivers constructed along different paths often share the same
        // slot, or inherit the same method without shadowing it. Keep the
        // monomorphic read a single comparison and bound the secondary set.
        fileprivate var compatible: [FieldLayout] = []
        fileprivate var source: Source?

        fileprivate func accepts(_ candidate: FieldLayout) -> Bool {
            if layout === candidate { return true }
            for known in compatible where known === candidate { return true }
            guard let source, compatible.count < 7 else { return false }
            let offset = candidate.offsets[.string(key)]
            switch source {
            case .own(let slot):
                guard offset == slot else { return false }
            case .inherited, .getter:
                guard offset == nil else { return false }
                if let field {
                    guard let layout, candidate.keys.indices.contains(field.offset),
                          candidate.keys[field.offset] == layout.keys[field.offset] else { return false }
                }
            }
            compatible.append(candidate)
            return true
        }

        fileprivate var field: (offset: Int, realm: Int)?
        fileprivate var holderProperty: (watch: ReadWitness, value: Value)?
        init(_ key: Units) { self.key = key }
    }

    enum Member {
        case value(Value), getter(Value), receiverField(Value)
    }

    let emptyLayout = FieldLayout()
    static let defaultObjectLimit = 250_000
    static let fullShellObjectLimit = 1_000_000
    var maximumLiveObjects = defaultObjectLimit

    // Object.prototype carries regexp invalidation watches even in a
    // pristine realm. A write to a fresh child does not mutate its parents.
    // Reject exotic property semantics, not unrelated metadata on a parent.
    func permitsNewFields(_ id: Int, keys: [PropertyKey]) -> Bool {
        read(id) { object in
            guard object.proxy == nil, object.view == nil, object.boxed == nil,
                  object.classDefinition == nil, object.argumentMap == nil else { return false }
            if object.specializedStorage != nil {
                guard object.moduleBindings == nil, object.deferredModule == nil,
                      object.wasmAggregate == nil, object.indexedHost == nil,
                      object.virtualGetter == nil else { return false }
            }
            return keys.allSatisfy { object.accessors[$0] == nil && object.values[$0] == nil }
        }
    }

    private final class Slot {
        var object: HeapObject
        var witness: ReadWitness?
        init(_ object: HeapObject) { self.object = object }
        func invalidate() {
            witness?.valid = false
            witness = nil
        }
    }
    private final class Page {
        var slots: [Slot?] = []
    }
    private var pages: [Page?] = []
    private(set) var count = 0
    private(set) var liveCount = 0
    var nextCollection = 32_768
    // Large arrays can dominate memory long before the object-count trigger.
    private static let minimumPackedGrowth = 4 * 1024 * 1024 / MemoryLayout<Value>.stride
    private var packedGrowth = 0
    private var packedGrowthLimit = minimumPackedGrowth
    var packedCollectionDue: Bool { packedGrowth >= packedGrowthLimit }
    var collectionRequested = false
    var collectionOptions = ShellCollectionOptions()
    private var slowAllocations: UInt32 = 0
    private var nextTimedCollection = 0.0

    func timedCollectionDue() -> Bool {
        guard collectionOptions.continuous else { return false }
        let now = Double(AgentClock.now) / 1_000_000
        guard now >= nextTimedCollection else { return false }
        nextTimedCollection = now + collectionOptions.periodMilliseconds
        return true
    }

    func append(_ object: HeapObject) {
        packedGrowth += object.values.packedCount
        let slot = count & 255
        if slot == 0 {
            pages.append(Page())
            let interval = collectionOptions.allocationsBetweenCollections
            if interval != 0 {
                slowAllocations += 1
                if slowAllocations >= interval { collectionRequested = true; slowAllocations = 0 }
            }
        }
        let record = Slot(object)
        record.object.values.startLayout(emptyLayout)
        pages[count >> 8]!.slots.append(record)
        count += 1
        liveCount += 1
    }

    subscript(_ id: Int) -> HeapObject {
        get { pages[id >> 8]!.slots[id & 255]!.object }
        set {
            let slot = pages[id >> 8]!.slots[id & 255]!
            packedGrowth += max(0,newValue.values.packedCount - slot.object.values.packedCount)
            slot.invalidate()
            slot.object = newValue
        }
    }

    enum DataLookup { case value(Value), parent(Int?), exotic }

    func directClosure(_ id: Int, realm: Int) -> Closure? {
        let slot = pages[id >> 8]!.slots[id & 255]!
        guard slot.object.realmID == realm, slot.object.proxy == nil,
              slot.object.bound == nil, slot.object.nativeClosure == nil,
              !slot.object.masqueradesAsUndefined, slot.object.classDefinition == nil else { return nil }
        return slot.object.closure
    }

    // Methods on a prototype or namespace and static fields have a stable
    // holder. Check the exact witness on that holder, even across realms.
    // A replacement or deletion invalidates the witness before the next read.
    func ownMember(_ id: Int, at site: MemberSite) -> Value? {
        let slot = pages[id >> 8]!.slots[id & 255]!
        if let cached = site.holderProperty, cached.watch === slot.witness, cached.watch.valid {
            return cached.value
        }
        guard case .value(let value) = ordinaryDataLookup(id,.string(site.key)) else { return nil }
        site.holderProperty = (observe(id),value)
        return value
    }

    func member(_ receiver: Int, at site: MemberSite, realm: Int) -> Member? {
        let record = pages[receiver >> 8]!.slots[receiver & 255]!
        if let length = record.object.arrayLength, site.key == Self.lengthName,
           record.object.proxy == nil, record.object.specializedStorage == nil {
            return .value(.number(Double(length)))
        }
        if let definition = record.object.classDefinition {
            guard definition.pendingComputedName == nil else { return nil }
            return ownMember(receiver,at:site).map(Member.value)
        }
        guard record.object.specializedStorage == nil, record.object.proxy == nil,
              record.object.view == nil, record.object.argumentMap == nil,
              record.object.accessors.isEmpty,
              let layout = record.object.values.layout else { return nil }
        if site.accepts(layout), let source = site.source {
            switch source {
            case .own(let offset): return .value(record.object.values.field(at:offset))
            case .inherited(let owner,let watch,let value):
                if record.object.prototype == owner, watch.valid { return .value(value) }
            case .getter(let owner,let watch,let getter):
                if record.object.prototype == owner, watch.valid {
                    if let field = site.field, field.realm == realm {
                        return .receiverField(record.object.values.field(at:field.offset))
                    }
                    return .getter(getter)
                }
            }
        }
        let key = PropertyKey.string(site.key)
        site.layout = layout
        if !site.compatible.isEmpty { site.compatible.removeAll(keepingCapacity:true) }
        site.source = nil
        site.field = nil
        if let offset = layout.offsets[key] {
            site.source = .own(offset)
            return .value(record.object.values.field(at:offset))
        }
        guard let owner = record.object.prototype else { return .value(.undefined) }
        switch ordinaryDataLookup(owner,key) {
        case .value(let value):
            // Built-in methods use an intrinsic value instead of a heap
            // closure. The same holder witness protects both representations.
            switch value {
            case .object, .constructor: site.source = .inherited(owner,observe(owner),value)
            default: break
            }
            return .value(value)
        case .parent: return nil
        case .exotic:
            let prototype = pages[owner >> 8]!.slots[owner & 255]!
            guard prototype.object.specializedStorage == nil, prototype.object.proxy == nil,
                  prototype.object.view == nil, prototype.object.argumentMap == nil,
                  prototype.object.classDefinition == nil,
                  let accessor = prototype.object.accessors[key], !accessor.isHostValue,
                  prototype.object.values[key] != nil else { return nil }
            site.source = .getter(owner,observe(owner),accessor.getter)
            return .getter(accessor.getter)
        }
    }

    func linkGetter(_ getter: Value, field: Units, at site: MemberSite, realm: Int) {
        guard case .getter(_,let watch,let target) = site.source, watch.valid,
              target.same(getter), let offset = site.layout?.offsets[.string(field)] else { return }
        // A previously unlinked getter only proved absence of shadowing.
        // Its specialized load additionally requires the same backing slot.
        site.compatible.removeAll { $0.offsets[.string(field)] != offset }
        site.field = (offset,realm)
    }

    // Read the fields at their slot. Passing the entire HeapObject to a closure
    // can copy its property tables and retain every reference in the object.
    // HasProperty on an ordinary object does not invoke a getter. Keep
    // the distinction between a missing key and a present undefined value.
    // Exotic objects may run guest code and must use the general path.
    func ordinaryPresence(_ receiver: Int, _ key: PropertyKey) -> Bool? {
        var cursor: Int? = receiver
        while let id = cursor {
            let slot = pages[id >> 8]!.slots[id & 255]!
            guard slot.object.proxy == nil, slot.object.view == nil,
                  slot.object.classDefinition?.pendingComputedName == nil else { return nil }
            if slot.object.specializedStorage != nil {
                guard slot.object.deferredModule == nil, slot.object.moduleBindings == nil,
                      slot.object.indexedHost == nil, slot.object.virtualGetter == nil else { return nil }
            }
            if slot.object.values[key] != nil { return true }
            cursor = slot.object.prototype
        }
        return false
    }

    func ordinaryDataLookup(_ id: Int, _ key: PropertyKey) -> DataLookup {
        let slot = pages[id >> 8]!.slots[id & 255]!
        if slot.object.specializedStorage == nil, slot.object.proxy == nil,
           slot.object.view == nil, slot.object.classDefinition == nil,
           slot.object.argumentMap == nil, slot.object.accessors.isEmpty {
            if let value = slot.object.values[key] { return .value(value) }
            return .parent(slot.object.prototype)
        }
        guard slot.object.proxy == nil, slot.object.moduleBindings == nil, slot.object.deferredModule == nil,
              slot.object.view == nil, slot.object.indexedHost == nil, slot.object.virtualGetter?.key != key,
              slot.object.classDefinition?.pendingComputedName == nil, slot.object.argumentMap == nil,
              slot.object.accessors[key] == nil else { return .exotic }
        if let value = slot.object.values[key] { return .value(value) }
        return .parent(slot.object.prototype)
    }

    func setWritableOrdinaryProperty(_ id: Int, _ key: PropertyKey, _ value: Value) -> Bool {
        let slot = pages[id >> 8]!.slots[id & 255]!
        if slot.object.values.layout != nil, storeField(slot,key:key,value:value) { return true }
        guard slot.object.proxy == nil, slot.object.moduleBindings == nil, slot.object.deferredModule == nil,
              slot.object.wasmAggregate == nil, slot.object.indexedHost == nil, slot.object.virtualGetter == nil,
              slot.object.view == nil, slot.object.accessors[key] == nil,
              slot.object.arrayLength == nil || key != Self.arrayLengthKey,
              !slot.object.readOnly.contains(key), slot.object.values[key] != nil else { return false }
        // An existing array element is below length. Replacing it does not
        // grow the array, even when its length has been made read-only.
        slot.invalidate()
        slot.object.set(key, value)
        return true
    }

    // A shape proves the offset, never writability. Check descriptors
    // on every write and invalidate any read witness before modifying it.
    final class WriteSite {
        private var layout: FieldLayout?
        private var offset = 0

        fileprivate func find(_ key: PropertyKey, in shape: FieldLayout) -> Int? {
            if layout === shape, shape.keys[offset] == key { return offset }
            guard let found = shape.offsets[key] else { return nil }
            layout = shape
            offset = found
            return found
        }
    }

    private func writableField(_ id: Int, _ key: PropertyKey, at site: WriteSite) -> (Slot,Int)? {
        let slot = pages[id >> 8]!.slots[id & 255]!
        guard let shape = slot.object.values.layout, slot.object.specializedStorage == nil,
              slot.object.proxy == nil, slot.object.view == nil, slot.object.classDefinition == nil,
              slot.object.arrayLength == nil, slot.object.regexp == nil, slot.object.boxed == nil,
              slot.object.argumentMap == nil, slot.object.accessors.isEmpty,
              slot.object.readOnly.isEmpty || !slot.object.readOnly.contains(key),
              let offset = site.find(key,in:shape) else { return nil }
        return (slot,offset)
    }

    func updateField(_ id: Int, _ key: Units, by delta: Double, at site: WriteSite) -> Double? {
        guard let (slot,offset) = writableField(id,.string(key),at:site),
              case .number(let old) = slot.object.values.field(at:offset) else { return nil }
        slot.invalidate()
        slot.object.values.replaceField(at:offset,with:.number(old+delta))
        return old
    }

    func replaceField(_ id: Int, _ key: Units, with value: Value, at site: WriteSite) -> Bool {
        let name = PropertyKey.string(key)
        if let (slot,offset) = writableField(id,name,at:site) {
            slot.invalidate()
            slot.object.values.replaceField(at:offset,with:value)
            return true
        }
        // Objects can outgrow the shared layouts or use explicit property
        // tables after a deletion. Retain the VM's descriptor checks and
        // only commit to writes that cannot call guest code.
        let slot = pages[id >> 8]!.slots[id & 255]!
        guard slot.object.classDefinition == nil, slot.object.specializedStorage == nil,
              slot.object.builtins == nil, slot.object.argumentMap == nil,
              slot.object.proxy == nil, slot.object.arrayLength == nil, slot.object.view == nil else { return false }
        return setWritableOrdinaryProperty(id,name,value)
    }

    // A successful write is final. All checks that may need the ordinary
    // interpreter (notably inherited setters) precede the first mutation.
    private func storeField(_ slot: Slot, key: PropertyKey, value: Value) -> Bool {
        guard let layout = slot.object.values.layout, slot.object.specializedStorage == nil,
              slot.object.proxy == nil, slot.object.classDefinition == nil, slot.object.view == nil,
              slot.object.arrayLength == nil, slot.object.regexp == nil, slot.object.boxed == nil,
              slot.object.argumentMap == nil, slot.object.accessors.isEmpty else { return false }
        if let offset = layout.offsets[key] {
            guard !slot.object.readOnly.contains(key) else { return false }
            slot.invalidate()
            slot.object.values.replaceField(at:offset,with:value)
            return true
        }
        guard slot.object.extensible, let next = layout.adding(key) else { return false }
        if let parent = slot.object.prototype {
            let validPath = next.creationPath.map { path in
                path.prototype == parent && path.guards.first === pages[parent >> 8]!.slots[parent & 255]!.witness
                    && path.guards.allSatisfy(\.valid)
            } ?? false
            if !validPath {
                var guards: [ReadWitness] = []
                var cursor: Int? = parent
                while let owner = cursor {
                    let proto = pages[owner >> 8]!.slots[owner & 255]!
                    guard guards.count < 8, permitsNewFields(owner,keys:[key]) else { return false }
                    guards.append(observe(owner))
                    cursor = proto.object.prototype
                }
                next.creationPath = (parent,guards)
            }
        }
        slot.invalidate()
        slot.object.values.appendField(value,transitioningTo:next)
        return true
    }

    private static let lengthName = Units("length".utf16)
    private static let arrayLengthKey = PropertyKey.string(lengthName)

    // The borrow is confined to numeric code which cannot run a getter,
    // allocate a guest object, or enter the interpreter. Publish the new
    // length before returning to any code that can observe the array.
    func withWritableDenseElements<T>(_ id: Int, _ body: (inout PackedElements) -> T) -> T? {
        let slot = pages[id >> 8]!.slots[id & 255]!
        guard let length = slot.object.arrayLength, slot.object.extensible,
              slot.object.accessors.isEmpty, slot.object.readOnly.isEmpty,
              slot.object.proxy == nil, slot.object.view == nil, slot.object.indexedHost == nil,
              slot.object.virtualGetter == nil, slot.object.regExpPropertyWatches == nil,
              hasOrdinaryIndexedPrototypes(id) else { return nil }
        slot.invalidate()
        let result = slot.object.values.withDenseElements(length:Int(length),body)
        let count = slot.object.values.packedCount
        if result != nil, count != Int(length) {
            slot.object.arrayLength = UInt32(count)
            slot.object.values[Self.arrayLengthKey] = .number(Double(count))
            packedGrowth += count - Int(length)
        }
        return result
    }

    // nil requests an ordinary lookup. A proven absent array index reads as
    // the JavaScript value undefined, including the first read before an append.
    func indexedValue(_ id: Int, at index: Int, allowShared: Bool = true) -> Value? {
        let slot = pages[id >> 8]!.slots[id & 255]!
        if let view = slot.object.view, view.kind != nil {
            return allowShared || !view.store.shared ? view.get(index) : nil
        }
        guard slot.object.arrayLength != nil, slot.object.accessors.isEmpty,
              slot.object.proxy == nil, slot.object.virtualGetter == nil, slot.object.indexedHost == nil else { return nil }
        if let value = slot.object.values.packedElement(at:index) { return value }
        if index >= 0, index < Int(UInt32.max), !slot.object.values.hasSparseIndices,
           hasOrdinaryIndexedPrototypes(id) { return .undefined }
        return nil
    }

    func hasOrdinaryIndexedPrototypes(_ id: Int) -> Bool {
        var next = pages[id >> 8]!.slots[id & 255]!.object.prototype
        while let parent = next {
            let slot = pages[parent >> 8]!.slots[parent & 255]!
            guard slot.object.proxy == nil, slot.object.view == nil, slot.object.indexedHost == nil,
                  slot.object.moduleBindings == nil, slot.object.deferredModule == nil, slot.object.boxed == nil,
                  slot.object.virtualGetter == nil, slot.object.wasmAggregate == nil,
                  !slot.object.values.hasIndexedProperties else { return false }
            next = slot.object.prototype
        }
        return true
    }

    // A literal defines its own element, even when Array.prototype has a
    // setter at that index. No user code can see the array until it is built.
    func appendLiteralElement(_ id: Int, _ value: Value) -> Bool {
        let slot = pages[id >> 8]!.slots[id & 255]!
        guard let length = slot.object.arrayLength, length < UInt32.max,
              slot.object.extensible, slot.object.proxy == nil, slot.object.indexedHost == nil,
              slot.object.virtualGetter == nil, slot.object.accessors.isEmpty,
              slot.object.readOnly.isEmpty, slot.object.regExpPropertyWatches == nil,
              slot.object.values.hasDensePrefix(Int(length)) else { return false }
        slot.invalidate()
        slot.object.values.updatePackedPrefix { $0.append(value) }
        slot.object.arrayLength = length+1
        slot.object.values[Self.arrayLengthKey] = .number(Double(length+1))
        packedGrowth += 1
        return true
    }

    func pushPacked(_ id: Int, count: Int, values: [Value]) -> Int? {
        let slot = pages[id >> 8]!.slots[id & 255]!
        guard let length = slot.object.arrayLength, count == Int(length),
              slot.object.extensible, slot.object.proxy == nil, slot.object.indexedHost == nil,
              slot.object.virtualGetter == nil, slot.object.accessors.isEmpty,
              !slot.object.readOnly.contains(Self.arrayLengthKey), slot.object.regExpPropertyWatches == nil,
              values.count <= Int(UInt32.max-length), hasOrdinaryIndexedPrototypes(id),
              slot.object.values.appendLiteralElements(values,at:length) else { return nil }
        let end = count+values.count
        slot.invalidate()
        slot.object.arrayLength = UInt32(end)
        slot.object.values[Self.arrayLengthKey] = .number(Double(end))
        packedGrowth += values.count
        return end
    }

    func primitiveLength(_ id: Int) -> (count:Int, canGrow:Bool)? {
        let slot = pages[id >> 8]!.slots[id & 255]!
        let key = Self.arrayLengthKey
        guard slot.object.proxy == nil, slot.object.virtualGetter == nil, slot.object.indexedHost == nil,
              slot.object.accessors[key] == nil else { return nil }
        if let length = slot.object.arrayLength { return (Int(length),true) }

        // A view can shadow length or inherit it through a custom prototype.
        // Only the actual builtin getter can be evaluated without guest code.
        guard let view = slot.object.view, view.kind != nil, !view.store.shared,
              slot.object.values[key] == nil, slot.object.deferredModule == nil,
              slot.object.moduleBindings == nil else { return nil }
        var parent = slot.object.prototype
        while let id = parent {
            let holder = pages[id >> 8]!.slots[id & 255]!
            guard holder.object.proxy == nil, holder.object.indexedHost == nil,
                  holder.object.virtualGetter == nil, holder.object.view == nil,
                  holder.object.deferredModule == nil, holder.object.moduleBindings == nil,
                  holder.object.argumentMap == nil else { return nil }
            if holder.object.values[key] != nil {
                guard let accessor = holder.object.accessors[key], !accessor.isHostValue,
                      case .constructor("TypedArray.prototype.get length", _) = accessor.getter else { return nil }
                return (view.length,false)
            }
            parent = holder.object.prototype
        }
        return nil
    }

    func existingNumericPrefix(_ id: Int, writing: Bool) -> PackedElements? {
        let slot = pages[id >> 8]!.slots[id & 255]!
        guard slot.object.arrayLength != nil, slot.object.accessors.isEmpty,
              slot.object.proxy == nil, slot.object.view == nil, slot.object.indexedHost == nil,
              slot.object.virtualGetter == nil else { return nil }
        if writing && (!slot.object.readOnly.isEmpty || slot.object.regExpPropertyWatches != nil) { return nil }
        return slot.object.values.denseElements(length:slot.object.values.packedCount)
    }

    enum NumericLoopTable {
        case packed(PackedElements,Int)
        case typed(BinaryView)
    }

    // Resolve a view or a checked own data prefix at its heap slot. Copying
    // the whole HeapObject here retains all of its unrelated internal slots.
    func numericLoopTable(_ id: Int, writing: Bool) -> NumericLoopTable? {
        let slot = pages[id >> 8]!.slots[id & 255]!
        if let view = slot.object.view { return .typed(view) }
        guard let length = slot.object.arrayLength, slot.object.accessors.isEmpty, slot.object.proxy == nil,
              slot.object.indexedHost == nil, slot.object.virtualGetter == nil,
              let elements = slot.object.values.denseElements(length:slot.object.values.packedCount) else { return nil }
        if writing && (!slot.object.readOnly.isEmpty || slot.object.regExpPropertyWatches != nil) { return nil }
        return .packed(elements,Int(length))
    }

    func canWritePackedPrefix(_ id: Int, count: Int) -> Bool {
        let slot = pages[id >> 8]!.slots[id & 255]!
        return slot.object.arrayLength.map { count <= Int($0) } == true
            && slot.object.values.hasDensePrefix(count) && slot.object.extensible
            && slot.object.accessors.isEmpty && slot.object.readOnly.isEmpty && slot.object.proxy == nil
            && slot.object.view == nil && slot.object.indexedHost == nil && slot.object.virtualGetter == nil
            && slot.object.regExpPropertyWatches == nil && hasOrdinaryIndexedPrototypes(id)
    }

    func commitPackedPrefix(_ id: Int, _ body: (inout PackedElements) -> Void) {
        let slot = pages[id >> 8]!.slots[id & 255]!
        let original = slot.object.values.packedCount
        slot.invalidate()
        slot.object.values.updatePackedPrefix(body)
        let count = slot.object.values.packedCount
        packedGrowth += max(0,count-original)
        if let length = slot.object.arrayLength, count > Int(length) {
            slot.object.arrayLength = UInt32(count)
            slot.object.values[Self.arrayLengthKey] = .number(Double(count))
        }
    }

    func removePacked(_ id: Int, count: Int, first: Bool) -> Value? {
        let slot = pages[id >> 8]!.slots[id & 255]!
        guard let length = slot.object.arrayLength, Int(length) == count, length != 0,
              slot.object.proxy == nil, slot.object.view == nil, slot.object.indexedHost == nil,
              slot.object.virtualGetter == nil, slot.object.argumentMap == nil,
              slot.object.accessors.isEmpty, slot.object.readOnly.isEmpty, slot.object.regExpPropertyWatches == nil,
              slot.object.nonEnumerable.count == 1, slot.object.nonEnumerable.contains(Self.arrayLengthKey),
              slot.object.permanent.count == 1, slot.object.permanent.contains(Self.arrayLengthKey),
              let removed = slot.object.values.removePacked(at:count,first:first) else { return nil }
        slot.invalidate()
        slot.object.arrayLength = length-1
        slot.object.values[Self.arrayLengthKey] = .number(Double(length-1))
        return removed
    }

    func existingArrayElement(_ id: Int, at index: Int) -> Value? {
        let slot = pages[id >> 8]!.slots[id & 255]!
        guard slot.object.arrayLength != nil, slot.object.proxy == nil, slot.object.view == nil, slot.object.indexedHost == nil,
              slot.object.virtualGetter == nil, slot.object.accessors.isEmpty else { return nil }
        return slot.object.values.packedElement(at:index)
    }

    func canReplaceNumericField(_ id: Int, site: Units) -> Bool {
        let slot = pages[id >> 8]!.slots[id & 255]!
        guard slot.object.arrayLength == nil, slot.object.proxy == nil, slot.object.view == nil,
              slot.object.indexedHost == nil, slot.object.virtualGetter == nil, slot.object.argumentMap == nil,
              slot.object.moduleBindings == nil, slot.object.deferredModule == nil, slot.object.wasmAggregate == nil,
              slot.object.regexp == nil, slot.object.regExpPropertyWatches == nil, slot.object.boxed == nil,
              slot.object.accessors.isEmpty, slot.object.readOnly.isEmpty, slot.object.classDefinition == nil,
              case .number = slot.object.values[site] else { return false }
        return true
    }

    func numericOffset(_ id: Int, key: Units) -> Int? {
        pages[id >> 8]!.slots[id & 255]!.object.values.numericOffset(key)
    }

    func loadNumericRecord<R: LoopRegisters & ~Copyable & ~Escapable>(_ id: Int, fields: NumericRecordFields,
                                                                       into registers: inout R) -> Bool {
        let slot = pages[id >> 8]!.slots[id & 255]!
        switch fields {
        case .slots(let offsets):
            return slot.object.values.loadNumericSlots(offsets,into:&registers)
        case .named(let names):
            for field in names {
                guard case .number(let n) = slot.object.values[field.site] else { return false }
                registers[register:field.register] = n
            }
            return true
        }
    }

    func storeNumericRecord<R: LoopRegisters & ~Copyable & ~Escapable>(_ id: Int, fields: NumericRecordFields,
                                                                        from registers: borrowing R) {
        let slot = pages[id >> 8]!.slots[id & 255]!
        slot.invalidate()
        switch fields {
        case .slots(let offsets):
            slot.object.values.storeNumericSlots(offsets,from:registers)
        case .named(let names):
            for field in names {
                slot.object.values[field.site] = .number(registers[register:field.register])
            }
        }
    }

    func setPackedArrayElement(_ id: Int, at index: Int, to value: Value, allowGaps: Bool = false) -> Bool {
        let slot = pages[id >> 8]!.slots[id & 255]!
        guard let length = slot.object.arrayLength, slot.object.accessors.isEmpty, slot.object.readOnly.isEmpty,
              slot.object.proxy == nil, slot.object.virtualGetter == nil, slot.object.indexedHost == nil,
              slot.object.regExpPropertyWatches == nil else { return false }
        if index < Int(length), slot.object.values.replacePackedElement(at:index,with:value) {
            slot.invalidate()
            return true
        }
        // Both growing an array and filling a hole create an own property.
        // First exclude inherited setters and non-writable properties.
        let oldCount = slot.object.values.packedCount
        guard allowGaps || index == oldCount,
              index >= 0, index < Int(UInt32.max), slot.object.extensible,
              hasOrdinaryIndexedPrototypes(id),
              slot.object.values.insertPackedElement(value,at:index) else { return false }
        packedGrowth += slot.object.values.packedCount - oldCount
        if index >= Int(length) {
            slot.object.arrayLength = UInt32(index+1)
            slot.object.values[Self.arrayLengthKey] = .number(Double(index+1))
        }
        slot.invalidate()
        return true
    }

    func read<Result>(_ id: Int, _ body: (borrowing HeapObject) -> Result) -> Result {
        body(pages[id >> 8]!.slots[id & 255]!.object)
    }

    // The body may update the slot's Swift storage but must not execute guest code.
    func update(_ id: Int, _ body: (inout HeapObject) -> Void) {
        let slot = pages[id >> 8]!.slots[id & 255]!
        let previous = slot.object.values.packedCount
        slot.invalidate()
        body(&slot.object)
        packedGrowth += max(0,slot.object.values.packedCount - previous)
    }

    func observe(_ id: Int) -> ReadWitness {
        let slot = pages[id >> 8]!.slots[id & 255]!
        if let witness = slot.witness { return witness }
        let witness = ReadWitness()
        slot.witness = witness
        return witness
    }

    func visitAllocated(before end: Int, _ visit: (Int) -> Void) {
        for index in pages.indices {
            let first = index << 8
            if first >= end { break }
            guard let page = pages[index] else { continue }
            for slot in 0..<min(page.slots.count, end - first) where page.slots[slot] != nil {
                visit(first + slot)
            }
        }
    }

    func sweep(keeping marked: Set<Int>) {
        var livePacked = 0
        for index in pages.indices {
            guard let page = pages[index] else { continue }
            var live = 0
            for slot in page.slots.indices where page.slots[slot] != nil {
                if marked.contains((index << 8) + slot) {
                    live += 1
                    livePacked += page.slots[slot]!.object.values.packedCount
                }
                else {
                    if collectionOptions.clearFreedCells { page.slots[slot]?.object = HeapObject() }
                    page.slots[slot]?.witness?.valid = false
                    page.slots[slot] = nil
                    liveCount -= 1
                }
            }
            if live == 0 && (index != pages.count - 1 || count & 255 == 0) { pages[index] = nil }
        }
        packedGrowth = 0
        packedGrowthLimit = max(Self.minimumPackedGrowth,livePacked / 2)
        if collectionOptions.verifyHeap {
            var live = 0
            visitAllocated(before:count) { id in
                precondition(marked.contains(id), "unmarked object survived collection")
                live += 1
            }
            precondition(live == liveCount && live == marked.count, "inconsistent collection counts")
        }
    }
}

final class HeapTrace {
    private var visitedNativeCaptures: Set<ObjectIdentifier> = []

    func visitNativeCaptures(_ owner: AnyObject) -> Bool {
        visitedNativeCaptures.insert(ObjectIdentifier(owner)).inserted
    }

    private(set) var marked: Set<Int> = []
    private(set) var markedRealms: Set<Int> = []
    var realms: [Int] = []
    func realm(_ id: Int?) {
        if let id, markedRealms.insert(id).inserted { realms.append(id) }
    }
    var objects: [Int] = []
    private var visitedScopes: Set<ScopeHandle> = []
    var environments: [ScopeHandle] = []
    private var visitedCollections: Set<ObjectIdentifier> = []
    private var weakStores: [KeyedCollection] = []
    var weakRefs: [(Int,Value)] = []
    var registries: [(Int,FinalizationRegistryRecord)] = []

    // A reentrant native operation may retain pre-existing symbols in Swift
    // temporaries. At ordinary safepoints only traced symbol IDs are live.
    let retainedSymbolsThrough: Int
    private(set) var symbols = Set<Int>()
    init(retainedSymbolsThrough: Int = 0) { self.retainedSymbolsThrough = retainedSymbolsThrough }

    func live(_ value: Value) -> Bool {
        if case .object(let id) = value { return marked.contains(id) }
        if case .constructor(_,let id) = value { return markedRealms.contains(id) }
        if case .symbol(.local(let id,_)) = value { return id <= retainedSymbolsThrough || symbols.contains(id) }
        // Intrinsics and registry or well-known symbols survive each collection.
        return true
    }

    func propagateWeakValues() -> Bool {
        let count = marked.count + symbols.count + markedRealms.count
        for store in weakStores where store.kind == .weakMap {
            var i = 0
            while let entry = store.next(&i) {
                if live(entry.key) { value(entry.value) }
            }
        }
        return marked.count + symbols.count + markedRealms.count != count
    }

    func removeDeadKeys() {
        for store in weakStores {
            var i = 0
            while let entry = store.next(&i) {
                if !live(entry.key) { store.remove(entry.key) }
            }
        }
    }

    private var byteStores: Set<ObjectIdentifier> = []
    private(set) var bufferBytes = 0

    func object(_ id: Int?) {
        if let id, marked.insert(id).inserted { objects.append(id) }
    }
    func symbol(_ s: JSSymbol) {
        if case .local(let id,_) = s { symbols.insert(id) }
    }
    func key(_ k: PropertyKey) { if case .symbol(let s) = k { symbol(s) } }
    func value(_ v: Value?) {
        if case .object(let id) = v { object(id) }
        else if case .constructor(_,let id) = v { realm(id) }
        else if case .symbol(let s) = v { symbol(s) }
    }
    func scope(_ s: ScopeHandle?) {
        if let s, visitedScopes.insert(s).inserted { environments.append(s) }
    }
    func binding(_ b: CallBinding?) {
        guard let b else { return }
        value(b.receiver); value(b.newTarget); object(b.function); object(b.home)
    }
    func iterator(_ it: Iteration?) {
        switch it?.source {
        case .protocolIterator(let obj,let next): value(obj); value(next)
        case .keys(_,let obj): value(obj)
        case .arrayValues(let array,let prototype): object(array); object(prototype)
        case nil: break
        }
    }
    func moduleBinding(_ b: ModuleBinding) {
        switch b {
        case .local(let env,_): scope(env)
        case .namespace: break // Namespace objects are rooted by their owning module record.
        }
    }
    func privateElement(_ element: PrivateElement) {
        switch element {
        case .field(let v), .method(let v): value(v)
        case .accessor(let pair): value(pair.getter); value(pair.setter)
        }
    }
    func classElements(_ elements: ClassElements) {
        for (key, element) in elements.methods { scope(key.environment); privateElement(element) }
        for initializer in elements.initializers {
            switch initializer {
            case .field(let name,let privateName,let fn): key(name); scope(privateName?.environment); value(fn)
            case .block(let fn): value(fn)
            }
        }
    }
    func disposalResources(_ resources: DisposalResources?) {
        guard let resources else { return }
        for item in resources.entries { value(item.method); value(item.receiver); value(item.argument) }
    }
    func collection(_ store: KeyedCollection?) {
        guard let store, visitedCollections.insert(ObjectIdentifier(store)).inserted else { return }
        if store.kind.weakKeys { weakStores.append(store); return }
        var i = 0
        while let entry = store.next(&i) { value(entry.key); value(entry.value) }
    }
    func service(_ s: IntlService?) {
        guard let s else { return }
        value(s.bound)
        for (_,v) in s.options { value(v) }
        if let (first,second) = s.relativeNumbers { service(first); service(second) }
    }
    func visit(_ obj: borrowing HeapObject, id: Int) -> Bool {
        realm(obj.realmID)
        realm(obj.shadowRealmID)
        // Swift closures can retain VM values through their captures. Keep the
        // entire arena on this pass if a reachable closure lacks a root list.
        if let closure = obj.nativeClosure {
            guard closure.capturedValues != nil || closure.capturedRoots != nil else { return false }
            closure.capturedValues?.forEach(value)
            closure.capturedRoots?(self)
        }
        if let promise = obj.promise {
            for reaction in promise.reactions {
                guard let roots = reaction.roots else { return false }
                roots(self)
            }
        }
        object(obj.prototype); object(obj.homeObject); value(obj.boxed); value(obj.childNodeList)
        obj.values.visitSymbols(symbol); obj.values.visitValues(value)
        for a in obj.accessors.values { value(a.getter); value(a.setter) }
        if let getter = obj.virtualGetter { value(getter.getter) }
        if let map = obj.argumentMap { for cell in map.values { value(cell.value) } }
        if let c = obj.closure { scope(c.environment); scope(c.variableEnvironment); binding(c.lexicalThis) }
        if let b = obj.bound { value(b.target); value(b.receiver); b.arguments.forEach(value) }
        if let p = obj.proxy?.pair { value(p.target); value(p.handler) }
        if let c = obj.classDefinition {
            object(c.prototype); scope(c.environment); classElements(c.instance); classElements(c.statics)
        }
        for (key,element) in obj.privateElements { scope(key.environment); privateElement(element) }
        obj.builtinPrivateFields?.values.forEach(value)
        value(obj.shellHiddenValue)
        object(obj.wasmTagIdentity)
        obj.wasmAggregate?.trace(value)
        if let e = obj.wasmException { object(e.tag); for v in e.arguments { value(v.reference) } }
        if let instance = obj.wasmInstance {
            instance.functions.forEach(value); instance.imports.forEach(value); value(instance.exports)
            instance.tags.forEach(object); instance.globals.forEach(object); instance.tables.forEach(object); instance.memories.forEach(object)
            for segment in instance.elements { segment.forEach(value) }
        }
        object(obj.wasmFunction?.instance); object(obj.wasmMemory?.buffer)
        if let table = obj.wasmTable { table.entries.forEach(value) }
        value(obj.wasmGlobal?.value.reference)
        object(obj.view?.buffer)
        if let store = obj.byteStore, byteStores.insert(ObjectIdentifier(store)).inserted {
            bufferBytes += store.residentBytes
        }
        disposalResources(obj.disposable?.resources)
        if let target = obj.weakTarget { weakRefs.append((id,target)) }
        if let registry = obj.finalizationRegistry {
            registries.append((id,registry))
            registry.visitHeldValues(value)
        }
        collection(obj.collection); collection(obj.collectionIterator?.storage)
        value(obj.regexIterator?.regex)
        value(obj.iteratorCursor?.target); iterator(obj.wrappedIterator); iterator(obj.syncIterator)
        if let h = obj.iteratorHelper {
            iterator(h.outer); iterator(h.inner)
            switch h.operation {
            case .map(let v), .filter(let v), .flatMap(let v): value(v)
            case .concat(let entries): for (a,b) in entries { value(a); value(b) }
            case .groups: h.buffer.forEach { value($0) }
            case .take, .drop: break
            }
        }
        service(obj.intlService)
        if let exports = obj.moduleBindings { exports.values.forEach(moduleBinding) }
        value(obj.promise?.outcome?.value)
        return true
    }
}

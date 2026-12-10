// VM frames, closures, references and private names own their scope handles. When
// the last owner releases one, defer destroying its record to the next sweep so
// releasing a long chain of parent environments never recurses through Swift ARC.
enum ScopeHandle: Hashable {
    case global
    case local(ScopeSlot)
    fileprivate var index: Int {
        switch self { case .global: 0; case .local(let slot): slot.index }
    }
}

final class ScopeSlot: Hashable {
    fileprivate let index: Int
    private weak var arena: ScopeStorage?
    fileprivate init(_ index: Int, arena: ScopeStorage) { self.index = index; self.arena = arena }
    deinit { arena?.retire(index) }
    static func == (lhs: ScopeSlot, rhs: ScopeSlot) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

final class ScopeStorage {
    // A fast lexical read either addresses a slot in the current activation
    // or follows a stable chain to an initialized constant. No cached address
    // retains a scope handle or outlives a recycled activation.
    final class ReadSite {
        let key: Units
        fileprivate var local: (ScopeValues.Layout,Int)?
        fileprivate var constant: (arena: MutationWatch, origin: Int, guards: [ReadWitness], value: Value)?
        fileprivate struct Location {
            enum Storage { case lexical(Int), global(Int, ReadWitness) }
            let arena: MutationWatch
            let origin, global: Int
            let guards: [ReadWitness]
            let storage: Storage
        }
        fileprivate var location: Location?
        fileprivate var caller: ScopeValues.Layout?
        init(_ key: Units) { self.key = key }
    }

    // Fresh activations of the same compiled function have different
    // lifetimes but the same local names. Start a nonlocal lookup at the
    // actual parent, so an escaping closure still selects its own bindings.
    func readOuter(_ site: ReadSite, from start: ScopeHandle, in realm: JavaScriptRealm) -> Value? {
        defer { withExtendedLifetime(start) {} }
        let first = records[start.index]!
        guard let layout = first.scope.values.layout, !first.scope.dynamicBindings,
              first.scope.withBase == nil, first.scope.imports.isEmpty,
              let parent = first.scope.parent else { return nil }
        if site.caller !== layout {
            guard first.scope.kinds[site.key] == nil else { return nil }
            site.caller = layout
        }
        return read(site,from:parent,in:realm)
    }

    func read(_ site: ReadSite, from start: ScopeHandle, in realm: JavaScriptRealm) -> Value? {
        defer { withExtendedLifetime(start) {} }
        let first = records[start.index]!
        if let cached = site.constant, cached.arena === shapeWatch, cached.origin == first.allocation,
           cached.guards.allSatisfy(\.valid) { return cached.value }
        if let (layout,offset) = site.local, first.scope.withBase == nil, first.scope.imports.isEmpty,
           let value = first.scope.values.readLocal(offset,layout:layout) { return value }
        if let cached = site.location, cached.arena === shapeWatch, cached.origin == first.allocation,
           cached.global == realm.global, cached.guards.allSatisfy(\.valid) {
            // An unchanged origin keeps every parent alive. Never retain a
            // scope handle here, or trust a recycled arena index by itself.
            switch cached.storage {
            case .lexical(let index): return records[index]!.scope.values[site.key]
            case .global(let offset,let watch) where watch.valid:
                return realm.heap.read(cached.global) { $0.values[globalSlot:offset] }
            default: break
            }
        }
        let key = site.key
        if let layout = first.scope.values.layout, first.scope.withBase == nil, first.scope.imports.isEmpty,
           let offset = first.scope.values.localOffset(key), first.scope.kinds[key] != nil {
            site.local = (layout,offset)
            return first.scope.values[slot:offset]
        }
        func witnesses(through handle: ScopeHandle) -> [ReadWitness] {
            var result: [ReadWitness] = [], current = start
            while current != handle {
                result.append(observeLayout(current))
                current = records[current.index]!.scope.parent!
            }
            result.append(observeLayout(handle))
            return result
        }
        var cursor: ScopeHandle? = start
        while let handle = cursor {
            let record = records[handle.index]!
            guard record.scope.withBase == nil, record.scope.imports.isEmpty else { return nil }
            if let kind = record.scope.kinds[key] {
                if handle == realm.rootScope && kind == .variable { break }
                guard let value = record.scope.values[key] else { return nil }
                if kind == .constant {
                    site.constant = (shapeWatch,first.allocation,witnesses(through:handle),value)
                } else if handle != start {
                    site.location = .init(arena:shapeWatch,origin:first.allocation,global:realm.global,
                                          guards:witnesses(through:handle),storage:.lexical(handle.index))
                }
                return value
            }
            if handle == realm.rootScope { break }
            cursor = record.scope.parent
        }
        guard let root = cursor, root == realm.rootScope else { return nil }
        let global = realm.global
        if let (index,watch) = realm.heap.read(global, { object in
            object.accessors[key] == nil ? object.values.globalSlot(key) : nil
        }) {
            site.location = .init(arena:shapeWatch,origin:first.allocation,global:global,
                                  guards:witnesses(through:root),storage:.global(index,watch))
            return realm.heap.read(global) { $0.values[globalSlot:index] }
        }
        return realm.directDataProperty(global,key)
    }
    private final class Record {
        let allocation: Int
        var scope: Scope
        init(_ scope: Scope, allocation: Int) {
            self.scope = scope
            self.allocation = allocation
        }
    }
    let shapeWatch = MutationWatch()
    private var records: [Record?]
    init() {
        var root = Scope(parent:nil)
        root.shapeWatch = shapeWatch
        records = [Record(root, allocation: 0)]
    }
    // Slot indices are reused. The allocation number lets collection identify
    // scopes that already existed when native code entered a callback.
    private(set) var nextAllocation = 1
    private var retired: [Int] = []
    private var free: [Int] = []
    var compact = false
    var count: Int { records.count - free.count }

    subscript(_ handle: ScopeHandle) -> Scope {
        _read {
            defer { withExtendedLifetime(handle) {} }
            yield records[handle.index]!.scope
        }
        _modify {
            defer { withExtendedLifetime(handle) {} }
            yield &records[handle.index]!.scope
        }
    }

    func observeLayout(_ handle: ScopeHandle) -> ReadWitness {
        defer { withExtendedLifetime(handle) {} }
        let entry = records[handle.index]!
        if let watch = entry.scope.layoutWatch { return watch.observe() }
        let watch = MutationWatch()
        entry.scope.layoutWatch = watch
        return watch.observe()
    }

    func allocate(_ value: Scope) -> ScopeHandle {
        var scope = value
        scope.shapeWatch = shapeWatch
        if retired.count >= (compact ? 8 : 128) { collect() }
        let record = Record(scope, allocation:nextAllocation)
        nextAllocation += 1
        let index: Int
        if let reusable = free.popLast() { records[reusable] = record; index = reusable }
        else { index = records.count; records.append(record) }
        return .local(ScopeSlot(index,arena:self))
    }
    fileprivate func retire(_ index: Int) { retired.append(index) }

    func visitRecords(before allocation: Int, _ visit: (Scope) -> Void) {
        for case let record? in records where record.allocation < allocation { visit(record.scope) }
    }

    func collect(trim: Bool = false) {
        while let i = retired.popLast() { records[i] = nil; free.append(i) }
        if trim, !free.isEmpty {
            while records.count > 1 && records[records.count-1] == nil { records.removeLast() }
            let end = records.count
            free.removeAll { $0 >= end }
            records = Array(records[...])
        }
    }
}

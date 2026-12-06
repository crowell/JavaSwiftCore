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

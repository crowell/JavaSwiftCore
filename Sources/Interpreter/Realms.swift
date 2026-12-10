struct RealmRandom {
    let seed: UInt32
    private var low: UInt64
    private var high: UInt64

    init(seed: UInt32 = .random(in: .min ... .max)) {
        self.seed = seed
        low = UInt64(max(seed, 1))
        high = low
        _ = advance()
    }

    // JSC uses xorshift128+ and the low 53 output bits for Math.random.
    private mutating func advance() -> UInt64 {
        var x = low
        low = high
        x ^= x << 23
        high = x ^ (x >> 17) ^ low ^ (low >> 26)
        return low &+ high
    }

    mutating func next() -> Double {
        let scale: UInt64 = 1 << 53
        return Double(advance() & (scale - 1)) / Double(scale)
    }
}

// Realms on the same agent share the heap, symbol identities and job queue.
// Each realm owns its globals, intrinsic identities and random sequence.
final class RealmRecord {
    let id: Int, global: Int
    let scope: ScopeHandle
    var collectibleShellGlobal = false
    var random = RealmRandom()
    var wasmJSTag: Int?
    var intlFallback: JSSymbol?
    var rejectionCallback: Value?
    var freshRestIterator: (values: ReadWitness, next: ReadWitness)?
    var prototypes: [String:Int] = [:] {
        didSet { freshRestIterator = nil }
    }
    var members: [String:[Units:Value]] = [:]
    var intrinsics: [String:Int] = [:]
    var moduleParseFailures: [ModuleID:Value] = [:]
    var modules: [ModuleID:ModuleRecord] = [:]
    let evalDeclarations = EvalDeclarationCache()
    var templates: [ObjectIdentifier:(TemplateSite,Value)] = [:]
    var regexpInput: Units = [], regexpMultiline = false
    var ordinaryStringReplace: ReadWitness?
    var ordinaryRegExpSplit: ReadWitness?
    var lastMatch: (Units,[Range<Int>?])?
    init(id: Int, global: Int, scope: ScopeHandle) { self.id = id; self.global = global; self.scope = scope }
}

// Realm ids, like object ids, remain stable even after an unreachable shell
// global and all of its intrinsics have been collected.
struct RealmStore: Sequence {
    private(set) var records = [0: RealmRecord(id:0,global:1,scope:.global)]
    private(set) var nextID = 1
    subscript(_ id: Int) -> RealmRecord { records[id]! }
    func makeIterator() -> Dictionary<Int,RealmRecord>.Values.Iterator { records.values.makeIterator() }
    mutating func append(_ record: RealmRecord) {
        records[record.id] = record
        nextID += 1
    }
    mutating func sweep(_ marked: Set<Int>) {
        records = records.filter { !$0.value.collectibleShellGlobal || marked.contains($0.key) }
    }
}

extension JavaScriptRealm {
    func builtin(_ name: String) -> Value { .constructor(name,activeRealm) }
    var global: Int { realmRecords[activeRealm].global }
    var rootScope: ScopeHandle { realmRecords[activeRealm].scope }
    var prototypes: [String:Int] {
        get { realmRecords[activeRealm].prototypes }
        _modify { yield &realmRecords[activeRealm].prototypes }
    }
    var staticMembers: [String:[Units:Value]] {
        get { realmRecords[activeRealm].members }
        _modify { yield &realmRecords[activeRealm].members }
    }
    var modules: [ModuleID:ModuleRecord] {
        get { realmRecords[activeRealm].modules }
        _modify { yield &realmRecords[activeRealm].modules }
    }
    var templateSites: [ObjectIdentifier:(TemplateSite,Value)] {
        get { realmRecords[activeRealm].templates }
        _modify { yield &realmRecords[activeRealm].templates }
    }
    var regexpInput: Units {
        get { realmRecords[activeRealm].regexpInput }
        set { realmRecords[activeRealm].regexpInput = newValue }
    }
    var regexpMultiline: Bool {
        get { realmRecords[activeRealm].regexpMultiline }
        set { realmRecords[activeRealm].regexpMultiline = newValue }
    }
    var lastRegExpMatch: (Units,[Range<Int>?])? {
        get { realmRecords[activeRealm].lastMatch }
        set { realmRecords[activeRealm].lastMatch = newValue }
    }

    func appendObject(_ object: HeapObject) {
        var prepared = object
        prepared.realmID = activeRealm
        heap.append(prepared)
    }

    func functionRealm(_ value: Value) throws -> Int {
        var target = value
        while case .object(let id) = target {
            if let b = heap[id].bound { target = b.target }
            else if let p = heap[id].proxy {
                guard let pair = p.pair else { throw Problem.js("TypeError") }
                target = pair.target
            } else { return heap[id].realmID }
        }
        if case .constructor(_,let realm) = target { return realm }
        throw Problem.js("TypeError")
    }

    func constructorPrototype(_ newTarget: Value, default name: String) throws -> Int? {
        // Native constructors select their allocation realm before reading the
        // prototype, whose getter is allowed to revoke a proxy new.target.
        let realm = try functionRealm(newTarget)
        let value = try property(newTarget,Units("prototype".utf16))
        return objectID(value) ?? realmRecords[realm].prototypes[name]
    }

    func ordinaryConstructorPrototype(_ newTarget: Value) throws -> Int? {
        let value = try property(newTarget,Units("prototype".utf16))
        if let id = objectID(value) { return id }
        return try realmRecords[functionRealm(newTarget)].prototypes["Object"]
    }
}

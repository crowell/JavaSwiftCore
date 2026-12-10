// Jump directly to a matching case when evaluating the labels cannot call
// guest code. Destinations are relative so inline expressions can be relocated.
final class SwitchTable {
    enum Key: Hashable {
        case null, undefined, bool(Bool), number(Double), string(Units), symbol(JSSymbol)

        init?(_ value: Value) {
            switch value {
            case .null: self = .null
            case .undefined: self = .undefined
            case .bool(let b): self = .bool(b)
            case .number(let n) where !n.isNaN: self = .number(n)
            case .string(let s): self = .string(s)
            case .symbol(let s): self = .symbol(s)
            default: return nil
            }
        }
    }
    struct Destination {
        let offset: Int
        let cost: Int
    }
    private enum Label {
        case literal(Key), constant(Units), member(Units)
    }
    private let cases: [(Label,Destination)]
    private let names: Set<Units>
    private let owner: ScopeStorage.ReadSite?
    private var linkedObject: Int?
    private let missing: Destination
    // Execution has consumed the discriminant on each of these paths.
    func visitDestinations(_ visit: (Int) -> Void) {
        for (_,destination) in cases { visit(destination.offset) }
        visit(missing.offset)
    }

    func acceptsActivation(_ activation: SimpleActivation) -> Bool {
        names.isDisjoint(with:activation.slots.keys)
    }
    private var targets: [Key:Destination] = [:]
    private weak var arena: ScopeStorage?
    private weak var anchorSlot: ScopeSlot?
    private var anchoredAtGlobal = false
    private var guards: [ReadWitness] = []

    init?(code: [Instruction], checks: [(start:Int, body:Int)], missing: Int, fallback: Int?) {
        guard (4...512).contains(checks.count), let first = checks.first else { return nil }
        var entries: [(Label,Destination)] = [], names: Set<Units> = []
        var base: Units?
        var steps = 0
        for (start,body) in checks {
            let label: Label
            if body == start + 5, case .push(let value) = code[start+1], let key = Key(value) {
                label = .literal(key)
            } else if body == start + 6, case .name(let name) = code[start+1], case .read = code[start+2] {
                guard base == nil else { return nil }
                let key = Units(name.utf16)
                names.insert(key)
                label = .constant(key)
            } else if body == start + 9, case .name(let name) = code[start+1], case .read = code[start+2],
                      case .push(.string(let property)) = code[start+3], case .property = code[start+4],
                      case .read = code[start+5] {
                let key = Units(name.utf16)
                guard names.isEmpty || base == key else { return nil }
                base = key
                names.insert(key)
                label = .member(property)
                steps += 1 // Fused member read after the identifier read.
            } else { return nil }
            // A fused identifier read and a literal push each take one dispatch.
            if let fallback, fallback > first.start, fallback < start,
               let previous = entries.last, first.start + previous.1.offset < fallback { steps += 1 }
            steps += 4
            entries.append((label,Destination(offset:body-first.start,cost:steps+1)))
        }
        owner = base.map(ScopeStorage.ReadSite.init)
        cases = entries
        self.names = names
        let skipsLastDefault = fallback.map { $0 > (checks.last?.body ?? first.start) } ?? false
        self.missing = Destination(offset:missing-first.start,
                                   cost:steps + 1 + (skipsLastDefault ? 1 : 0) + (fallback == nil ? 0 : 1))
        if names.isEmpty {
            for (label,destination) in entries {
                if case .literal(let key) = label, targets[key] == nil { targets[key] = destination }
            }
        }
    }

    func lookup(_ value: Value, in realm: JavaScriptRealm, from start: ScopeHandle, enclosing anchor: ScopeHandle) -> Destination? {
        guard let key = Key(value) else { return nil }
        if !names.isEmpty {
            let scopes = realm.scopes
            // Each activation or block may shadow a captured constant. Only
            // ancestors whose identities are stable across calls are cached.
            var current = start
            while current != anchor {
                let scope = scopes[current]
                guard scope.withBase == nil, !scope.kinds.keys.contains(where:names.contains),
                      let parent = scope.parent else { return nil }
                current = parent
            }
            if let owner {
                // Read the binding every time. A mutable class name can be
                // rebound without changing the shape of its lexical scope.
                guard case .object(let id) = scopes.read(owner,from:anchor,in:realm) else { return nil }
                if arena !== scopes || linkedObject != id || !guards.allSatisfy(\.valid) {
                    guard linkMembers(id,in:realm) else { return nil }
                }
                return targets[key] ?? missing
            }
            let sameAnchor: Bool
            switch anchor {
            case .global: sameAnchor = anchoredAtGlobal
            case .local(let slot): sameAnchor = slot === anchorSlot
            }
            if arena !== scopes || !sameAnchor || !guards.allSatisfy(\.valid) {
                guard link(scopes, anchor:anchor) else { return nil }
            }
        }
        return targets[key] ?? missing
    }

    private func linkMembers(_ id: Int, in realm: JavaScriptRealm) -> Bool {
        // Guard every object inspected, including negative lookups. A getter
        // or proxy anywhere on the path requires evaluation in source order.
        var watches: [ReadWitness] = []
        func read(_ property: Units) -> Key? {
            var current: Int? = id, depth = 0
            while let holder = current {
                guard depth < 32 else { return nil }
                if depth == watches.count { watches.append(realm.heap.observe(holder)) }
                switch realm.heap.ordinaryDataLookup(holder,.string(property)) {
                case .value(let value): return Key(value)
                case .parent(let parent): current = parent
                case .exotic: return nil
                }
                depth += 1
            }
            return .undefined
        }
        var result: [Key:Destination] = [:]
        for (label,destination) in cases {
            let key: Key
            switch label {
            case .literal(let literal): key = literal
            case .member(let property):
                guard let member = read(property) else { return false }
                key = member
            case .constant: return false
            }
            if result[key] == nil { result[key] = destination }
        }
        targets = result
        arena = realm.scopes
        linkedObject = id
        guards = watches
        return true
    }

    private func link(_ scopes: ScopeStorage, anchor: ScopeHandle) -> Bool {
        var constants: [Units:Key] = [:]
        var watches: [ReadWitness] = []
        var current: ScopeHandle? = anchor
        while let id = current {
            let scope = scopes[id]
            guard scope.withBase == nil else { return false }
            watches.append(scopes.observeLayout(id))
            for name in names where constants[name] == nil {
                if let kind = scope.kinds[name] {
                    guard kind == .constant, scope.imports[name] == nil,
                          let value = scope.values[name], let key = Key(value) else { return false }
                    constants[name] = key
                }
            }
            if constants.count == names.count { break }
            current = scope.parent
        }
        guard constants.count == names.count else { return false }
        var result: [Key:Destination] = [:]
        for (label, destination) in cases {
            let key: Key
            switch label {
            case .literal(let literal): key = literal
            case .member: return false
            case .constant(let name):
                guard let value = constants[name] else { return false }
                key = value
            }
            if result[key] == nil { result[key] = destination }
        }
        targets = result
        arena = scopes
        switch anchor {
        case .global: anchoredAtGlobal = true; anchorSlot = nil
        case .local(let slot): anchoredAtGlobal = false; anchorSlot = slot
        }
        guards = watches
        return true
    }
}

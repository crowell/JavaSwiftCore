// Read a short chain of ordinary data properties directly from a local or
// receiver. If a lookup requires guest code, execute the original instructions
// with their source locations, receiver and operand stack intact.
struct AccessPath {
    private enum Index { case slot(Int), literal(Int), member(Int,HeapStorage.MemberSite) }
    private enum Link { case member(HeapStorage.MemberSite), indexed(Index) }
    private static let lengthKey = Units("length".utf16)
    private let local: Int?
    private let links: [Link]
    let callee: Bool, length, cost: Int

    var singleLocalMember: (slot: Int, key: Units)? {
        guard let local, links.count == 1, case .member(let key) = links[0] else { return nil }
        return (local,key.key)
    }

    init?(_ code: [Instruction], at start: Int) {
        var pc = start
        switch code[pc] {
        case .thisValue: local = nil; pc += 1
        case .localValue(_,_,let i):
            guard pc+1 < code.count, case .read = code[pc+1] else { return nil }
            local = i
            pc += 2
        default: return nil
        }
        var links: [Link] = [], steps = 1, callee = false
        path: while links.count < 4 && pc < code.count {
            if case .memberValue(let site,let method) = code[pc], pc+2 < code.count {
                links.append(.member(HeapStorage.MemberSite(site)))
                steps += 1
                pc += 3
                if method { callee = true; break }
            } else {
                let index: Index, next: Int
                var indexCost = 2
                switch code[pc] {
                case .localValue(_,_,let slot) where pc+1 < code.count:
                    guard case .read = code[pc+1] else { break path }
                    if pc+4 < code.count, case .memberValue(let site,false) = code[pc+2], case .read = code[pc+4] {
                        index = .member(slot,HeapStorage.MemberSite(site)); next = pc+5; indexCost += 1
                    } else { index = .slot(slot); next = pc+2 }
                case .push(.number(let n)):
                    guard let i = Int(exactly:n), i >= 0 else { break path }
                    index = .literal(i); next = pc+1
                default: break path
                }
                guard next+1 < code.count, case .indexedValue = code[next], case .read = code[next+1] else { break }
                links.append(.indexed(index))
                steps += indexCost
                pc = next+2
            }
        }
        guard !links.isEmpty else { return nil }
        self.links = links
        self.callee = callee
        length = pc-start
        cost = steps
    }

    func read(valueAt: (Int) -> Value?, receiver: Value?, realm: JavaScriptRealm) -> (Value,Value)? {
        func member(_ base: Value, key: HeapStorage.MemberSite) -> Value? {
            if case .object(let id) = base {
                switch realm.heap.member(id,at:key,realm:realm.activeRealm) {
                case .value(let value): return value
                case .getter, .receiverField: return nil
                case nil: return realm.directDataProperty(id,key.key)
                }
            }
            if case .string(let text) = base, key.key == Self.lengthKey { return .number(Double(text.count)) }
            return nil
        }
        var value: Value
        if let local {
            guard let v = valueAt(local) else { return nil }
            value = v
        } else {
            guard let receiver else { return nil }
            value = receiver
        }
        var base = value
        for link in links {
            base = value
            switch link {
            case .member(let site):
                guard let next = member(value,key:site) else { return nil }
                value = next
            case .indexed(let index):
                let i: Int
                switch index {
                case .literal(let n): i = n
                case .member(let slot,let site):
                    guard let root = valueAt(slot), case .number(let n) = member(root,key:site),
                          let k = Int(exactly:n), k >= 0 else { return nil }
                    i = k
                case .slot(let slot):
                    guard case .number(let n) = valueAt(slot), let k = Int(exactly:n), k >= 0 else { return nil }
                    i = k
                }
                if case .string(let text) = value, i < text.count {
                    value = .string([text[i]])
                } else {
                    guard i < Int(UInt32.max), case .object(let id) = value,
                          let v = realm.heap.indexedValue(id,at:i,allowShared:false) else { return nil }
                    value = v
                }
            }
        }
        return (value,base)
    }
}

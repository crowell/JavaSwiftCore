enum BindingKey {
    case literal(Units), computed(Program)
    case builtinPrivate(Units)
}

indirect enum BindingPattern {
    case name(String), reference(Program)
    case fallback(BindingPattern, Program)
    case array([BindingPattern?], rest: BindingPattern?, source: Slice<Units>)
    case object([(BindingKey, BindingPattern)], rest: BindingPattern?)

    var names: [String] {
        switch self {
        case .reference: return []
        case .name(let n): return [n]
        case .fallback(let p, _): return p.names
        case .array(let items, let rest, _): return items.compactMap { $0 }.flatMap(\.names) + (rest?.names ?? [])
        case .object(let items, let rest): return items.flatMap { $0.1.names } + (rest?.names ?? [])
        }
    }
    var destructuresArguments: Bool {
        switch self {
        case .array, .object: return names.contains("arguments")
        case .fallback(let binding, _): return binding.destructuresArguments
        default: return false
        }
    }

    var hasExpression: Bool {
        switch self {
        case .reference: return true
        case .name: return false
        case .fallback: return true
        case .array(let items, let rest, _): return items.contains { $0?.hasExpression == true } || rest?.hasExpression == true
        case .object(let items, let rest):
            return items.contains { key, value in
                if case .computed = key { return true }
                return value.hasExpression
            } || rest?.hasExpression == true
        }
    }
}

struct Parameters {
    var prologue: Program?
    var items: [BindingPattern] = []
    var rest: BindingPattern?
    init(_ names: [String] = []) { items = names.map(BindingPattern.name) }
    var names: [String] { items.flatMap(\.names) + (rest?.names ?? []) }
    var count: Int { items.count + (rest == nil ? 0 : 1) }
    var length: Int { items.prefix { if case .fallback = $0 { return false }; return true }.count }
    var simple: Bool {
        rest == nil && items.allSatisfy { if case .name = $0 { return true }; return false }
    }
    var hasOnlyNamedParameters: Bool {
        if let rest { guard case .name = rest else { return false } }
        return items.allSatisfy { if case .name = $0 { true } else { false } }
    }
    var hasExpression: Bool { items.contains(where: \.hasExpression) || rest?.hasExpression == true }
}

final class ObjectPatternSource {
    let value: Value
    var excluded: Set<PropertyKey> = []
    init(_ value: Value) { self.value = value }
}

// Binding expressions are parsed before the surrounding operation is known.
// Rebase their local branches when emitting them into a suspendable guest frame.
extension Instruction {
    func relocated(by n: Int) -> Instruction {
        switch self {
        case .jump(let d): .jump(d + n)
        case .jumpIfFalse(let d): .jumpIfFalse(d + n)
        case .skipDefault(let d): .skipDefault(d + n)
        case .optionalBase(let d): .optionalBase(d + n)
        case .shortCircuit(let op, let d): .shortCircuit(op, d + n)
        case .logicalAssignment(let op, let d): .logicalAssignment(op, d + n)
        case .receiveAsyncDelegate(let d): .receiveAsyncDelegate(d + n)
        default: self
        }
    }
}

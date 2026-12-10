// A mapped arguments object shares selected indexed properties with a
// function's parameter bindings, even after the function returns.
final class ArgumentCell {
    var value: Value
    init(_ value: Value) { self.value = value }
}

// An ordinary function reuses this immutable layout on every call. Each
// activation still owns its values, including cells shared with arguments.
final class SimpleActivation {
    let kinds: [Units: BindingKind]
    let slots: [Units:Int]
    let parameterSlots: [Int]
    let restSlot: Int?
    let initialValues: ScopeValues

    init(parameters: Parameters, bindings: [Units: BindingKind]) {
        let names = parameters.names.map { Units($0.utf16) }
        var kinds = bindings
        for key in names { kinds[key] = .variable }
        let slots = Dictionary(uniqueKeysWithValues:kinds.keys.enumerated().map { ($0.element,$0.offset) })
        self.kinds = kinds
        self.slots = slots
        parameterSlots = names.prefix(parameters.items.count).map { slots[$0]! }
        if case .name(let name) = parameters.rest { restSlot = slots[Units(name.utf16)] }
        else { restSlot = nil }
        var values = ScopeValues(slots:slots)
        for (key, kind) in bindings where kind == .variable { values[key] = .undefined }
        initialValues = values
    }

    func scope(parent: ScopeHandle, hasWith: Bool, arguments: [Value]) -> Scope {
        var values = initialValues
        for (i, slot) in parameterSlots.enumerated() {
            values[slot:slot] = i < arguments.count ? arguments[i] : .undefined
        }
        return Scope(parent:parent, hasWith:hasWith, kinds:kinds, values:values)
    }

    func initializeRest(in realm: JavaScriptRealm, environment: ScopeHandle, arguments: [Value]) {
        guard let restSlot else { return }
        let rest = realm.makeArray(Array(arguments.dropFirst(parameterSlots.count)))
        realm.scopes[environment].values[slot:restSlot] = rest
    }

    func writableSlot(for key: Units) -> Int? {
        let kind = kinds[key]
        return kind == .variable || kind == .mutable ? slots[key] : nil
    }
}

struct ScopeValues {
    final class Layout {}
    let layout: Layout?
    private let slots: [Units:Int]
    private var locals: [Value?]
    private var entries: [Units: Value] = [:]
    private var parameters: [Units: ArgumentCell] = [:]

    init(slots: [Units:Int] = [:]) {
        layout = slots.isEmpty ? nil : Layout()
        self.slots = slots
        locals = Array(repeating:nil,count:slots.count)
    }

    func localOffset(_ key: Units) -> Int? { parameters.isEmpty ? slots[key] : nil }

    func readLocal(_ offset: Int, layout expected: Layout) -> Value? {
        guard layout === expected, parameters.isEmpty else { return nil }
        return locals[offset]
    }

    subscript(slot i: Int) -> Value? {
        get { locals.indices.contains(i) ? locals[i] : nil }
        set { locals[i] = newValue }
    }

    subscript(_ name: Units) -> Value? {
        get {
            if !parameters.isEmpty, let cell = parameters[name] { return cell.value }
            if !slots.isEmpty, let i = slots[name] { return locals[i] }
            return entries[name]
        }
        set {
            if let cell = parameters[name], let newValue { cell.value = newValue }
            else {
                if !parameters.isEmpty { parameters[name] = nil }
                if !slots.isEmpty, let i = slots[name] { locals[i] = newValue }
                else { entries[name] = newValue }
            }
        }
    }

    subscript(_ name: String) -> Value? {
        get { self[Units(name.utf16)] }
        set { self[Units(name.utf16)] = newValue }
    }

    mutating func restoreRegisterLocals(_ values: [Value?]) {
        precondition(locals.count == values.count)
        locals = values
    }

    mutating func clear(_ slots: [Int]) {
        for slot in slots { locals[slot] = nil }
    }

    func visitValues(_ visit: (Value) -> Void) {
        for case let value? in locals { visit(value) }
        entries.values.forEach(visit)
        for cell in parameters.values { visit(cell.value) }
    }

    mutating func mapParameter(_ name: Units, to cell: ArgumentCell) {
        parameters[name] = cell
    }
}

extension JavaScriptRealm {
    func argumentsObject(_ args: [Value], function: Value, parameters: Parameters, strict: Bool, scope: ScopeHandle) -> Value {
        var obj = HeapObject(prototype: prototypes["Object"], argumentMap: [:])
        let mapped = parameters.simple && !strict
        for (index, value) in args.enumerated() {
            let key = indexedKey(index)
            obj.set(key, value)
            if mapped { obj.argumentMap?[key] = ArgumentCell(value) }
        }
        obj.hidden("length", .number(Double(args.count)))
        if mapped {
            obj.hidden("callee", function)
            var seen: Set<Units> = []
            for (index, name) in parameters.names.enumerated().reversed() {
                let key = Units(name.utf16)
                if seen.insert(key).inserted, let cell = obj.argumentMap?[indexedKey(index)] {
                    scopes[scope].values.mapParameter(key, to: cell)
                }
            }
        } else {
            let callee = Units("callee".utf16), poison = builtin("%ThrowTypeError%")
            obj.hidden("callee", .undefined)
            obj.permanent.insert(callee)
            obj.accessors[callee] = Accessor(getter: poison, setter: poison)
        }
        let iterator = PropertyKey.symbol(.wellKnown("iterator"))
        obj.set(iterator, builtin("Array.prototype.values"))
        obj.nonEnumerable.insert(iterator)
        return allocate(obj)
    }
}

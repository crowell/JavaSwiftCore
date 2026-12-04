enum ClassMember {
    case method(FunctionCode, PropertyForm)
    case field(FunctionCode?)
    case block(FunctionCode)
}

enum PrivateKind { case field, instanceMethod, staticMethod }

struct PrivateName: Hashable {
    let environment: ScopeHandle
    let spelling: Units
}

enum PrivateElement {
    case field(Value), method(Value), accessor(Accessor)
}

struct ClassElements {
    enum Initializer {
        case field(PropertyKey, PrivateName?, Value?)
        case block(Value)
    }
    var methods: [PrivateName: PrivateElement] = [:]
    var initializers: [Initializer] = []
}

final class ClassDefinition {
    let prototype: Int
    let derived: Bool
    let environment: ScopeHandle
    var instance = ClassElements()
    var statics = ClassElements()
    // JSC installs a computed class name after static initialization unless
    // initialization has already materialized the constructor's name property.
    var pendingComputedName: Units?

    init(prototype: Int, derived: Bool, environment: ScopeHandle) {
        self.prototype = prototype
        self.derived = derived
        self.environment = environment
    }
}

// Arrow functions retain the same this binding, even if created before super().
final class CallBinding {
    var receiver: Value?
    let newTarget: Value
    let function: Int?
    let home: Int?
    init(_ receiver: Value?, newTarget: Value = .undefined, function: Int? = nil, home: Int? = nil) {
        self.receiver = receiver
        self.newTarget = newTarget
        self.function = function
        self.home = home
    }
    func thisValue(in realm: JavaScriptRealm) throws -> Value {
        guard let receiver else {
            throw GuestThrow(value:realm.newError("ReferenceError",message:Units("'super()' must be called in derived constructor before accessing |this| or returning non-object.".utf16)))
        }
        return receiver
    }
}

extension JavaScriptRealm {
    func initializeElements(_ elements: ClassElements, on receiver: Value, superSource: String? = nil) throws {
        guard let id = objectID(receiver) else { throw Problem.js("TypeError") }
        let context = superSource.map { " (evaluating '" + $0 + "')" } ?? ""
        for (key, slot) in elements.methods {
            guard heap[id].privateElements[key] == nil else { throw typeError("Cannot install same private methods on object more than once" + context) }
            heap[id].privateElements[key] = slot
        }
        for initializer in elements.initializers {
            switch initializer {
            case .block(let fn): _ = try invokeCallback(fn, receiver: receiver, arguments: [])
            case .field(let name, let key, let fn):
                let value = try fn.map { try invokeCallback($0, receiver: receiver, arguments: []) } ?? .undefined
                if let key {
                    guard heap[id].privateElements[key] == nil else { throw typeError("Cannot redefine existing private field" + context) }
                    heap[id].privateElements[key] = .field(value)
                } else { try createDataProperty(id, name, value) }
            }
        }
    }

    private func privateSlot(_ base: Value, _ key: PrivateName, source: Slice<Units>?) throws -> (Int,PrivateElement) {
        if let id = objectID(base), let element = heap[id].privateElements[key] { return (id,element) }
        let kind = scopes[key.environment].privateNames[key.spelling]
        if kind == .staticMethod { throw typeError("Cannot access static private method or accessor") }
        if base.same(.null) || base.same(.undefined) { throw nullPropertyError(base,source) }
        let context = source.map { " (evaluating '" + String(decoding:$0,as:UTF16.self) + "')" } ?? ""
        let message = kind == .instanceMethod ? "Cannot access private method or acessor" : "Cannot access invalid private field"
        throw typeError(message + context)
    }

    func readPrivate(_ base: Value, _ key: PrivateName, source: Slice<Units>?) throws -> Value {
        let (_,slot) = try privateSlot(base,key,source:source)
        switch slot {
        case .field(let v), .method(let v): return v
        case .accessor(let a):
            guard !a.getter.same(.undefined) else { throw typeError("Trying to access an undefined private getter") }
            return try invokeCallback(a.getter, receiver: base, arguments: [])
        }
    }

    func writePrivate(_ base: Value, _ key: PrivateName, _ value: Value, source: Slice<Units>?) throws {
        let (id,slot) = try privateSlot(base,key,source:source)
        switch slot {
        case .field: heap[id].privateElements[key] = .field(value)
        case .method: throw typeError("Trying to access an undefined private setter")
        case .accessor(let a):
            guard !a.setter.same(.undefined) else { throw typeError("Trying to access an undefined private setter") }
            _ = try invokeCallback(a.setter, receiver: base, arguments: [value])
        }
    }
}

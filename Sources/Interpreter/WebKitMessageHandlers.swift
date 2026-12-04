#if os(macOS)
import Foundation

/// Bind the names registered in this WKContentWorld. A saved handler retains its
/// registration identifier even when the application reuses its name.
final class WebKitMessageHandlers {
    typealias Reply = (NSArray?, String?, Bool) -> Void

    private let realm: JavaScriptRealm
    private let namespace: Int
    private let handlers: Int
    private let prototype: Int
    private var bindings: [Units: (registration: UInt64, object: Int)] = [:]
    private var registrations: [Int: UInt64] = [:]
    private var pending = Set<Int>()
    private var installed = false

    init(realm: JavaScriptRealm, permitsAccess: @escaping () -> Bool, legacy: Bool,
         post: @escaping (UInt64, Bool, Value) throws -> Value) {
        self.realm = realm
        namespace = realm.objectID(realm.allocate(HeapObject(prototype: realm.prototypes["Object"])))!
        handlers = realm.objectID(realm.allocate(HeapObject(prototype: realm.prototypes["Object"])))!
        prototype = realm.objectID(realm.allocate(HeapObject(prototype: realm.prototypes["Object"])))!
        let getter = realm.nativeClosure(length: 0, name: "get messageHandlers", capturedValues: [.object(handlers)]) { [weak self] _, receiver, _ in
            guard let self, receiver.same(.object(self.namespace)) else { throw Problem.js("TypeError") }
            return permitsAccess() ? .object(self.handlers) : .null
        }
        let key = Units("messageHandlers".utf16)
        realm.heap[namespace].set(key, .undefined)
        realm.heap[namespace].accessors[key] = Accessor(getter: getter, setter: .undefined)
        realm.setTag(namespace, "WebKitNamespace")
        realm.setTag(handlers, "UserMessageHandlersNamespace")
        realm.setTag(prototype, "UserMessageHandler")
        for name in legacy ? ["postMessage", "postLegacySynchronousMessage"] : ["postMessage"] {
            let sync = name == "postLegacySynchronousMessage"
            let function = realm.nativeClosure(length: 1, name: name, capturedValues: []) { [weak self] realm, receiver, args in
                guard let self, let id = realm.objectID(receiver), let registration = self.registrations[id],
                      let message = args.first else {
                    if sync { throw Problem.js("TypeError") }
                    let promise = realm.newPromise()
                    realm.settle(realm.objectID(promise)!, PromiseOutcome(value: realm.newError("TypeError", detail: nil), rejected: true))
                    return promise
                }
                return try post(registration, sync, message)
            }
            realm.heap[prototype].set(Units(name.utf16), function)
        }
    }

    func update(_ entries: NSArray, exposed: Bool) {
        var names = Set<Units>()
        for case let pair as NSArray in entries {
            guard pair.count == 2, let name = pair[0] as? NSString, let number = pair[1] as? NSNumber else { continue }
            let key = Units((0..<name.length).map { name.character(at: $0) })
            names.insert(key)
            let registration = number.uint64Value
            if bindings[key]?.registration == registration { continue }
            let object = realm.allocate(HeapObject(prototype: prototype))
            let id = realm.objectID(object)!
            bindings[key] = (registration, id)
            registrations[id] = registration
            // WebKit's UserMessageHandlersNamespace does not enumerate registered names.
            realm.heap[handlers].set(key, object)
            realm.heap[handlers].nonEnumerable.insert(key)
            realm.heap[handlers].readOnly.insert(key)
        }
        for key in bindings.keys.filter({ !names.contains($0) }) {
            realm.heap[handlers].remove(key)
            bindings.removeValue(forKey: key)
        }
        let key = Units("webkit".utf16)
        if exposed && !installed && realm.heap[realm.global].values[key] == nil {
            realm.heap[realm.global].set(key, .object(namespace))
            realm.heap[realm.global].readOnly.insert(key)
            realm.heap[realm.global].permanent.insert(key)
            installed = true
        } else if !exposed && installed {
            realm.heap[realm.global].remove(key)
            installed = false
        }
    }

    func track(_ promise: Int) { pending.insert(promise) }
    func contains(_ promise: Int) -> Bool { pending.contains(promise) }
    func finish(_ promise: Int) { pending.remove(promise) }

    func trace(_ trace: HeapTrace) {
        trace.object(namespace)
        trace.object(handlers)
        trace.object(prototype)
        pending.forEach(trace.object)
    }

    func swept(_ live: Set<Int>) {
        registrations = registrations.filter { live.contains($0.key) }
    }
}
#endif

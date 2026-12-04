// Test objects exposed by the WebKit shell to exercise host property semantics.
extension JavaScriptRealm {
    func makeCustomPropertyObject(_ factory: String) -> Value {
        let dynamic = factory.contains("TestGetterSetter")
        let holder = allocate(HeapObject(prototype:dynamic ? prototypes["Object"] : nil))
        guard let id = objectID(holder) else { return holder }

        func add(_ name: String, data: Bool = false, writable: Bool = true, hasSetter: Bool = true, enumerable: Bool = true) {
            let key = PropertyKey.string(Units(name.utf16))
            let getter = nativeClosure(length:0, name:"get " + name, capturedValues:[]) { realm, receiver, _ in
                switch name {
                case "customValue2":
                    guard let owner = realm.objectID(receiver) else { return .undefined }
                    return realm.heap[owner].values[Units("value2".utf16)] ?? .undefined
                case "customValueGlobalObject", "customAccessorGlobalObject": return .object(realm.global)
                case "testStaticAccessor", "testStaticAccessorDontEnum", "testStaticAccessorReadOnly":
                    guard let object = realm.objectID(receiver) else { throw realm.typeError("Type error") }
                    return realm.heap[object].values[Units("testField".utf16)] ?? .undefined
                case "testStaticValue", "testStaticValueNoSetter", "testStaticValueReadOnly", "testStaticValueSetFlag":
                    return .undefined
                default: return receiver
                }
            }
            var setter = Value.undefined
            if hasSetter {
                setter = nativeClosure(length:1, name:"set " + name, capturedValues:[]) { realm, receiver, args in
                    let value = args.first ?? .undefined
                    switch name {
                    case "customValue2", "testStaticValue", "testStaticValueSetFlag":
                        guard let owner = realm.objectID(receiver) else { throw realm.typeError("Type error") }
                        let field = name == "customValue2" ? "value2" : name == "testStaticValue" ? name : "testStaticValueSetterCalled"
                        realm.heap[owner].set(Units(field.utf16), name == "testStaticValueSetFlag" ? .bool(true) : value)
                    case "testStaticAccessor", "testStaticAccessorDontEnum":
                        guard let owner = realm.objectID(receiver) ?? realm.prototype(of:receiver) else { throw realm.typeError("Type error") }
                        realm.heap[owner].set(Units("testField".utf16),value)
                    case "customFunction":
                        if realm.isCallable(value) { _ = try realm.invokeCallback(value, receiver:.undefined, arguments:[]) }
                    default:
                        guard let result = realm.objectID(value) else { return data ? .bool(false) : .undefined }
                        let propertyValue = name.hasSuffix("GlobalObject") ? Value.object(realm.global) : receiver
                        try realm.setProperty(result,Units("result".utf16),propertyValue)
                    }
                    return data ? .bool(true) : .undefined
                }
            }
            heap[id].set(key,.undefined)
            heap[id].accessors[key] = Accessor(getter:getter,setter:setter,isHostValue:data)
            if !enumerable { heap[id].nonEnumerable.insert(key) }
            if data && !writable { heap[id].readOnly.insert(key) }
        }
        if dynamic {
            add("customValue",data:true)
            add("customValue2",data:true)
            add("customAccessor")
            add("customValueGlobalObject",data:true)
            add("customAccessorGlobalObject")
            add("customValueNoSetter",data:true,hasSetter:false)
            add("customAccessorReadOnly",hasSetter:false)
            add("customFunction")
        } else if factory == "DollarVM.createStaticCustomAccessor" {
            add("testStaticAccessor")
            add("testStaticAccessorDontEnum",enumerable:false)
            add("testStaticAccessorReadOnly",hasSetter:false,enumerable:false)
            let key = PropertyKey.string(Units("thinAirCustomGetter".utf16))
            let getter = nativeClosure(length:0,name:"get thinAirCustomGetter",capturedValues:[]) { realm, receiver, _ in
                guard let object = realm.objectID(receiver) else { throw realm.typeError("Type error") }
                return realm.heap[object].values[Units("testField".utf16)] ?? .undefined
            }
            heap[id].virtualGetter = (key,getter)
        } else {
            add("testStaticValue",data:true)
            add("testStaticValueNoSetter",data:true,hasSetter:false,enumerable:false)
            add("testStaticValueReadOnly",data:true,writable:false,hasSetter:false,enumerable:false)
            add("testStaticValueSetFlag",data:true)
        }
        return holder
    }
}

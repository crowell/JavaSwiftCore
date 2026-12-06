extension JavaScriptRealm {
    func wasmModuleObject(_ bytes: [UInt8], prototype: Int?) throws -> Value {
        do { return allocate(try HeapObject(slots: .init(wasmModule:WasmModuleData(bytes,features:wasmFeatures)),prototype:prototype)) }
        catch let error as WasmBinaryError {
            let prefix = error.isValidation && error.function != nil ? "WebAssembly.Module doesn't validate: " :
                "WebAssembly.Module doesn't parse at byte " + String(error.position) + ": "
            let diagnostic = prefix + error.reason + (error.function.map { ", in function at index " + String($0) } ?? "")
            throw GuestThrow(value:newError("WebAssembly.CompileError",message:Units((diagnostic+wasmCallSite).utf16)))
        }
    }

    func wasmInstanceObject(_ module: WasmModuleData, imports: Value, prototype: Int?) throws -> Value {
        guard imports.same(.undefined) || objectID(imports) != nil else { throw typeError("import object must be an Object") }
        let state = WasmInstance(module)
        let instance = allocate(HeapObject(slots: .init(wasmInstance:state),prototype:prototype))
        guard let id = objectID(instance) else { throw InterpreterFault.invalidProgram }
        func linkError(_ message: String) -> GuestThrow {
            GuestThrow(value:newError("WebAssembly.LinkError",message:Units(message.utf16)))
        }
        func compatible(_ required: WasmLimits, current: Int, actual: WasmLimits) -> Bool {
            guard required.shared == actual.shared, current >= required.minimum else { return false }
            if let max = required.maximum { return actual.maximum.map { $0 <= max } ?? false }
            return true
        }
        func constant(_ expression: WasmConstant) throws -> WasmValue {
            do { return try state.eval(expression,realm:self) }
            catch let trap as WasmTrap {
                throw GuestThrow(value:newError("WebAssembly.RuntimeError",message:Units(("couldn't evaluate constant expression: " + trap.message).utf16)))
            }
        }
        func wrapper(_ index: Int) throws -> Value {
            let address = WasmFunctionAddress(instance:id,index:index)
            let signature = try module.signature(module.functions[index])
            let value = nativeClosure(length:signature.parameters.count,name:String(index),capturedValues:[instance]) { realm,_,args in
                try realm.wasmInvoke(address,arguments:args)
            }
            if let fn = objectID(value) { heap[fn].wasmFunction = address }
            return value
        }
        for entry in module.imports {
            if imports.same(.undefined) { throw typeError("import object must be an Object") }
            let ns = try property(imports,Units(entry.module.utf16))
            guard objectID(ns) != nil else { throw typeError("import module must be an Object") }
            let value = try property(ns,Units(entry.name.utf16)), object = objectID(value)
            switch entry.external {
            case .function(let t):
                guard isCallable(value) else { throw linkError("imported function must be callable") }
                let index = state.functions.count
                state.imports.append(value)
                if let addr = object.flatMap({heap[$0].wasmFunction}), let owner = heap[addr.instance].wasmInstance {
                    guard owner.module.subtype(.ref(.defined(owner.module.functions[addr.index]),nullable:false),of:.ref(.defined(t),nullable:false),in:module) else { throw linkError("imported function " + entry.module + ":" + entry.name + " signature doesn't match the provided WebAssembly function's signature" + wasmCallSite) }
                    state.functions.append(value)
                } else { state.functions.append(try wrapper(index)) }
            case .tag(let t):
                let parameters = try module.signature(t).parameters
                guard let object, let actual = heap[object].wasmTag, actual.count == parameters.count,
                      zip(actual,parameters).allSatisfy({ left,right in
                          module.subtype(right,of:left,in:heap[object].wasmTagModule) && (heap[object].wasmTagModule ?? module).subtype(left,of:right,in:module)
                      }) else { throw linkError("imported WebAssembly.Tag type mismatch") }
                state.tags.append(heap[object].wasmTagIdentity ?? object)
            case .memory(let limits):
                guard let object, let m = heap[object].wasmMemory,
                      try compatible(limits,current:m.storage(self).count/WasmMemory.pageSize,actual:m.limits) else { throw linkError("imported Memory doesn't match the module's requirements") }
                state.memories.append(object)
            case .table(let required):
                guard let object, let t = heap[object].wasmTable, module.subtype(required.element,of:t.descriptor.element,in:t.module),
                      (t.module ?? module).subtype(t.descriptor.element,of:required.element,in:module),
                      compatible(required.limits,current:t.entries.count,actual:t.descriptor.limits) else { throw linkError("imported Table doesn't match the module's requirements") }
                state.tables.append(object)
            case .global(let g):
                if let object, let global = heap[object].wasmGlobal {
                    guard g.mutable == global.descriptor.mutable, (global.module ?? module).subtype(global.descriptor.type,of:g.type,in:module),
                          !g.mutable || module.subtype(g.type,of:global.descriptor.type,in:global.module) else { throw linkError("imported Global type mismatch") }
                    state.globals.append(object)
                } else {
                    guard !g.mutable else { throw linkError("mutable global import requires a WebAssembly.Global") }
                    switch (g.type,value) {
                    case (.i64,.bigint),(.i32,.number),(.f32,.number),(.f64,.number),(.ref,_): break
                    default: throw linkError("imported global must be a value of the declared type")
                    }
                    let initial = try g.type.convert(value,in:self,module:module)
                    let ident = heap.count
                    _ = allocate(HeapObject(slots: .init(wasmGlobal:WasmGlobal(g,initial)),prototype:prototypes["WebAssembly.Global"]))
                    heap[ident].wasmGlobal?.module = module
                    state.globals.append(ident)
                }
            }
        }
        for i in module.importedFunctions..<module.functions.count { state.functions.append(try wrapper(i)) }
        for descriptor in module.memories.dropFirst(module.importedMemories) {
            let m = try WasmMemory(descriptor,realm:self), ident = heap.count
            _ = allocate(HeapObject(slots: .init(wasmMemory:m),prototype:prototypes["WebAssembly.Memory"]))
            state.memories.append(ident)
        }
        for type in module.tags.dropFirst(module.importedTags) {
            let id = heap.count
            _ = allocate(HeapObject(slots: .init(wasmTagModule:module,wasmTag:try module.signature(type).parameters),prototype:prototypes["WebAssembly.Tag"]))
            state.tags.append(id)
        }
        for (descriptor,initial) in zip(module.tables.dropFirst(module.importedTables),module.initialTables) {
            let value = try initial.flatMap { try constant($0).reference } ?? .null
            let t = try WasmTable(descriptor,value:value), ident = heap.count
            t.module = module
            _ = allocate(HeapObject(slots: .init(wasmTable:t),prototype:prototypes["WebAssembly.Table"]))
            state.tables.append(ident)
        }
        for (g,expr) in zip(module.globals.dropFirst(module.importedGlobals),module.initialGlobals) {
            let value = try constant(expr), ident = heap.count
            _ = allocate(HeapObject(slots: .init(wasmGlobal:WasmGlobal(g,value)),prototype:prototypes["WebAssembly.Global"]))
            heap[ident].wasmGlobal?.module = module
            state.globals.append(ident)
        }
        do {
            for segment in module.elements {
                let values = try segment.items.map { try constant($0).reference ?? .null }
                if let index = segment.table, let offset = segment.offset, let t = heap[state.tables[index]].wasmTable {
                    let destination = try wasmRange(constant(offset).index,values.count,limit:t.entries.count,message:"Out of bounds table access")
                    t.entries.replaceSubrange(destination,with:values)
                    state.elements.append([])
                } else { state.elements.append(segment.declarative ? [] : values) }
            }
            for segment in module.data {
                if let index = segment.memory, let offset = segment.offset, let m = heap[state.memories[index]].wasmMemory {
                    let store = try m.storage(self)
                    let destination = try wasmRange(constant(offset).index,segment.bytes.count,limit:store.count,message:"Out of bounds memory access")
                    try store.replace(destination,with:Array(segment.bytes))
                    state.data.append([])
                } else { state.data.append(segment.bytes) }
            }
        } catch let trap as WasmTrap { throw GuestThrow(value:newError("WebAssembly.RuntimeError",message:Units(trap.message.utf16))) }
        var exports = HeapObject()
        for item in module.exports {
            let v: Value
            switch item.kind {
            case 0: v = state.functions[item.index]
            case 1: v = .object(state.tables[item.index])
            case 2: v = .object(state.memories[item.index])
            case 3: v = .object(state.globals[item.index])
            default:
                let tag = state.tags[item.index]
                v = allocate(HeapObject(slots: .init(wasmTagIdentity:tag,wasmTagModule:heap[tag].wasmTagModule,wasmTag:heap[tag].wasmTag),prototype:prototypes["WebAssembly.Tag"]))
            }
            let key = Units(item.name.utf16)
            exports.set(key,v); exports.readOnly.insert(key); exports.permanent.insert(key)
        }
        exports.extensible = false
        state.exports = allocate(exports)
        if let start = module.start { _ = try invokeCallback(state.functions[start],receiver:.undefined,arguments:[]) }
        return instance
    }
}

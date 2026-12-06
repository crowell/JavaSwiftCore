let wasmErrors = Set(["WebAssembly.CompileError","WebAssembly.LinkError","WebAssembly.RuntimeError","WebAssembly.SuspendError"])
let wasmConstructors = Set(["WebAssembly.Module","WebAssembly.Instance","WebAssembly.Global","WebAssembly.Table","WebAssembly.Memory","WebAssembly.Tag","WebAssembly.Exception"]).union(wasmErrors)
struct WasmException {
    let tag: Int, arguments: [WasmValue]
}
extension JavaScriptRealm {
    func installWebAssembly() {
        var ns = HeapObject(prototype:prototypes["Object"])
        for key in ["CompileError","Exception","Global","Instance","LinkError","Memory","Module","RuntimeError","Table","Tag","compile","instantiate","validate","SuspendError"] {
            let name = "WebAssembly."+key
            ns.hidden(key,builtin(name))
            if wasmErrors.contains(name) {
                let proto = installPrototype(name,parent:prototypes["Error"],global:false)
                heap[proto].hidden("name",.string(Units(key.utf16)))
                heap[proto].hidden("message",.string([]))
                continue
            }
            guard wasmConstructors.contains(name) else { continue }
            let proto = installPrototype(name,parent:prototypes[key == "Exception" ? "Error" : "Object"],global:false)
            var methods: [String] = [], getters: [String] = []
            switch key {
            case "Module":
                if let ctor = objectID(builtin(name)) {
                    for k in ["customSections","imports","exports"] { heap[ctor].hidden(k,builtin(name+"."+k)) }
                }
            case "Instance": getters = ["exports"]
            case "Table": getters = ["length"]; methods = ["grow","get","set","type"]
            case "Global": getters = ["value"]; methods = ["valueOf","type"]
            case "Memory": getters = ["buffer"]; methods = ["grow","type"] + (wasmMemoryBufferAPIs ? ["toFixedLengthBuffer","toResizableBuffer"] : [])
            case "Tag": methods = ["type"]
            case "Exception": methods = ["getArg","is"]
            default: break
            }
            for k in methods { heap[proto].hidden(k,builtin(name+".prototype."+k)) }
            for k in getters { installGetter(proto,key:.string(Units(k.utf16)),native:name+".prototype.get "+k) }
            if key == "Global" { heap[proto].accessors[Units("value".utf16)]?.setter = builtin(name+".prototype.set value") }
            setTag(proto,name)
        }
        let special = allocate(HeapObject(slots: .init(wasmTag:[.externref]),prototype:prototypes["WebAssembly.Tag"]))
        realmRecords[activeRealm].wasmJSTag = objectID(special)
        ns.hidden("JSTag",special)
        let id = heap.count
        _ = allocate(ns); setTag(id,"WebAssembly"); heap[global].hidden("WebAssembly",.object(id))
    }

    private func wasmBytes(_ value: Value) throws -> [UInt8] {
        guard let id = objectID(value) else { throw typeError("first argument must be an ArrayBufferView or an ArrayBuffer") }
        if let view = heap[id].view {
            guard let count = view.byteCount else { throw typeError("ArrayBufferView is detached or out of bounds") }
            return try view.store.bytes(in:view.offset..<view.offset+count)
        }
        guard let store = heap[id].byteStore else { throw typeError("first argument must be an ArrayBufferView or an ArrayBuffer") }
        guard !store.detached else { throw typeError("ArrayBuffer is detached") }
        return try store.bytes(in:0..<store.count)
    }
    private func wasmIndex(_ value: Value) throws -> Int {
        let n = try numberValue(value).rounded(.towardZero)
        guard let i = UInt32(exactly:n) else { throw typeError("value must be an unsigned long") }
        return Int(i)
    }
    private func wasmName(_ value: Value) throws -> WasmType {
        let s = try textValue(value)
        guard let type = WasmType(spelling:String(decoding:s,as:UTF16.self)) else { throw typeError("unknown WebAssembly value type") }
        return type
    }
    private func wasmDescriptor(_ entries: [(String,Value)]) -> Value {
        var obj = HeapObject(prototype:prototypes["Object"])
        for (name,value) in entries { obj.set(Units(name.utf16),value) }
        return allocate(obj)
    }
    private func wasmExternalType(_ external: WasmExternal, module: WasmModuleData) throws -> Value {
        func typeName(_ t: WasmType) -> Value { .string(Units(t.name.utf16)) }
        switch external {
        case .function(let index):
            let signature = try module.signature(index)
            return wasmDescriptor([("parameters",makeArray(signature.parameters.map(typeName))),("results",makeArray(signature.results.map(typeName)))])
        case .tag: return .undefined
        case .global(let g): return wasmDescriptor([("mutable",.bool(g.mutable)),("value",typeName(g.type))])
        case .table(let t):
            var fields: [(String,Value)] = t.limits.maximum.map { [("maximum",.number(Double($0)))] } ?? []
            fields += [("minimum",.number(Double(t.limits.minimum))),("element",typeName(t.element))]
            return wasmDescriptor(fields)
        case .memory(let m):
            var fields: [(String,Value)] = m.maximum.map { [("maximum",.number(Double($0)))] } ?? []
            fields += [("minimum",.number(Double(m.minimum))),("shared",.bool(m.shared))]
            return wasmDescriptor(fields)
        }
    }
    private func wasmLimits(_ desc: Value, memory: Bool) throws -> WasmLimits {
        let address = try property(desc,Units("address".utf16))
        if !address.same(.undefined), try textValue(address) != Units("i32".utf16) {
            throw typeError("unsupported WebAssembly address type")
        }
        let initial = try property(desc,Units("initial".utf16)), minimum = try property(desc,Units("minimum".utf16))
        guard initial.same(.undefined) || minimum.same(.undefined) else { throw typeError("initial and minimum cannot both be specified") }
        let lo = try wasmIndex(initial.same(.undefined) ? minimum : initial)
        let max = try property(desc,Units("maximum".utf16))
        let hi = try max.same(.undefined) ? nil : wasmIndex(max)
        let shared = try memory && property(desc,Units("shared".utf16)).booleanValue(in:self)
        guard hi.map({lo <= $0}) ?? true, !memory || (hi ?? lo) <= 65536 else { throw rangeError("invalid WebAssembly limits") }
        guard !shared || hi != nil else { throw typeError("shared WebAssembly.Memory requires a maximum") }
        return WasmLimits(minimum:lo,maximum:hi,shared:shared)
    }

    func wasmConstruct(_ name: String, args: [Value], target: Value) throws -> Value {
        let a = args.first ?? .undefined, b = args.dropFirst().first ?? .undefined
        if name == "WebAssembly.Module" { try checkWasmCompilationPolicy() }
        let proto = try constructorPrototype(target,default:name)
        switch name {
        case "WebAssembly.Module": return try wasmModuleObject(wasmBytes(a),prototype:proto)
        case "WebAssembly.Instance":
            guard let module = objectID(a).flatMap({heap[$0].wasmModule}) else { throw typeError("first argument must be a WebAssembly.Module") }
            return try wasmInstanceObject(module,imports:b,prototype:proto)
        case "WebAssembly.Exception":
            guard let tag = objectID(a), let types = heap[tag].wasmTag else { throw typeError("first argument must be a WebAssembly.Tag") }
            let identity = heap[tag].wasmTagIdentity ?? tag
            if realmRecords.contains(where:{ $0.wasmJSTag == identity }) { throw typeError("cannot construct a WebAssembly.Exception with JSTag") }
            guard objectID(b) != nil else { throw typeError("exception payload must be an object") }
            let iterator = try iteration(b,keys:false)
            var values: [Value] = []
            while let v = try next(iterator) {
                guard values.count < 1_000_000 else { throw Problem.limit("WebAssembly exception payload") }
                values.append(v)
            }
            guard values.count == types.count else { throw typeError("incorrect number of exception arguments") }
            let payload = try zip(types,values).map { try $0.convert($1,in:self,module:heap[tag].wasmTagModule) }
            return allocate(HeapObject(slots: .init(wasmException:WasmException(tag:identity,arguments:payload)),prototype:proto))
        default: break
        }
        guard objectID(a) != nil else { throw typeError("WebAssembly descriptor must be an object") }
        switch name {
        case "WebAssembly.Memory":
            return allocate(try HeapObject(slots: .init(wasmMemory:WasmMemory(wasmLimits(a,memory:true),realm:self)),prototype:proto))
        case "WebAssembly.Global":
            let mutable = try property(a,Units("mutable".utf16)).booleanValue(in:self)
            let type = try wasmName(property(a,Units("value".utf16)))
            let initial = try b.same(.undefined) && type != .externref ? WasmValue.zero(type) : type.convert(b,in:self)
            return allocate(HeapObject(slots: .init(wasmGlobal:WasmGlobal(WasmGlobalType(type:type,mutable:mutable),initial)),prototype:proto))
        case "WebAssembly.Table":
            let type = try wasmName(property(a,Units("element".utf16)))
            guard type.reference else { throw typeError("invalid WebAssembly.Table element type") }
            let limits = try wasmLimits(a,memory:false)
            let initial = args.count < 2 ? (type == .funcref ? Value.null : .undefined) : b
            let value = try type.convert(initial,in:self).reference ?? .null
            return allocate(try HeapObject(slots: .init(wasmTable:WasmTable(WasmTableType(element:type,limits:limits),value:value)),prototype:proto))
        case "WebAssembly.Tag":
            let params = try property(a,Units("parameters".utf16)), it = try iteration(params,keys:false)
            var types: [WasmType] = []
            while let v = try next(it) {
                guard types.count < 100_000 else { throw rangeError("Too many WebAssembly.Tag parameters") }
                types.append(try wasmName(v))
            }
            return allocate(HeapObject(slots: .init(wasmTag:types),prototype:proto))
        default: throw InterpreterFault.invalidProgram
        }
    }

    func wasmMethod(_ name: String, receiver: Value, args: [Value]) throws -> Value {
        let a = args.first ?? .undefined, b = args.dropFirst().first ?? .undefined
        let key = String(name.split(separator:".").last ?? "")
        func text(_ s: String) -> Value { .string(Units(s.utf16)) }
        if name == "WebAssembly.validate" {
            let bytes = try wasmBytes(a)
            do { _ = try WasmModuleData(bytes,features:wasmFeatures); return .bool(true) } catch is WasmBinaryError { return .bool(false) }
        }
        if name == "WebAssembly.compile" || name == "WebAssembly.instantiate" {
            let promise = newPromise()
            guard let promiseID = objectID(promise) else { throw InterpreterFault.invalidProgram }
            let instantiate = name == "WebAssembly.instantiate", existing = instantiate ? objectID(a).flatMap {heap[$0].wasmModule} : nil
            do {
                try checkWasmCompilationPolicy()
                if instantiate && !b.same(.undefined) && objectID(b) == nil { throw typeError("second argument to WebAssembly.instantiate must be undefined or an Object") }
                let bytes = try existing == nil ? wasmBytes(a) : []
                enqueueJob(roots:{trace in trace.value(promise); trace.value(a); trace.value(b)}) { realm in
                    let outcome = try realm.captureGuestError {
                        if let existing { return try realm.wasmInstanceObject(existing,imports:b,prototype:realm.prototypes["WebAssembly.Instance"]) }
                        let module = try realm.wasmModuleObject(bytes,prototype:realm.prototypes["WebAssembly.Module"])
                        if !instantiate { return module }
                        guard let id = realm.objectID(module), let data = realm.heap[id].wasmModule else { throw InterpreterFault.invalidProgram }
                        let instance = try realm.wasmInstanceObject(data,imports:b,prototype:realm.prototypes["WebAssembly.Instance"])
                        return realm.wasmDescriptor([("module",module),("instance",instance)])
                    }
                    realm.settle(promiseID,outcome)
                }
            } catch let e as GuestThrow { settle(promiseID,PromiseOutcome(value:e.value,rejected:true)) }
            return promise
        }
        if name.hasPrefix("WebAssembly.Module.") {
            guard let m = objectID(a).flatMap({heap[$0].wasmModule}) else { throw typeError("first argument must be a WebAssembly.Module") }
            switch key {
            case "imports": return try makeArray(m.imports.map {
                var fields = [("module",text($0.module)),("name",text($0.name)),("kind",text($0.external.kind))]
                let descriptor = try wasmExternalType($0.external,module:m)
                if !descriptor.same(.undefined) { fields.append(("type",descriptor)) }
                return wasmDescriptor(fields)
            })
            case "exports": return try makeArray(m.exports.map { item in
                let descriptor: WasmExternal
                switch item.kind {
                case 0: descriptor = .function(m.functions[item.index])
                case 1: descriptor = .table(m.tables[item.index])
                case 2: descriptor = .memory(m.memories[item.index])
                case 3: descriptor = .global(m.globals[item.index])
                default: descriptor = .tag(m.tags[item.index])
                }
                var fields = [("name",text(item.name)),("kind",text(descriptor.kind))]
                let reflected = try wasmExternalType(descriptor,module:m)
                if !reflected.same(.undefined) { fields.append(("type",reflected)) }
                return wasmDescriptor(fields)
            })
            case "customSections":
                let requested = try textValue(b)
                var results: [Value] = []
                for (s,bytes) in m.custom where Units(s.utf16) == requested {
                    let id = try newBuffer(bytes.count)
                    try heap[id].byteStore?.replace(0..<bytes.count,with:Array(bytes))
                    results.append(.object(id))
                }
                return makeArray(results)
            default: throw InterpreterFault.invalidProgram
            }
        }
        let prefix = name.componentsBeforePrototype()
        guard let id = objectID(receiver) else { throw typeError("invalid "+prefix+" receiver") }
        switch prefix {
        case "WebAssembly.Instance":
            guard let state = heap[id].wasmInstance else { throw typeError("expected a WebAssembly.Instance") }
            return state.exports
        case "WebAssembly.Global":
            guard let g = heap[id].wasmGlobal else { throw typeError("expected a WebAssembly.Global") }
            let desc = g.descriptor
            if key == "type" { return wasmDescriptor([("mutable",.bool(desc.mutable)),("value",text(desc.type.name))]) }
            if key == "set value" {
                guard desc.mutable else { throw typeError("WebAssembly.Global is immutable") }
                g.value = try desc.type.convert(a,in:self,module:g.module); return .undefined
            }
            guard desc.type != .v128, desc.type != .exnref else { throw typeError("WebAssembly global value cannot be read from JavaScript") }
            return g.value.javascript(desc.type)
        case "WebAssembly.Memory":
            guard let m = heap[id].wasmMemory else { throw typeError("expected a WebAssembly.Memory") }
            switch key {
            case "get buffer": _ = try m.storage(self); return .object(m.buffer)
            case "toResizableBuffer","toFixedLengthBuffer": return try m.view(resizable:key=="toResizableBuffer",realm:self)
            case "grow":
                guard let old = try m.grow(wasmIndex(a),realm:self) else { throw rangeError("WebAssembly.Memory.grow could not grow memory") }
                return .number(Double(old))
            default:
                var entries: [(String,Value)] = m.limits.maximum.map { [("maximum",.number(Double($0)))] } ?? []
                entries += [("minimum",.number(Double(m.limits.minimum))),("shared",.bool(m.limits.shared)),("address",text("i32"))]
                return wasmDescriptor(entries)
            }
        case "WebAssembly.Table":
            guard let t = heap[id].wasmTable else { throw typeError("expected a WebAssembly.Table") }
            if key == "get length" { return .number(Double(t.entries.count)) }
            if key == "type" {
                var entries: [(String,Value)] = t.descriptor.limits.maximum.map { [("maximum",.number(Double($0)))] } ?? []
                entries += [("minimum",.number(Double(t.entries.count))),("element",text(t.descriptor.element.name)),("address",text("i32"))]
                return wasmDescriptor(entries)
            }
            let n = try wasmIndex(a)
            if key == "get" {
                guard n < t.entries.count else { throw rangeError("WebAssembly.Table index is out of bounds") }
                return t.entries[n]
            }
            let initial = args.count < 2 && t.descriptor.element != .externref ? Value.null : b
            if key == "set", n >= t.entries.count { throw rangeError("WebAssembly.Table index is out of bounds") }
            let value = try t.descriptor.element.convert(initial,in:self,module:t.module).reference ?? .null
            if key == "set" { t.entries[n] = value; return .undefined }
            guard let old = t.grow(n,filling:value) else { throw rangeError("WebAssembly.Table could not grow") }
            return .number(Double(old))
        case "WebAssembly.Tag":
            guard let types = heap[id].wasmTag else { throw typeError("expected a WebAssembly.Tag") }
            return wasmDescriptor([("parameters",makeArray(types.map { text($0.name) }))])
        case "WebAssembly.Exception":
            guard let error = heap[id].wasmException, let tag = objectID(a), let types = heap[tag].wasmTag else { throw typeError("expected WebAssembly.Exception and Tag") }
            let identity = heap[tag].wasmTagIdentity ?? tag
            if key == "is" { return .bool(identity == error.tag) }
            guard identity == error.tag else { throw typeError("WebAssembly.Exception tag mismatch") }
            let i = try wasmIndex(b)
            guard i < types.count else { throw rangeError("WebAssembly.Exception argument index is out of bounds") }
            return error.arguments[i].javascript(types[i])
        default: throw InterpreterFault.invalidProgram
        }
    }
}
private extension String {
    func componentsBeforePrototype() -> String { split(separator:".").prefix(2).joined(separator:".") }
}

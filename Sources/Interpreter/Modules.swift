package struct ModuleSpecifierError: Error {
    package let message: String
    package init(_ message: String) { self.message = message }
}

struct ModuleRequest: Hashable {
    let specifier: Units
    let attributes: [Units: Units]
    var deferred = false
    func kind() throws -> String {
        guard attributes.isEmpty || attributes == [Units("type".utf16): Units("json".utf16)] else { throw Problem.js("TypeError") }
        return attributes.isEmpty ? "javascript" : "json"
    }
}
struct ModuleImport { let request: ModuleRequest; let name: Units? }
enum ModuleExport { case local(Units), external(ModuleImport) }
struct ModuleInfo {
    var requests: [ModuleRequest] = []
    var imports: [Units: ModuleImport] = [:]
    var exports: [Units: ModuleExport] = [:]
    var stars: [ModuleRequest] = []
}
struct ModuleID: Hashable { let url: String, kind: String }
enum ModuleBinding: Equatable { case local(ScopeHandle, Units), namespace(ModuleID, Int, deferred: Bool) }
struct ExportQuery: Hashable { let id: ModuleID, name: Units }
final class ModuleRecord {
    let id: ModuleID, program: Program, scope: ScopeHandle
    var dependencies: [ModuleRequest: ModuleID] = [:]
    var namespace: Value?, deferredNamespace: Value?, meta: Value?
    var linked = false, evaluating = false, completed = false
    var evaluation: Int?, failure: Value?, linkFailure: Value?, evaluationFailure: Value?
    var cycleRoot: ModuleID?
    init(_ id: ModuleID, _ program: Program, _ scope: ScopeHandle) { self.id = id; self.program = program; self.scope = scope }
}

extension JavaScriptRealm {
    public func installModuleLoader(resolve: @escaping (String, String) throws -> String, displayName: ((String) -> String)? = nil, read: @escaping (String) throws -> String) {
        resolveModuleURL = resolve
        moduleDisplayName = displayName
        readModuleSource = { try read($0.url) }
    }

    func compileModule(_ id: ModuleID, _ text: String, sourceName: String? = nil) throws -> (program: Program, json: Value?) {
        guard text.utf8.count <= scriptByteLimit else { throw Problem.limit("module source size") }
        if id.kind == "json" {
            let value = try jsonMethod("JSON.parse", [.string(Units(text.utf16))])
            let local = Units("*default*".utf16)
            var program = Program(code: [.push(value), .initialize("*default*")], bindings: [local: .constant], strict: true, origin: id.url)
            program.moduleInfo.exports[Units("default".utf16)] = .local(local)
            return (program, value)
        } else {
            let sourceURL = sourceName ?? moduleDisplayName?(id.url) ?? moduleResponseURL?(id.url) ?? id.url
            var parser = try Parser(Units(text.utf16),module:true,origin:id.url,sourceName:sourceURL,nestingLimit:parserNestingLimit, hasParserStackSpace:hasParserStackSpace,explicitResources:shellFeatures.resources, deferredImports:shellFeatures.deferredImports)
            do { return (try parser.parse(), nil) }
            catch Problem.js("SyntaxError", nil) {
                let diagnostic = parser.syntaxDiagnostic
                let error = newError("SyntaxError",message:Units(diagnostic.message.utf16))
                if let errorID = objectID(error) {
                    heap[errorID].hidden("line",.number(Double(diagnostic.line)))
                    heap[errorID].hidden("sourceURL",.string(Units(sourceURL.utf16)))
                    heap[errorID].remove(Units("stack".utf16))
                }
                throw GuestThrow(value:error)
            }
        }
    }

    private func newModule(_ id: ModuleID, source: String? = nil, sourceName: String? = nil) throws -> ModuleRecord {
        if let failure = realmRecords[activeRealm].moduleParseFailures[id] { throw GuestThrow(value:failure) }
        guard modules.count + realmRecords[activeRealm].moduleParseFailures.count < 4096 else { throw Problem.limit("module graph size") }
        let text: String
        if let source { text = source }
        else {
            guard let readModuleSource else { throw Problem.js("TypeError") }
            do { text = try readModuleSource(id) }
            catch let error as ModuleSpecifierError { throw Problem.js("Error",error.message) }
            catch { throw Problem.js("TypeError") }
        }
        let body: Program
        do { body = try preparedBrowserModules[id]?.program ?? compileModule(id,text,sourceName:sourceName).program }
        catch let error as GuestThrow {
            realmRecords[activeRealm].moduleParseFailures[id] = error.value
            throw error
        }
        let record = try instantiateModule(id, body)
        modules[id] = record
        return record
    }

    func loadModule(_ id: ModuleID, source: String? = nil, sourceName: String? = nil) throws -> ModuleRecord {
        if let record = modules[id] {
            if let error = record.failure { throw GuestThrow(value:error) }
            return record
        }
        let entry = try newModule(id,source:source,sourceName:sourceName)
        var path = [(record:entry,next:0)]
        let loaded = try captureGuestError {
            while let (record,next) = path.last {
                let requests = record.program.moduleInfo.requests
                if next == requests.count { path.removeLast(); continue }
                let request = requests[next]
                path[path.count-1].next += 1
                let id = try self.moduleID(request,from:record.id.url)
                record.dependencies[request] = id
                if let existing = self.modules[id] {
                    if let error = existing.failure { throw GuestThrow(value:error) }
                } else { path.append((try self.newModule(id),0)) }
            }
            return .undefined
        }
        if loaded.rejected {
            for item in path { item.record.failure = loaded.value }
            throw GuestThrow(value:loaded.value)
        }
        return entry
    }

    func moduleID(_ request: ModuleRequest, from origin: String?) throws -> ModuleID {
        let kind = try request.kind()
        guard let resolveModuleURL, let origin else { throw Problem.js("TypeError") }
        let url: String
        do { url = try resolveModuleURL(String(decoding: request.specifier, as: UTF16.self), origin) }
        catch let error as ModuleSpecifierError { throw typeError(error.message) }
        catch { throw Problem.js("TypeError") }
        return ModuleID(url: url, kind: kind)
    }

    private func dependency(_ record: ModuleRecord, _ request: ModuleRequest) throws -> ModuleRecord {
        guard let id = record.dependencies[request], let dep = modules[id] else { throw Problem.js("SyntaxError") }
        if let err = dep.failure { throw GuestThrow(value: err) }
        return dep
    }

    private func resolveExport(_ module: ModuleRecord, _ name: Units) throws -> ModuleBinding? {
        enum Task {
            case lookup(ModuleRecord, Units)
            case fallback(ModuleRecord, Units)
            case stars(ModuleRecord, Units)
        }
        var work: [Task] = [.lookup(module,name)]
        var seen: Set<ExportQuery> = []
        var results: [ModuleBinding?] = [nil]
        func merge(_ binding: ModuleBinding) throws {
            if let prior = results[results.count-1], prior != binding { throw ModuleResolutionFailure.ambiguous }
            results[results.count-1] = binding
        }
        while let task = work.popLast() {
            switch task {
            case .lookup(let record, let key):
                guard seen.insert(ExportQuery(id:record.id,name:key)).inserted else { continue }
                let info = record.program.moduleInfo
                let reference: ModuleImport
                switch info.exports[key] {
                case .local(let local):
                    guard let entry = info.imports[local] else { try merge(.local(record.scope,local)); continue }
                    reference = entry
                case .external(let entry):
                    reference = entry
                case nil:
                    work.append(.stars(record,key)); continue
                }
                let dep = try dependency(record,reference.request)
                if let imported = reference.name {
                    // Consult this module's star exports only if the indirect
                    // export failed to produce a binding.
                    work.append(.fallback(record,key))
                    results.append(nil)
                    work.append(.lookup(dep,imported))
                } else {
                    try merge(.namespace(dep.id,activeRealm,deferred:reference.request.deferred))
                }
            case .fallback(let record, let key):
                if let binding = results.removeLast() { try merge(binding) }
                else { work.append(.stars(record,key)) }
            case .stars(let record, let key):
                if key == Units("default".utf16) { throw ModuleResolutionFailure.missingDefault }
                for request in record.program.moduleInfo.stars.reversed() {
                    work.append(.lookup(try dependency(record,request),key))
                }
            }
        }
        return results[0]
    }

    private func requiredExport(_ module: ModuleRecord, name: Units, context: String) throws -> ModuleBinding {
        var diagnostic: Units
        do {
            if let binding = try resolveExport(module,name) { return binding }
            diagnostic = Units(context.utf16) + name + Units("' is not found.".utf16)
        } catch ModuleResolutionFailure.ambiguous {
            diagnostic = Units(context.utf16) + name + Units("' cannot be resolved due to ambiguous multiple bindings.".utf16)
        } catch ModuleResolutionFailure.missingDefault {
            diagnostic = Units((context + "default' cannot be resolved by star export entries.").utf16)
        }
        throw GuestThrow(value:newError("SyntaxError",message:diagnostic))
    }

    private func initializeImports(_ module: ModuleRecord) throws {
        for (name,item) in module.program.moduleInfo.exports {
            if case .external = item { _ = try requiredExport(module,name:name,context:"Indirectly exported binding name '") }
        }
        for (local,entry) in module.program.moduleInfo.imports {
            let dependency = try dependency(module,entry.request)
            if let name = entry.name {
                scopes[module.scope].imports[local] = try requiredExport(dependency,name:name,context:"Importing binding name '")
            } else { scopes[module.scope].imports[local] = .namespace(dependency.id,activeRealm,deferred:entry.request.deferred) }
        }
    }

    func linkModule(_ entry: ModuleRecord) throws {
        if let error = entry.failure ?? entry.linkFailure { throw GuestThrow(value:error) }
        if entry.linked { return }
        // Mark an entire strongly connected component linked together. A sibling
        // in the active cycle must never see partially initialized imports.
        var path = [(module:entry,next:0,lowest:0)], members = [entry]
        var indices = [entry.id:0], nextIndex = 1
        do {
            while let top = path.last {
                let record = top.module, i = path.count-1, requests = record.program.moduleInfo.requests
                if top.next < requests.count {
                    path[i].next += 1
                    let dep = try dependency(record,requests[top.next])
                    if dep.linked { continue }
                    if let prior = indices[dep.id] { path[i].lowest = min(path[i].lowest,prior); continue }
                    indices[dep.id] = nextIndex
                    members.append(dep); path.append((dep,0,nextIndex)); nextIndex += 1
                    continue
                }
                try initializeImports(record)
                path.removeLast()
                if top.lowest == indices[record.id] {
                    while let member = members.popLast() {
                        member.linked = true
                        if member === record { break }
                    }
                }
                if !path.isEmpty { path[path.count-1].lowest = min(path[path.count-1].lowest,top.lowest) }
            }
        } catch let error as GuestThrow {
            // JSC caches a rejected link on the requested entry. An independent
            // request for another member of the cycle performs its own link.
            for member in members { scopes[member.scope].imports.removeAll() }
            entry.linkFailure = error.value
            throw error
        }
    }

    func moduleValue(_ binding: ModuleBinding) throws -> Value {
        switch binding {
        case .local(let env, let key):
            guard let v = scopes[env].values[key] else {
                let name = String(decoding: key, as: UTF16.self)
                throw uninitializedBinding(name)
            }
            return v
        case .namespace(let id,let owner,let deferred):
            let previous = activeRealm; activeRealm = owner
            defer { activeRealm = previous }
            guard let m = modules[id] else { throw InterpreterFault.invalidProgram }
            return try moduleNamespace(m, deferred: deferred)
        }
    }

    func moduleNamespace(_ m: ModuleRecord, deferred: Bool = false) throws -> Value {
        if let ns = deferred ? m.deferredNamespace : m.namespace { return ns }
        var visited: Set<ModuleID> = [], pending = [m], names: Set<Units> = []
        let defaultName = Units("default".utf16)
        while let record = pending.popLast() {
            guard visited.insert(record.id).inserted else { continue }
            for name in record.program.moduleInfo.exports.keys where record === m || name != defaultName { names.insert(name) }
            for request in record.program.moduleInfo.stars { pending.append(try dependency(record,request)) }
        }
        var obj = HeapObject(), bindings: [Units: ModuleBinding] = [:]
        for name in names.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            do {
                if let b = try resolveExport(m, name) {
                    if deferred && name == Units("then".utf16) { obj.deferredThenExport = true; continue }
                    bindings[name] = b; obj.set(name, .undefined); obj.permanent.insert(name)
                }
            } catch is ModuleResolutionFailure { continue }
        }
        obj.moduleBindings = bindings
        if deferred { obj.deferredModule = m.id }
        let tag = PropertyKey.symbol(.wellKnown("toStringTag"))
        obj.set(tag, .string(Units((deferred ? "Deferred Module" : "Module").utf16))); obj.nonEnumerable.insert(tag); obj.readOnly.insert(tag); obj.permanent.insert(tag)
        obj.extensible = false
        let ns = allocate(obj)
        if deferred { m.deferredNamespace = ns } else { m.namespace = ns }
        return ns
    }

    func moduleMeta(_ origin: String?) throws -> Value {
        guard let origin, let m = modules[ModuleID(url: origin, kind: "javascript")] else { throw Problem.js("SyntaxError") }
        if let meta = m.meta { return meta }
        var obj = HeapObject()
        let url: Value
        if moduleDisplayName != nil && m.program.source?.name == "[Command Line]" {
            nextSymbolID += 1
            url = .symbol(.local(nextSymbolID,Units("EntrypointModule".utf16)))
        } else { url = .string(Units((moduleResponseURL?(origin) ?? origin).utf16)) }
        if shellOutput != nil { obj.set(Units("filename".utf16), url) }
        obj.set(Units("url".utf16), url)
        let meta = allocate(obj); m.meta = meta; return meta
    }

    private func asyncDependencies(of entry: ModuleRecord) throws -> [ModuleRecord] {
        var result: [ModuleRecord] = [], stack = [entry], seen: Set<ModuleID> = []
        while let current = stack.popLast() {
            guard seen.insert(current.id).inserted, !current.evaluating else { continue }
            if current.completed, current.evaluation.map({ heap[$0].promise?.outcome != nil }) ?? true { continue }
            if current.program.topLevelAwait { result.append(current); continue }
            for request in current.program.moduleInfo.requests.reversed() {
                stack.append(try dependency(current, request))
            }
        }
        return result
    }

    private func evaluationDependencies(of record: ModuleRecord) throws -> [ModuleRecord] {
        var list: [ModuleRecord] = [], seen: Set<ModuleID> = []
        for request in record.program.moduleInfo.requests {
            let target = try dependency(record,request)
            let dependencies = try request.deferred ? asyncDependencies(of:target) : [target]
            for dep in dependencies where seen.insert(dep.id).inserted { list.append(dep) }
        }
        return list
    }

    func ensureDeferredEvaluation(_ id: Int, key: PropertyKey? = nil) throws {
        guard let module = heap[id].deferredModule else { return }
        if let key {
            guard case .string(let name) = key, name != Units("then".utf16) else { return }
        }
        let previous = activeRealm; activeRealm = heap[id].realmID
        defer { activeRealm = previous }
        guard let target = modules[module] else { throw InterpreterFault.invalidProgram }
        var stack = [target], seen: Set<ModuleID> = []
        while let current = stack.popLast() {
            guard seen.insert(current.id).inserted else { continue }
            let settled = current.evaluation.map { heap[$0].promise?.outcome != nil } ?? true
            if current.completed && settled { continue }
            if current.evaluating || current.program.topLevelAwait || !settled {
                throw typeError("Unable to synchronously evaluate deferred module")
            }
            for request in current.program.moduleInfo.requests { stack.append(try dependency(current,request)) }
        }
        if let p = try evaluateModule(target) {
            guard let outcome = heap[p].promise?.outcome else { throw typeError("Unable to synchronously evaluate deferred module") }
            if outcome.rejected { throw GuestThrow(value:outcome.value) }
        }
    }

    // Evaluation waits on a dependency's whole cycle when the importer is
    // outside it. Within a cycle, only the already evaluated dependencies wait.
    private func identifyModuleCycles(from entry: ModuleRecord) throws {
        var indices = [entry.id:0], members = [entry], nextIndex = 1
        var path = [(record:entry,dependencies:try evaluationDependencies(of:entry),next:0,lowest:0)]
        while let top = path.last {
            let i = path.count-1
            if top.next < top.dependencies.count {
                let dep = top.dependencies[top.next]
                path[i].next += 1
                if dep.cycleRoot != nil { continue }
                if let index = indices[dep.id] { path[i].lowest = min(path[i].lowest,index); continue }
                indices[dep.id] = nextIndex; nextIndex += 1
                members.append(dep)
                path.append((dep,try evaluationDependencies(of:dep),0,nextIndex-1))
                continue
            }
            path.removeLast()
            if top.lowest == indices[top.record.id] {
                while let member = members.popLast() {
                    member.cycleRoot = top.record.id
                    if member === top.record { break }
                }
            }
            if !path.isEmpty { path[path.count-1].lowest = min(path[path.count-1].lowest,top.lowest) }
        }
    }

    private func runModule(_ m: ModuleRecord, after pending: [Int]) throws {
        if pending.isEmpty {
            m.evaluation = try self.runModuleBody(m)
        } else {
            guard let p = self.objectID(self.newPromise()) else { throw InterpreterFault.invalidProgram }
            m.evaluation = p
            var waiting = pending.count, failed = false
            for upstream in pending {
                try self.observe(upstream) { realm, outcome in
                    guard !failed else { return }
                    if outcome.rejected { failed = true; realm.settle(p, outcome); return }
                    waiting -= 1
                    if waiting == 0 {
                        let result = try realm.captureGuestError {
                            try realm.runModuleBody(m).map(Value.object) ?? .undefined
                        }
                        if result.rejected { realm.settle(p, result) } else { try realm.resolvePromise(p, result.value) }
                    }
                }
            }
        }
    }

    func evaluateModule(_ module: ModuleRecord) throws -> Int? {
        if module.cycleRoot == nil { try identifyModuleCycles(from:module) }
        let entry = module.cycleRoot.flatMap { modules[$0] } ?? module
        if let error = entry.evaluationFailure ?? entry.failure { throw GuestThrow(value:error) }
        if entry.completed || entry.evaluating { return entry.evaluation }
        // Keep unfinished dependency evaluations in Swift storage. Traversal
        // order matches module requests even when a synchronous cycle points
        // back into an active frame or a dependency pauses at top-level await.
        struct Evaluation {
            let record: ModuleRecord, dependencies: [ModuleRecord]
            var next = 0, pending: [Int] = []
        }
        var path: [Evaluation] = []
        func enter(_ record: ModuleRecord) throws {
            let deps = try evaluationDependencies(of:record)
            record.evaluating = true
            path.append(Evaluation(record:record,dependencies:deps))
        }
        defer { for frame in path { frame.record.evaluating = false } }
        let result = try captureGuestError {
            try enter(entry)
            while let top = path.last {
                let i = path.count-1, record = top.record
                if top.next == top.dependencies.count {
                    try self.runModule(record,after:top.pending)
                    record.completed = true; record.evaluating = false; path.removeLast()
                    continue
                }
                let dep = top.dependencies[top.next]
                if let error = dep.evaluationFailure ?? dep.failure { throw GuestThrow(value:error) }
                if !dep.completed && !dep.evaluating { try enter(dep); continue }
                path[i].next += 1
                let root = dep.cycleRoot != record.cycleRoot ? dep.cycleRoot.flatMap { self.modules[$0] } ?? dep : dep
                if let error = root.evaluationFailure ?? root.failure { throw GuestThrow(value:error) }
                if let promise = root.evaluation {
                    if let outcome = self.heap[promise].promise?.outcome {
                        if outcome.rejected { throw GuestThrow(value:outcome.value) }
                    } else { path[i].pending.append(promise) }
                }
            }
            return .undefined
        }
        if result.rejected {
            for frame in path { frame.record.completed = true; frame.record.evaluationFailure = result.value }
            throw GuestThrow(value:result.value)
        }
        return entry.evaluation
    }

    func dynamicImport(_ specifier: Value, options: Value, origin: String?, deferred: Bool = false) throws -> Value {
        let promise = newPromise()
        guard let p = objectID(promise) else { throw InterpreterFault.invalidProgram }
        let setup = try captureGuestError {
            let text = try self.textValue(specifier)
            var attributes: [Units: Units] = [:]
            if !options.same(.undefined) {
                guard self.objectID(options) != nil else { throw Problem.js("TypeError") }
                let bag = try self.property(options, Units("with".utf16))
                if !bag.same(.undefined) {
                    guard let id = self.objectID(bag) else { throw Problem.js("TypeError") }
                    for key in try self.enumerableStrings(id) {
                        guard case .string(let v) = try self.property(bag, key) else { throw Problem.js("TypeError") }
                        attributes[key] = v
                    }
                }
            }
            let id = try self.moduleID(ModuleRequest(specifier: text, attributes: attributes), from: origin)
            let evaluate: PromiseJob = { realm in
                let loaded = try realm.captureGuestError {
                    let m = try realm.loadModule(id)
                    try realm.linkModule(m)
                    if deferred {
                        let deps = try realm.asyncDependencies(of: m)
                        var pending: [Int] = []
                        for dep in deps { if let promise = try realm.evaluateModule(dep) { pending.append(promise) } }
                        if pending.isEmpty { try realm.resolvePromise(p, realm.moduleNamespace(m, deferred: true)) }
                        else {
                            var count = pending.count
                            for required in pending {
                                try realm.observe(required) { realm, result in
                                    if result.rejected { realm.settle(p,result); return }
                                    count -= 1
                                    if count == 0 { try realm.resolvePromise(p,realm.moduleNamespace(m, deferred:true)) }
                                }
                            }
                        }
                    } else if let pending = try realm.evaluateModule(m) {
                        try realm.observe(pending) { realm, outcome in
                            if outcome.rejected { realm.settle(p, outcome) }
                            else { try realm.resolvePromise(p, realm.moduleNamespace(m)) }
                        }
                    } else { try realm.resolvePromise(p, realm.moduleNamespace(m)) }
                    return .undefined
                }
                if loaded.rejected { realm.settle(p, loaded) }
            }
            if let fetch = self.fetchImportedModule, let origin {
                self.pendingBrowserImports.insert(p)
                fetch(id, origin) { [weak self] errorName in
                    guard let self, pendingBrowserImports.remove(p) != nil else { return }
                    if let errorName {
                        let saved = browserModuleExceptions[id]
                        let value = saved?.name == errorName ? saved?.value : nil
                        settle(p, PromiseOutcome(value: value ?? newError(errorName, message: nil), rejected: true))
                    } else { enqueueJob(evaluate) }
                }
            } else { self.enqueueJob(evaluate) }
            return .undefined
        }
        if setup.rejected { settle(p, setup) }
        return promise
    }
}
private enum ModuleResolutionFailure: Error { case ambiguous, missingDefault }

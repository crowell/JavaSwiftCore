struct DisposalEntry {
    var method: Value = .undefined
    var receiver: Value = .undefined
    var argument: Value?
    // An async resource with only @@dispose wraps the sync call in a promise
    // and ignores its return value.
    var asynchronous = false
    var syncFallback = false
}

final class DisposalResources {
    var entries: [DisposalEntry] = []
}

final class DisposalStack {
    let asynchronous: Bool
    var disposed = false
    var resources = DisposalResources()
    init(asynchronous: Bool) { self.asynchronous = asynchronous }

    func takeResources() -> DisposalResources {
        let old = resources
        resources = DisposalResources()
        disposed = true
        return old
    }
}

private final class DisposalRun {
    let resources: DisposalResources
    var error: Value?
    var needsAwait = false
    var hasAwaited = false
    init(_ resources: DisposalResources) { self.resources = resources }
}

extension JavaScriptRealm {
    func installDisposal() {
        let error = installPrototype("SuppressedError",parent:prototypes["Error"])
        heap[error].hidden("name",.string(Units("SuppressedError".utf16)))
        heap[error].hidden("message",.string([]))
        guard let symbol = objectID(builtin("Symbol")) else { return }
        for async in [false,true] {
            let name = async ? "AsyncDisposableStack" : "DisposableStack"
            let key = async ? "asyncDispose" : "dispose"
            let marker = PropertyKey.symbol(.wellKnown(key))
            heap[symbol].hidden(key,.symbol(.wellKnown(key)))
            heap[symbol].readOnly.insert(Units(key.utf16))
            heap[symbol].permanent.insert(Units(key.utf16))
            let proto = installPrototype(name,parent:prototypes["Object"])
            setTag(proto,name)
            let dispose = async ? "disposeAsync" : "dispose"
            for method in ["use","adopt","defer","move",dispose] {
                heap[proto].hidden(method,builtin(name + ".prototype." + method))
            }
            installGetter(proto,key:.string(Units("disposed".utf16)),native:name + ".prototype.get disposed")
            heap[proto].set(marker,builtin(name + ".prototype." + dispose))
            heap[proto].nonEnumerable.insert(marker)
            let iterator = async ? "AsyncIterator" : "Iterator"
            if let owner = prototypes["%" + iterator + "Prototype%"] {
                heap[owner].set(marker,builtin(iterator + ".prototype.[Symbol." + key + "]"))
                heap[owner].nonEnumerable.insert(marker)
            }
        }
    }

    func disposalConstructor(_ name: String, _ args: [Value], newTarget: Value) throws -> Value {
        if name == "SuppressedError" {
            let proto = try constructorPrototype(newTarget.same(.undefined) ? builtin(name) : newTarget,default:name)
            var object = HeapObject(prototype:proto,errorClass:name)
            if args.count > 2, !args[2].same(.undefined) { object.hidden("message",try .string(textValue(args[2]))) }
            object.hidden("error",args.first ?? .undefined)
            object.hidden("suppressed",args.dropFirst().first ?? .undefined)
            captureErrorStack(&object)
            return allocate(object)
        }
        guard !newTarget.same(.undefined) else { throw typeError("calling " + name + " constructor without new is invalid") }
        let prototype = try constructorPrototype(newTarget,default:name)
        return allocate(HeapObject(slots: .init(disposable:DisposalStack(asynchronous:name == "AsyncDisposableStack")),prototype:prototype))
    }

    private func suppressed(_ error: Value, earlier: Value?) -> Value {
        guard let earlier else { return error }
        var object = HeapObject(prototype:prototypes["SuppressedError"],errorClass:"SuppressedError")
        object.hidden("error",error)
        object.hidden("suppressed",earlier)
        captureErrorStack(&object)
        return allocate(object)
    }

    func disposalEntry(for value: Value, async: Bool) throws -> DisposalEntry? {
        if value.same(.undefined) || value.same(.null) { return async ? DisposalEntry(asynchronous:true) : nil }
        guard objectID(value) != nil else { throw typeError("Disposable value must be an object, null, or undefined") }
        if async {
            let method = try property(value,.symbol(.wellKnown("asyncDispose")))
            if !method.same(.undefined) && !method.same(.null) {
                guard isCallable(method) else { throw typeError("@@asyncDispose must be callable") }
                return DisposalEntry(method:method,receiver:value,asynchronous:true)
            }
        }
        let method = try property(value,.symbol(.wellKnown("dispose")))
        guard !method.same(.undefined) && !method.same(.null) else {
            throw typeError(async ? "@@asyncDispose and @@dispose must not be undefined or null" : "@@dispose must not be undefined or null")
        }
        guard isCallable(method) else { throw typeError("@@dispose must be callable") }
        return DisposalEntry(method:method,receiver:value,asynchronous:async,syncFallback:async)
    }

    func disposalMethod(_ name: String, receiver: Value, args: [Value]) throws -> Value {
        let async = name.hasPrefix("AsyncDisposableStack.")
        let kind = async ? "AsyncDisposableStack" : "DisposableStack"
        let method = String(name.split(separator:".").last ?? "")
        let stack = objectID(receiver).flatMap { heap[$0].disposable }
        let brandError = name + " requires that |this| be a " + kind + " object"
        if method == "disposeAsync" {
            let promise = newPromise()
            guard let id = objectID(promise) else { throw InterpreterFault.invalidProgram }
            if let stack, stack.asynchronous {
                let run = DisposalRun(stack.takeResources())
                try runDisposal(run,promise:id)
            } else { settle(id,PromiseOutcome(value:typeError(brandError).value,rejected:true)) }
            return promise
        }
        guard let stack, stack.asynchronous == async else { throw typeError(brandError) }
        switch method {
        case "get disposed": return .bool(stack.disposed)
        case "dispose":
            if !stack.disposed { try runDisposal(DisposalRun(stack.takeResources()),promise:nil) }
            return .undefined
        default: break
        }
        guard !stack.disposed else {
            throw GuestThrow(value:newError("ReferenceError",message:Units((name + " requires that |this| be a pending " + kind + " object").utf16)))
        }
        let value = args.first ?? .undefined
        let resources = stack.resources
        switch method {
        case "move":
            let dest = DisposalStack(asynchronous:async)
            dest.resources = stack.takeResources()
            return allocate(HeapObject(slots: .init(disposable:dest),prototype:prototypes[kind]))
        case "use":
            if let entry = try disposalEntry(for:value,async:async) { resources.entries.append(entry) }
            return value
        case "adopt","defer":
            let adopt = method == "adopt"
            let callback = adopt ? (args.dropFirst().first ?? .undefined) : value
            guard isCallable(callback) else { throw typeError(name + " requires that " + (async ? "onAsyncDispose" : "onDispose") + " argument be a callable") }
            resources.entries.append(DisposalEntry(method:callback,argument:adopt ? value : nil,asynchronous:async))
            return adopt ? value : .undefined
        default: throw InterpreterFault.invalidProgram
        }
    }

    func disposeBindings(_ resources: DisposalResources, earlier: Value?) throws -> Value? {
        let run = DisposalRun(resources)
        run.error = earlier
        if resources.entries.contains(where:{ $0.asynchronous }) {
            let promise = newPromise()
            guard let id = objectID(promise) else { throw InterpreterFault.invalidProgram }
            try runDisposal(run,promise:id)
            return promise
        }
        try runDisposal(run,promise:nil)
        return nil
    }

    private func runDisposal(_ run: DisposalRun, promise: Int?) throws {
        while let entry = run.resources.entries.last {
            if let promise, !entry.asynchronous, run.needsAwait && !run.hasAwaited {
                run.needsAwait = false
                enqueueJob { realm in try realm.runDisposal(run,promise:promise) }
                return
            }
            run.resources.entries.removeLast()
            if entry.method.same(.undefined) { run.needsAwait = true; continue }
            var outcome = try captureGuestError {
                try invokeCallback(entry.method,receiver:entry.receiver,arguments:entry.argument.map { [$0] } ?? [])
            }
            if entry.syncFallback {
                let wrapped = newPromise()
                guard let id = objectID(wrapped) else { throw InterpreterFault.invalidProgram }
                settle(id,outcome.rejected ? outcome : PromiseOutcome(value:.undefined,rejected:false))
                outcome = PromiseOutcome(value:wrapped,rejected:false)
            }
            if outcome.rejected {
                run.error = suppressed(outcome.value,earlier:run.error)
                continue
            }
            if let promise, entry.asynchronous {
                run.hasAwaited = true
                let pending = try captureGuestError { try promiseResolve(builtin("Promise"),outcome.value) }
                if pending.rejected { run.error = suppressed(pending.value,earlier:run.error); continue }
                guard let id = objectID(pending.value) else { throw InterpreterFault.invalidProgram }
                try observe(id) { realm, next in
                    if next.rejected { run.error = realm.suppressed(next.value,earlier:run.error) }
                    try realm.runDisposal(run,promise:promise)
                }
                return
            }
        }
        if let promise {
            let result = PromiseOutcome(value:run.error ?? .undefined,rejected:run.error != nil)
            if run.needsAwait && !run.hasAwaited { enqueueJob { realm in realm.settle(promise,result) } }
            else { settle(promise,result) }
        } else if let error = run.error { throw GuestThrow(value:error) }
    }

    func disposeIterator(_ receiver: Value, async: Bool) throws -> Value {
        var called = false
        let outcome = try captureGuestError {
            let method = try property(receiver,Units("return".utf16))
            if method.same(.undefined) || method.same(.null) { return .undefined }
            guard isCallable(method) else { throw typeError("Iterator return must be callable") }
            called = true
            return try invokeCallback(method,receiver:receiver,arguments:[])
        }
        if !async {
            if outcome.rejected { throw GuestThrow(value:outcome.value) }
            return .undefined
        }
        let result = newPromise()
        guard let dest = objectID(result) else { throw InterpreterFault.invalidProgram }
        if outcome.rejected || !called { settle(dest,outcome); return result }
        let pending = try captureGuestError { try promiseResolve(builtin("Promise"),outcome.value) }
        if pending.rejected { settle(dest,pending); return result }
        guard let id = objectID(pending.value) else { throw InterpreterFault.invalidProgram }
        try observe(id) { realm, final in
            realm.settle(dest,final.rejected ? final : PromiseOutcome(value:.undefined,rejected:false))
        }
        return result
    }
}

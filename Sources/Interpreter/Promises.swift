struct PromiseOutcome {
    let value: Value
    let rejected: Bool
}

typealias PromiseJob = (JavaScriptRealm) throws -> Void
typealias PromiseReaction = (JavaScriptRealm, PromiseOutcome) throws -> Void

typealias PromiseRoots = (HeapTrace) -> Void

struct QueuedPromiseJob {
    let run: PromiseJob
    let roots: PromiseRoots?
}

struct PendingPromiseReaction {
    let run: PromiseReaction
    let roots: PromiseRoots?
}

final class PromiseRecord {
    var outcome: PromiseOutcome?
    var handled = false
    var reactions: [PendingPromiseReaction] = []
    weak var awaitParent: PromiseRecord?
    var awaitSite: String?

    func recordAwait(parent: PromiseRecord, site: String?) {
        guard outcome == nil, awaitParent == nil, self !== parent else { return }
        awaitParent = parent
        awaitSite = site
    }
}

struct PromiseCapability {
    let promise: Value
    let resolve: Value
    let reject: Value
}

private final class ResolutionFlag { var called = false }
private final class CapabilityFunctions { var resolve = Value.undefined, reject = Value.undefined }

extension JavaScriptRealm {
    func installPromises() {
        guard let proto = prototypes["Promise"], let constructor = objectID(builtin("Promise")) else { return }
        setTag(proto, "Promise")
        installSpecies(constructor, for:"Promise")
    }

    func nativeClosure(length: Int, name: String = "", capturedValues: [Value]? = nil,
                       capturedRoots: ((HeapTrace) -> Void)? = nil,
                       _ body: @escaping (JavaScriptRealm, Value, [Value]) throws -> Value) -> Value {
        var object = HeapObject(prototype: prototypes["Function"])
        object.nativeClosure = NativeClosure(body, capturedValues: capturedValues, capturedRoots: capturedRoots)
        object.hidden("length", .number(Double(length)))
        object.hidden("name", .string(Units(name.utf16)))
        object.readOnly = [.string(Units("name".utf16)), .string(Units("length".utf16))]
        return allocate(object)
    }

    func captureGuestError(_ action: () throws -> Value) throws -> PromiseOutcome {
        do { return PromiseOutcome(value: try action(), rejected: false) }
        catch let thrown as GuestThrow { return PromiseOutcome(value: thrown.value, rejected: true) }
        catch Problem.js(let name, let detail) { return PromiseOutcome(value: newError(name,detail:detail), rejected: true) }
    }

    func newPromise() -> Value {
        var o = HeapObject(prototype: prototypes["Promise"])
        o.promise = PromiseRecord()
        return allocate(o)
    }

    func settle(_ id: Int, _ outcome: PromiseOutcome) {
        guard let p = heap[id].promise, p.outcome == nil else { return }
        p.outcome = outcome
        if outcome.rejected && !p.handled && shellOutput != nil { pendingRejections.append(id) }
        for reaction in p.reactions { enqueueReaction(reaction, outcome) }
        p.reactions.removeAll()
    }

    private func enqueueReaction(_ reaction: PendingPromiseReaction, _ outcome: PromiseOutcome) {
        let roots: PromiseRoots? = reaction.roots.map { captures in
            { trace in captures(trace); trace.value(outcome.value) }
        }
        enqueueJob(roots: roots) { realm in try reaction.run(realm, outcome) }
    }

    func observe(_ id: Int, roots: PromiseRoots? = nil, _ body: @escaping PromiseReaction) throws {
        let reaction = PendingPromiseReaction(run: body, roots: roots)
        guard let p = heap[id].promise else { throw Problem.js("TypeError") }
        p.handled = true
        if let result = p.outcome { enqueueReaction(reaction, result) }
        else { p.reactions.append(reaction) }
    }

    func resolvePromise(_ id: Int, _ value: Value) throws {
        if value.same(.object(id)) {
            settle(id, PromiseOutcome(value: newError("TypeError", message: nil), rejected: true))
            return
        }
        if objectID(value) != nil {
            let get = try captureGuestError { try property(value, Units("then".utf16)) }
            if get.rejected { settle(id, get); return }
            if isCallable(get.value) {
                enqueueJob(roots: { $0.object(id); $0.value(get.value); $0.value(value) }) { realm in
                    let (resolve, reject) = realm.resolvingFunctions(id)
                    let call = try realm.captureGuestError {
                        try realm.invokeCallback(get.value, receiver: value, arguments: [resolve, reject])
                    }
                    if call.rejected { _ = try realm.invokeCallback(reject, receiver: .undefined, arguments: [call.value]) }
                }
                return
            }
        }
        settle(id, PromiseOutcome(value: value, rejected: false))
    }

    private func resolvingFunctions(_ id: Int) -> (Value, Value) {
        let flag = ResolutionFlag()
        func make(_ reject: Bool) -> Value {
            nativeClosure(length: 1, capturedValues: [.object(id)]) { realm, _, args in
                if !flag.called {
                    flag.called = true
                    let v = args.first ?? .undefined
                    if reject { realm.settle(id, PromiseOutcome(value: v, rejected: true)) }
                    else { try realm.resolvePromise(id, v) }
                }
                return .undefined
            }
        }
        return (make(false), make(true))
    }

    private func capability(_ constructor: Value) throws -> PromiseCapability {
        guard isConstructor(constructor) else { throw typeError("argument is not a constructor") }
        if constructor.same(builtin("Promise")) {
            let p = newPromise()
            guard let id = objectID(p) else { throw InterpreterFault.invalidProgram }
            let (resolve, reject) = resolvingFunctions(id)
            return PromiseCapability(promise: p, resolve: resolve, reject: reject)
        }
        let pair = CapabilityFunctions()
        let executor = nativeClosure(length: 2, capturedRoots: {
            $0.value(pair.resolve)
            $0.value(pair.reject)
        }) { _, _, args in
            guard pair.resolve.same(.undefined), pair.reject.same(.undefined) else { throw Problem.js("TypeError") }
            pair.resolve = args.first ?? .undefined
            pair.reject = args.count > 1 ? args[1] : .undefined
            return .undefined
        }
        let p = try invokeCallback(constructor, receiver: .undefined, arguments: [executor], newTarget: constructor)
        guard isCallable(pair.resolve), isCallable(pair.reject) else { throw Problem.js("TypeError") }
        return PromiseCapability(promise: p, resolve: pair.resolve, reject: pair.reject)
    }

    func promiseResolve(_ ctor: Value, _ value: Value) throws -> Value {
        if let id = objectID(value), heap[id].promise != nil,
           try property(value, Units("constructor".utf16)).same(ctor) { return value }
        let cap = try capability(ctor)
        _ = try invokeCallback(cap.resolve, receiver: .undefined, arguments: [value])
        return cap.promise
    }

    func promiseMethod(_ name: String, _ receiver: Value, _ args: [Value], construct: Bool) throws -> Value {
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        switch name {
        case "Promise":
            guard construct else { throw typeError("Cannot call a constructor Promise without |new|") }
            guard isCallable(a) else { throw typeError("Promise constructor takes a function argument") }
            let p = newPromise()
            guard let id = objectID(p) else { throw InterpreterFault.invalidProgram }
            let (resolve, reject) = resolvingFunctions(id)
            let outcome = try captureGuestError { try invokeCallback(a, receiver: .undefined, arguments: [resolve, reject]) }
            if outcome.rejected { _ = try invokeCallback(reject, receiver: .undefined, arguments: [outcome.value]) }
            return p
        case "Promise.isPromise": return .bool(objectID(a).map { heap[$0].promise != nil } ?? false)
        case "Promise.resolve":
            guard objectID(receiver) != nil else { throw Problem.js("TypeError") }
            return try promiseResolve(receiver, a)
        case "Promise.reject":
            let cap = try capability(receiver)
            _ = try invokeCallback(cap.reject, receiver: .undefined, arguments: [a])
            return cap.promise
        case "Promise.try":
            let cap = try capability(receiver)
            let call = try captureGuestError { try invokeCallback(a, receiver: .undefined, arguments: Array(args.dropFirst())) }
            _ = try invokeCallback(call.rejected ? cap.reject : cap.resolve, receiver: .undefined, arguments: [call.value])
            return cap.promise
        case "Promise.withResolvers":
            let cap = try capability(receiver)
            var obj = HeapObject(prototype: prototypes["Object"])
            obj.set(Units("promise".utf16), cap.promise)
            obj.set(Units("resolve".utf16), cap.resolve)
            obj.set(Units("reject".utf16), cap.reject)
            return allocate(obj)
        case "Promise.prototype.then":
            guard let id = objectID(receiver), heap[id].promise != nil else { throw Problem.js("TypeError") }
            let cap = try capability(species(receiver,defaultName:"Promise"))
            try observe(id, roots: { trace in
                trace.value(a); trace.value(b); trace.value(cap.promise); trace.value(cap.resolve); trace.value(cap.reject)
            }) { realm, outcome in
                let handler = outcome.rejected ? b : a
                let result = try realm.isCallable(handler) ? realm.captureGuestError {
                    try realm.invokeCallback(handler, receiver: .undefined, arguments: [outcome.value])
                } : outcome
                _ = try realm.invokeCallback(result.rejected ? cap.reject : cap.resolve, receiver: .undefined, arguments: [result.value])
            }
            return cap.promise
        case "Promise.prototype.catch": return try then(receiver, .undefined, a)
        case "Promise.prototype.finally":
            guard objectID(receiver) != nil else { throw typeError("|this| is not an object") }
            let ctor = try species(receiver,defaultName:"Promise")
            guard isCallable(a) else { return try then(receiver, a, a) }
            func finish(_ rejected: Bool) -> Value {
                nativeClosure(length: 1, capturedValues: [ctor, a]) { realm, _, args in
                    let v = args.first ?? .undefined
                    let promise = try realm.promiseResolve(ctor, realm.invokeCallback(a, receiver: .undefined, arguments: []))
                    let continueWith = realm.nativeClosure(length: 0, capturedValues: [v]) { _, _, _ in
                        if rejected { throw GuestThrow(value: v) }
                        return v
                    }
                    return try realm.invokeCallback(realm.property(promise,Units("then".utf16)),receiver:promise,arguments:[continueWith])
                }
            }
            return try then(receiver, finish(false), finish(true))
        default: throw InterpreterFault.invalidProgram
        }
    }

    func then(_ receiver: Value, _ fulfilled: Value, _ rejected: Value) throws -> Value {
        try invokeCallback(property(receiver, Units("then".utf16)), receiver: receiver, arguments: [fulfilled, rejected])
    }

    /// Run host promise jobs in FIFO order, including jobs enqueued by earlier reactions.
    func enqueueJob(roots: PromiseRoots? = nil, _ work: @escaping PromiseJob) {
        let context = activeRealm
#if os(macOS)
        let work = browser?.jobWithUserGesture(work) ?? work
#endif
        jobs.append(QueuedPromiseJob(run: { realm in
            let previous = realm.activeRealm; realm.activeRealm = context
            defer { realm.activeRealm = previous }
            try work(realm)
        }, roots: roots.map { visit in { trace in trace.realm(context); visit(trace) } }))
    }
    public func drainJobs() throws {
        let watermark = callbackWatermark
        jobDrainDepth += 1
        defer {
            jobDrainDepth -= 1
            if jobDrainDepth == 0 { jobs.removeAll(); jobCursor = 0; jobsRunThisCheckpoint = 0 }
        }
        repeat {
            while jobCursor < jobs.count {
                try checkJobBudget()
                if heap.count >= heap.nextCollection || heap.collectionRequested || heap.liveCount > HeapStorage.maximumLiveObjects {
                    collectObjects(betweenJobs: watermark)
                }
                guard heap.liveCount <= HeapStorage.maximumLiveObjects else { throw Problem.limit("promise job budget") }
                guard let job = jobs[jobCursor] else { throw InterpreterFault.invalidProgram }
                jobs[jobCursor] = nil
                jobCursor += 1
                jobsRunThisCheckpoint += 1
                if jobCursor >= 4096 && jobCursor >= jobs.count / 2 {
                    jobs.removeFirst(jobCursor)
                    jobCursor = 0
                }
                try runPromiseJob(job)
            }
            // A handler installed by the last microtask suppresses the notification.
            // Rejections from notification callbacks form a new batch.
            while !pendingRejections.isEmpty {
                let rejected = pendingRejections
                pendingRejections.removeAll()
                for id in rejected {
                    guard let record = heap[id].promise, !record.handled, let outcome = record.outcome,
                          let notify = realmRecords[heap[id].realmID].rejectionCallback else { continue }
                    _ = try captureGuestError { try invokeCallback(notify, receiver:.null, arguments:[.object(id),outcome.value], hostTask:true) }
                }
            }
        } while jobCursor < jobs.count
    }
}

private final class PromiseGroup {
    let method: String
    let capability: PromiseCapability
    var values: [Value] = []
    var remaining = 1
    init(_ method: String, _ capability: PromiseCapability) {
        self.method = method; self.capability = capability
    }

    func trace(_ trace: HeapTrace) {
        guard trace.visitNativeCaptures(self) else { return }
        trace.value(capability.promise)
        trace.value(capability.resolve)
        trace.value(capability.reject)
        values.forEach(trace.value)
    }

    func complete(_ realm: JavaScriptRealm) throws {
        remaining -= 1
        guard remaining == 0 else { return }
        let result = realm.makeArray(values)
        if method == "Promise.any" {
            let error = realm.newError("AggregateError", message: nil)
            if let id = realm.objectID(error) { realm.heap[id].hidden("errors", result) }
            _ = try realm.invokeCallback(capability.reject, receiver: .undefined, arguments: [error])
        } else {
            _ = try realm.invokeCallback(capability.resolve, receiver: .undefined, arguments: [result])
        }
    }
}

extension JavaScriptRealm {
    func promiseGroup(_ name: String, _ constructor: Value, _ iterable: Value) throws -> Value {
        let cap = try capability(constructor)
        let group = PromiseGroup(name, cap)
        var iterator: Iteration?
        let action = try captureGuestError {
            let resolve = try property(constructor, Units("resolve".utf16))
            guard isCallable(resolve) else { throw Problem.js("TypeError") }
            let it = try iteration(iterable, keys: false)
            iterator = it
            while let value = try next(it) {
                guard group.values.count < 100_000 else { throw Problem.limit("promise iterable length") }
                let index = group.values.count
                group.values.append(.undefined)
                let nextPromise = try invokeCallback(resolve, receiver: constructor, arguments: [value])
                if shellFeatures.asyncStackTrace, let input = objectID(nextPromise), let result = objectID(cap.promise),
                   let parent = heap[result].promise {
                    heap[input].promise?.recordAwait(parent:parent, site:nil)
                }
                if name == "Promise.race" { _ = try then(nextPromise, cap.resolve, cap.reject); continue }
                group.remaining += 1
                let flag = ResolutionFlag()
                func handler(_ rejected: Bool) -> Value {
                    nativeClosure(length: 1, capturedRoots: group.trace) { realm, _, args in
                        guard !flag.called else { return .undefined }
                        flag.called = true
                        let v = args.first ?? .undefined
                        if group.method == "Promise.allSettled" {
                            var record = HeapObject(prototype: realm.prototypes["Object"])
                            record.set(Units("status".utf16), .string(Units((rejected ? "rejected" : "fulfilled").utf16)))
                            record.set(Units((rejected ? "reason" : "value").utf16), v)
                            group.values[index] = realm.allocate(record)
                        } else { group.values[index] = v }
                        try group.complete(realm)
                        return .undefined
                    }
                }
                let fulfilled = name == "Promise.any" ? cap.resolve : handler(false)
                let rejected = name == "Promise.all" ? cap.reject : handler(true)
                _ = try then(nextPromise, fulfilled, rejected)
            }
            if name != "Promise.race" { try group.complete(self) }
            return .undefined
        }
        if action.rejected {
            if let iterator { _ = try captureGuestError { try close(iterator); return .undefined } }
            _ = try invokeCallback(cap.reject, receiver: .undefined, arguments: [action.value])
        }
        return cap.promise
    }
}

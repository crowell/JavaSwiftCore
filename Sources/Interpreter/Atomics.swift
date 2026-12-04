struct AtomicWaiter {
    let buffer: Int, offset: Int, promise: Int
    let expired: (() -> Bool)?
}

extension JavaScriptRealm {
    func installAtomics() {
        var obj = HeapObject(prototype:prototypes["Object"])
        for method in ["add","and","compareExchange","exchange","isLockFree","load","notify","or","pause","store","sub","wait","waitAsync","xor"] {
            obj.hidden(method,builtin("Atomics."+method))
        }
        let atomics = allocate(obj)
        if let id = objectID(atomics) { setTag(id,"Atomics") }
        heap[global].hidden("Atomics",atomics)
    }

    func expireAtomicWaits() {
        sharedWaiters.removeAll { item in
            guard let result = item.ticket.poll() else { return false }
            atomicTasks.append((item.promise,.string(Units(result.utf16))))
            return true
        }
        if atomicWaiters.isEmpty { return }
        var expired: [Int] = []
        atomicWaiters.removeAll { waiter in
            if waiter.expired?() == true { expired.append(waiter.promise); return true }
            return false
        }
        for id in expired { atomicTasks.append((id,.string(Units("timed-out".utf16)))) }
    }

    /// Process ready atomic notifications as host tasks, with a microtask checkpoint after each.
    public func runReadyTasks() throws {
        clearKeptObjects()
        try runFinalizers()
        expireAtomicWaits()
        var i = 0
        defer { atomicTasks.removeAll() }
        while i < atomicTasks.count {
            guard i < 100_000 else { throw Problem.limit("host task budget") }
            let (promise,result) = atomicTasks[i]; i += 1
            settle(promise,PromiseOutcome(value:result,rejected:false))
            try drainJobs()
            expireAtomicWaits()
        }
    }

    func atomicMethod(_ name: String, _ args: [Value]) throws -> Value {
        func arg(_ i: Int) -> Value { i < args.count ? args[i] : .undefined }
        if name == "Atomics.pause" {
            if !arg(0).same(.undefined) {
                guard case .number(let n) = arg(0), n.isFinite, n.rounded(.towardZero) == n else { throw Problem.js("TypeError") }
            }
            return .undefined
        }
        if name == "Atomics.isLockFree" {
            let size = try numberValue(arg(0)).rounded(.towardZero)
            return .bool([1,2,4,8].contains(size))
        }
        let wait = name == "Atomics.wait" || name == "Atomics.waitAsync", notify = name == "Atomics.notify"
        let countWaiters = name == "TestShell.waiterListSize"
        let view = try validView(arg(0))
        guard let kind = view.kind else { throw InterpreterFault.invalidProgram }
        if wait || notify || countWaiters {
            guard kind == .int32 || kind == .bigInt else { throw typeError("Typed array argument must be an Int32Array or BigInt64Array.") }
            if wait && !view.store.shared { throw Problem.js("TypeError") }
            if countWaiters && !view.store.shared { throw typeError("Typed array for waiterListSize must wrap a SharedArrayBuffer.") }
        } else if [.float16,.float32,.float64,.clamped].contains(kind) {
            throw typeError("Typed array argument must be an Int8Array, Int16Array, Int32Array, Uint8Array, Uint16Array, Uint32Array, BigInt64Array, or BigUint64Array.")
        }
        let originalLength = view.length, i = try binaryIndex(arg(1))
        guard i < originalLength else { throw Problem.js("RangeError") }
        let offset = view.offset + i*kind.width
        if countWaiters {
            if let backing = view.store.backing { return .number(Double(backing.waiterCount(at:offset))) }
            expireAtomicWaits()
            return .number(Double(atomicWaiters.count { $0.buffer == view.buffer && $0.offset == offset }))
        }
        if notify {
            let count = try arg(2).same(.undefined) ? Double.infinity : numberValue(arg(2)).rounded(.towardZero)
            guard view.store.shared else { return .number(0) }
            if let backing = view.store.backing { return .number(Double(backing.notify(at:offset,count:count))) }
            expireAtomicWaits()
            var woken: [Int] = []
            atomicWaiters.removeAll { waiter in
                if Double(woken.count) < count && waiter.buffer == view.buffer && waiter.offset == offset {
                    woken.append(waiter.promise); return true
                }
                return false
            }
            for promise in woken { atomicTasks.append((promise,.string(Units("ok".utf16)))) }
            return .number(Double(woken.count))
        }
        var value = Value.undefined, bits: UInt64 = 0, replacement: UInt64 = 0
        if name != "Atomics.load" {
            if kind.isBig { value = try .bigint(coerceBigInt(arg(2))) }
            else {
                let n = try numberValue(arg(2))
                value = .number(n.isNaN || n == 0 ? 0 : n.rounded(.towardZero))
            }
            bits = try encodeElement(kind,value)
            if name == "Atomics.compareExchange" { replacement = try encodeElement(kind,arg(3)) }
        }
        var timeout = Double.infinity
        if wait { let ms = try numberValue(arg(3)); timeout = ms.isNaN ? .infinity : max(0,ms) }
        if name == "Atomics.wait" && !shellCanBlock { throw Problem.js("TypeError") }
        guard i < view.length else { throw Problem.js("TypeError") }
        let mask = UInt64.max >> ((8-kind.width)*8)
        if wait {
            let result: Value, asynchronous: Bool
            if let backing = view.store.backing {
                let registration = try backing.beginWait(at:offset,width:kind.width,expected:bits & mask,timeout:timeout)
                switch registration {
                case .immediate(let text): result = .string(Units(text.utf16)); asynchronous = false
                case .pending(let ticket):
                    if name == "Atomics.wait" {
                        guard let agentHost else { ticket.cancel(); throw Problem.unsupported("blocking agent wait") }
                        result = try .string(Units(ticket.block(until:agentHost.deadline).utf16)); asynchronous = false
                    } else {
                        guard sharedWaiters.count < 100_000 else { ticket.cancel(); throw Problem.limit("atomic waiters") }
                        result = newPromise(); asynchronous = true
                        guard let p = objectID(result) else { throw InterpreterFault.invalidProgram }
                        sharedWaiters.append((p,ticket))
                    }
                }
            } else if view.store.read(at:offset,width:kind.width,little:true) != (bits & mask) { result = .string(Units("not-equal".utf16)); asynchronous = false }
            else if timeout == 0 { result = .string(Units("timed-out".utf16)); asynchronous = false }
            else if name == "Atomics.wait" { throw Problem.unsupported("blocking agent wait") }
            else {
                expireAtomicWaits()
                guard atomicWaiters.count < 100_000 else { throw Problem.limit("atomic waiters") }
                result = newPromise(); asynchronous = true
                guard let p = objectID(result) else { throw InterpreterFault.invalidProgram }
                var expired: (() -> Bool)?
                if timeout.isFinite {
                    guard #available(macOS 13,iOS 16,tvOS 16,watchOS 9,*) else { throw Problem.unsupported("host monotonic clock") }
                    let start = ContinuousClock.now
                    expired = {
                        let elapsed = start.duration(to:.now).components
                        return Double(elapsed.seconds)*1000 + Double(elapsed.attoseconds)/1e15 >= timeout
                    }
                }
                atomicWaiters.append(AtomicWaiter(buffer:view.buffer,offset:offset,promise:p,expired:expired))
            }
            if name == "Atomics.wait" { return result }
            var obj = HeapObject(prototype:prototypes["Object"])
            obj.set(Units("async".utf16),.bool(asynchronous)); obj.set(Units("value".utf16),result)
            return allocate(obj)
        }
        let old = try view.store.update(at:offset,width:kind.width) { old in
            switch name {
            case "Atomics.load": return nil
            case "Atomics.store","Atomics.exchange": return bits
            case "Atomics.compareExchange": return old == (bits & mask) ? replacement : nil
            case "Atomics.add": return old &+ bits
            case "Atomics.sub": return old &- bits
            case "Atomics.or": return old | bits
            case "Atomics.and": return old & bits
            case "Atomics.xor": return old ^ bits
            default: return nil
            }
        }
        if name == "Atomics.load", let backing = view.store.backing, agentHost != nil {
            let address = ObjectIdentifier(backing)
            if let last = spinLoad, last.address == address, last.offset == offset, last.bits == old {
                let count = (last.count+1) % 64
                if count == 0 { AgentClock.sleep(until:AgentClock.deadline(afterMilliseconds:0.25)) }
                spinLoad = (address,offset,old,count)
            } else { spinLoad = (address,offset,old,0) }
        }
        return name == "Atomics.store" ? value : kind.decode(old)
    }
}

import Dispatch
import Synchronization

struct ShellFeatures: Sendable {
    var compact = false
    var watchdogMilliseconds: UInt32 = 10_000
    var bigIntMath = false
    var dollarVM = false
    var temporal = false
    var resources = false
    var shadowRealm = false
    var promiseIsPromise = false
    var currencyChoices = false
    var deferredImports = false
    var iteratorMethods: IteratorProposalMethods = []
    var asyncStackTrace = true
    var collection = ShellCollectionOptions()
    var wasm = WasmFeatures(), wasmEnabled = true, wasmMemoryBufferAPIs = true
}

struct ShellTimer {
    let due: UInt64, callback: Value
}

enum AgentPayload: Sendable {
    case buffer(any SharedByteStorage, wasmOwned: Bool, fixed: Int?)
    case memory(any SharedByteStorage, WasmLimits)
    case module([UInt8], WasmFeatures)
}

struct AgentMessage: Sendable {
    let payload: AgentPayload
    let identifier: Int32
}

protocol RealmAgentHost: AnyObject {
    var deadline: UInt64 { get }
    func beginScript(waitMilliseconds: UInt64)
    func start(_ source: String, features: ShellFeatures) throws
    func broadcast(_ message: AgentMessage) throws
    func receive() throws -> AgentMessage
    func report(_ message: Units) throws
    func getReport() throws -> Units?
    func waitForReport() throws -> Units
    func leave()
    func check() throws
}

func makeAgentHost() -> (any RealmAgentHost)? {
    if #available(macOS 15, iOS 18, tvOS 18, watchOS 11, *) {
        return TestAgent(hub:AgentHub(),mailbox:nil)
    }
    return nil
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, *)
private final class AgentMailbox: Sendable {
    private let queue = Mutex<[AgentMessage]>([])
    private let signal = DispatchSemaphore(value:0)
    func enqueue(_ message: AgentMessage) throws {
        try queue.withLock {
            guard $0.count < 4096 else { throw Problem.limit("agent message queue") }
            $0.append(message)
        }
        signal.signal()
    }
    func receive(deadline: UInt64) throws -> AgentMessage {
        guard signal.wait(timeout:DispatchTime(uptimeNanoseconds:deadline)) == .success else { throw Problem.limit("agent broadcast deadline") }
        return queue.withLock { $0.removeFirst() }
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, *)
private final class AgentHub: Sendable {
    struct State: Sendable {
        var members: [AgentMailbox] = []
        var running = 0
        var reports: [Units] = []
        var failure: String?
    }
    let state = Mutex(State())
    let reportAvailable = DispatchSemaphore(value:0)
    let deadline = Mutex(AgentClock.deadline(afterMilliseconds:10_000))
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, *)
private final class TestAgent: RealmAgentHost, Sendable {
    let hub: AgentHub
    let mailbox: AgentMailbox?
    var deadline: UInt64 { hub.deadline.withLock { $0 } }
    func beginScript(waitMilliseconds: UInt64) {
        if mailbox == nil { hub.deadline.withLock { $0 = AgentClock.deadline(afterMilliseconds:Double(waitMilliseconds)) } }
    }
    init(hub: AgentHub, mailbox: AgentMailbox?) { self.hub = hub; self.mailbox = mailbox }

    func start(_ source: String, features: ShellFeatures) throws {
        guard source.utf8.count <= maximumShellScriptBytes else { throw Problem.limit("agent source size") }
        let box = AgentMailbox()
        try hub.state.withLock {
            guard $0.running < 32 else { throw Problem.limit("agent count") }
            $0.members.append(box)
            $0.running += 1
        }
        let worker = TestAgent(hub:hub,mailbox:box)
        JavaScriptRealm.startOnHostThread { realm in
            defer {
                worker.leave()
                worker.hub.state.withLock { $0.running -= 1 }
            }
            realm.agentHost = worker
            realm.configureShellCollection(features.collection)
            realm.wasmFeatures = features.wasm
            _ = realm.setShellWasmOption("--useWasm",enabled:features.wasmEnabled)
            _ = realm.setShellWasmOption("--useWasmMemoryToBufferAPIs",enabled:features.wasmMemoryBufferAPIs)
            realm.installTestShell(arguments:[],compact:features.compact,watchdogMilliseconds:features.watchdogMilliseconds, bigIntMath:features.bigIntMath, dollarVM:features.dollarVM, temporal:features.temporal, resources:features.resources, shadowRealm:features.shadowRealm, promiseIsPromise:features.promiseIsPromise, currencyChoices:features.currencyChoices, deferredImports:features.deferredImports, iteratorMethods:features.iteratorMethods, asyncStackTrace:features.asyncStackTrace, output:{ print($0) })
            do {
                let result = try realm.runScript(source)
                if result.kind != "return" { throw Problem.unsupported("agent " + (result.name ?? result.detail ?? result.kind)) }
                try realm.runShellTasks()
            } catch {
                worker.hub.state.withLock { if $0.failure == nil { $0.failure = String(describing:error) } }
            }
        }
    }
    func broadcast(_ message: AgentMessage) throws {
        let members = hub.state.withLock { $0.members }
        for box in members where box !== mailbox { try box.enqueue(message) }
    }
    func receive() throws -> AgentMessage {
        guard let mailbox else { throw Problem.js("Error") }
        return try mailbox.receive(deadline:deadline)
    }
    func report(_ message: Units) throws {
        try hub.state.withLock {
            guard $0.reports.count < 4096 else { throw Problem.limit("agent reports") }
            $0.reports.append(message)
            hub.reportAvailable.signal()
        }
    }
    func getReport() throws -> Units? {
        try check()
        guard hub.reportAvailable.wait(timeout:.now()) == .success else { return nil }
        return hub.state.withLock { $0.reports.removeFirst() }
    }
    func waitForReport() throws -> Units {
        try check()
        guard hub.reportAvailable.wait(timeout:DispatchTime(uptimeNanoseconds:deadline)) == .success else {
            try check()
            throw Problem.limit("agent report deadline")
        }
        return hub.state.withLock { $0.reports.removeFirst() }
    }
    func leave() {
        if let mailbox { hub.state.withLock { $0.members.removeAll { $0 === mailbox } } }
    }
    func check() throws {
        if let failure = hub.state.withLock({ $0.failure }) { throw Problem.unsupported(failure) }
    }
}

extension JavaScriptRealm {
    func callAgent(_ name: String, _ args: [Value]) throws -> Value {
        guard let agentHost else { throw Problem.js("TypeError") }
        let a = args.first ?? .undefined, b = args.dropFirst().first ?? .undefined
        switch name {
        case "Agent.start": try agentHost.start(String(decoding:try textValue(a),as:UTF16.self), features:shellFeatures)
        case "Agent.broadcast":
            let identifier = Int32(bitPattern:uint32(try numberValue(b)))
            let payload: AgentPayload
            if let id = objectID(a), let store = heap[id].byteStore, let backing = store.backing {
                payload = .buffer(backing,wasmOwned:store.wasmOwned,fixed:store.maximum == nil ? store.count : nil)
            } else if let id = objectID(a), let memory = heap[id].wasmMemory, let backing = try memory.storage(self).backing {
                payload = .memory(backing,memory.limits)
            } else if let id = objectID(a), let module = heap[id].wasmModule {
                payload = .module(module.binary,module.features)
            } else { throw GuestThrow(value:newError("Error",message:Units("Not supported object".utf16))) }
            try agentHost.broadcast(AgentMessage(payload:payload,identifier:identifier))
        case "Agent.receiveBroadcast":
            guard isCallable(a) else { throw GuestThrow(value:newError("Error",message:Units("Expected callback".utf16))) }
            let message = try agentHost.receive()
            let value: Value
            switch message.payload {
            case .buffer(let backing,let wasmOwned,let fixed):
                let store = wasmOwned ? ByteStore(wasmShared:backing,fixed:fixed) : ByteStore(shared:backing)
                value = .object(wrapBuffer(store))
            case .memory(let backing,let limits):
                let memory = WasmMemory(sharing:backing,limits:limits,realm:self)
                value = allocate(HeapObject(slots: .init(wasmMemory:memory),prototype:prototypes["WebAssembly.Memory"]))
            case .module(let binary,let features):
                // Parsed code and guest wrappers belong to the receiving realm.
                let data = try WasmModuleData(binary,features:features)
                value = allocate(HeapObject(slots: .init(wasmModule:data),prototype:prototypes["WebAssembly.Module"]))
            }
            return try invokeCallback(a,receiver:.null,arguments:[value,.number(Double(message.identifier))])
        case "Agent.leaving": agentHost.leave()
        case "Agent.report": try agentHost.report(textValue(a))
        case "Agent.getReport": return try agentHost.getReport().map(Value.string) ?? .null
        case "TestShell.waitForReport": return .string(try agentHost.waitForReport())
        case "Agent.monotonicNow": return .number(Double(AgentClock.now)/1_000_000)
        case "Agent.sleep":
            let deadline = AgentClock.deadline(afterMilliseconds:try numberValue(a))
            try agentHost.check()
            AgentClock.sleep(until:min(deadline,agentHost.deadline))
            if AgentClock.now >= agentHost.deadline { throw Problem.limit("agent sleep deadline") }
        case "TestShell.setTimeout":
            guard isCallable(a) else { throw Problem.js("TypeError") }
            guard shellTimers.count < 100_000 else { throw Problem.limit("shell timers") }
            shellTimers.append(ShellTimer(due:AgentClock.deadline(afterMilliseconds:try numberValue(b)),callback:a))
        default: throw InterpreterFault.invalidProgram
        }
        return .undefined
    }

    /// A checkpoint drains microtasks before delivering the next timer or atomic notification.
    public func runShellTasks(until complete: () -> Bool = { false }) throws {
        try drainJobs()
        try runReadyTasks()
        guard let agentHost else { return }
        while !complete() {
            try agentHost.check()
            if let i = shellTimers.indices.min(by: { shellTimers[$0].due < shellTimers[$1].due }), shellTimers[i].due <= AgentClock.now {
                let timer = shellTimers.remove(at:i)
                _ = try invokeCallback(timer.callback,receiver:.object(global),arguments:[],hostTask:true)
                try drainJobs()
            } else if shellTimers.isEmpty && sharedWaiters.isEmpty { break }
            else { AgentClock.sleep(until:AgentClock.deadline(afterMilliseconds:1)) }
            try runReadyTasks()
            if AgentClock.now >= agentHost.deadline { throw Problem.limit("agent event loop deadline") }
        }
        try agentHost.check()
    }
}
